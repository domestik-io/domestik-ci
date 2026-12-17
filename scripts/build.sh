#!/bin/sh
# shellcheck shell=sh
# Composant build : construit l'image du dépôt, sans démon ni privilège.
#
# Entrées :
#   context     répertoire de build, relatif à la racine du dépôt (défaut .)
#   dockerfile  chemin du Dockerfile, relatif à la racine du dépôt (défaut Dockerfile)
#   strategy    auto|dockerfile|buildpack (défaut auto : Dockerfile présent -> kaniko, sinon CNB)
#   build_id    identifiant unique du build (pipeline ou run), obligatoire pour buildpack
#   revision    SHA du commit construit (GitLab : $CI_COMMIT_SHA, GitHub : github.sha), posé en
#               label org.opencontainers.image.revision ; promote le lit pour vérifier que le code
#               mis en prod est celui de l'image validée
# Sorties (fichiers du répertoire de travail, lus par le composant push) :
#   dockerfile  image.tar : archive de l'image (kaniko --no-push --tar-path), rien n'est poussé
#   buildpack   image.ref : <image>@<digest>. lifecycle creator ne sait que pousser : l'image est
#               poussée sous le tag temporaire build-<build_id>, que push recopie par digest
#               (tags build-* à nettoyer par une règle de rétention Harbor).
# Variables : DOMESTIK_IMAGE ; pour buildpack, DOMESTIK_REGISTRY, DOMESTIK_REGISTRY_USER,
# DOMESTIK_REGISTRY_PASSWORD.
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

need_env DOMESTIK_IMAGE
root="$(pwd)"
context="$(input context .)"
dockerfile="$(input dockerfile Dockerfile)"
strategy="$(input strategy auto)"
revision="$(input revision "")"
case "$revision" in
  '') log "warning: no revision: the image will have no org.opencontainers.image.revision label, promote will not be able to check its code" ;;
  *[!0-9a-f]*) die "invalid revision: $revision (commit SHA expected)" ;;
  *)
    if [ "${#revision}" -lt 7 ] || [ "${#revision}" -gt 64 ]; then
      die "invalid revision: $revision (commit SHA expected)"
    fi
    ;;
esac

[ -d "$context" ] || die "build directory not found: $context"
context_abs="$(cd "$context" && pwd)"
case "$dockerfile" in
  /*) dockerfile_abs="$dockerfile" ;;
  *) dockerfile_abs="$root/$dockerfile" ;;
esac

case "$strategy" in
  auto)
    if [ -f "$dockerfile" ]; then strategy=dockerfile; else strategy=buildpack; fi
    log "auto strategy: $strategy"
    ;;
  dockerfile)
    [ -f "$dockerfile" ] || die "dockerfile strategy, but Dockerfile not found: $dockerfile"
    ;;
  buildpack) ;;
  *) die "unknown strategy: $strategy (auto, dockerfile or buildpack)" ;;
esac

rm -f "$root/image.tar" "$root/image.ref"

if [ "$strategy" = dockerfile ]; then
  need_cmd executor
  log "kaniko: $dockerfile, context $context"
  set --
  if [ -n "$revision" ]; then set -- "--label=org.opencontainers.image.revision=$revision"; fi
  executor \
    --context="dir://$context_abs" \
    --dockerfile="$dockerfile_abs" \
    --destination="$DOMESTIK_IMAGE:build" \
    --no-push \
    --tar-path="$root/image.tar" \
    "$@"
  [ -f "$root/image.tar" ] || die "kaniko did not produce image.tar"
  log "image built: image.tar"
  exit 0
fi

# has_build_script PACKAGE_JSON : vrai si l'objet "scripts" de premier niveau de PACKAGE_JSON a une
# clé "build". jq n'est pas dans les builders Paketo : lecture JSON en awk (POSIX), qui suit les
# chaînes (échappements compris) et la profondeur des objets et tableaux.
has_build_script() {
  awk '
    { text = text $0 "\n" }
    END {
      n = length(text); depth = 0; instr = 0; esc = 0; str = ""; last = ""; key = ""
      scripts = 0
      for (i = 1; i <= n; i++) {
        c = substr(text, i, 1)
        if (instr) {
          if (esc) { esc = 0; str = str c }
          else if (c == "\\") { esc = 1 }
          else if (c == "\"") { instr = 0; last = str }
          else { str = str c }
          continue
        }
        if (c == "\"") { instr = 1; str = ""; continue }
        if (c == ":") { key = last; last = ""
          if (scripts && depth == 2 && key == "build") found = 1
          continue }
        if (c == "{" || c == "[") {
          depth++
          if (c == "{" && depth == 2 && key == "scripts") scripts = 1
          key = ""; continue
        }
        if (c == "}" || c == "]") { if (depth == 2) scripts = 0; depth--; key = ""; continue }
        if (c == ",") { key = ""; last = "" }
      }
      exit(found ? 0 : 1)
    }
  ' "$1"
}

build_id="$(input build_id)"
case "$build_id" in
  *[!A-Za-z0-9_.-]*) die "invalid build_id: $build_id" ;;
esac
creator="$(command -v creator || echo /cnb/lifecycle/creator)"
[ -x "$creator" ] || die "lifecycle creator not found (Paketo builder image expected)"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
registry_auth "$work/docker"
# lifecycle n'a pas d'option de label : le buildpack Paketo image-labels lit BP_OCI_REVISION dans
# l'environnement de la plateforme (<platform>/env/), comme vérifié au test jetable DOM-26.
mkdir -p "$work/platform/env"
if [ -n "$revision" ]; then printf '%s' "$revision" >"$work/platform/env/BP_OCI_REVISION"; fi
# Les buildpacks Paketo se configurent par des variables BP_* : celles du job (variables CI/CD du
# projet, ou variables: du job surchargé) passent à la plateforme, comme pack build --env.
for name in $(env | sed -n 's/^\(BP_[A-Za-z0-9_]*\)=.*/\1/p'); do
  printenv "$name" >"$work/platform/env/$name"
done
# PHP : Paketo sert le répertoire web htdocs par défaut, et sans PHP dedans le groupe PHP échoue
# à la détection. Laravel et Symfony servent public/ : c'est le défaut ici, si BP_PHP_WEB_DIR
# n'est pas posé.
if [ ! -f "$work/platform/env/BP_PHP_WEB_DIR" ] && [ -f "$context_abs/composer.json" ] &&
  ls "$context_abs"/public/*.php >/dev/null 2>&1; then
  printf 'public' >"$work/platform/env/BP_PHP_WEB_DIR"
  log "php: web directory public/ (BP_PHP_WEB_DIR)"
fi
# Node : Paketo ne lance un script npm que s'il est nommé dans BP_NODE_RUN_SCRIPTS. Un script build
# dans package.json (next build, vite build, tsc…) produit ce que l'application sert : il est lancé
# par défaut, si BP_NODE_RUN_SCRIPTS n'est pas posé. Pas pour un projet PHP (assets de Laravel :
# le groupe PHP de Paketo ne lance pas npm).
if [ ! -f "$work/platform/env/BP_NODE_RUN_SCRIPTS" ] && [ -f "$context_abs/package.json" ] &&
  [ ! -f "$context_abs/composer.json" ] && has_build_script "$context_abs/package.json"; then
  printf 'build' >"$work/platform/env/BP_NODE_RUN_SCRIPTS"
  log "node: running the build script of package.json (BP_NODE_RUN_SCRIPTS=build)"
fi
# Le répertoire des couches est inscrit dans l'image (CNB_LAYERS_DIR) : le launcher y lit
# config/metadata.toml au démarrage. Il ne doit donc pas être sous /tmp, que la plateforme monte en
# emptyDir (racine en lecture seule) et qui masquerait les couches : /layers, celui des builders
# Paketo.
layers="${CNB_LAYERS_DIR:-/layers}"
case "$layers" in
  /tmp | /tmp/*) die "layers directory under /tmp: $layers (masked at run time by the /tmp volume)" ;;
esac
mkdir -p "$layers" 2>/dev/null || true
if [ ! -d "$layers" ] || [ ! -w "$layers" ]; then die "layers directory not writable: $layers"; fi
ref="$DOMESTIK_IMAGE:build-$build_id"
log "buildpacks: context $context, layers $layers, temporary image $ref"
DOCKER_CONFIG="$work/docker" CNB_PLATFORM_API="${CNB_PLATFORM_API:-0.12}" "$creator" \
  -app="$context_abs" \
  -platform="$work/platform" \
  -layers="$layers" \
  -report="$work/report.toml" \
  "$ref"
digest="$(sed -n 's/^[[:space:]]*digest[[:space:]]*=[[:space:]]*"\(sha256:[0-9a-f]\{64\}\)".*/\1/p' "$work/report.toml" | head -n 1)"
[ -n "$digest" ] || die "digest missing from the lifecycle report ($ref)"
printf '%s@%s\n' "$DOMESTIK_IMAGE" "$digest" >"$root/image.ref"
log "image built: $DOMESTIK_IMAGE@$digest (image.ref)"
