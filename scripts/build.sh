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
  '') log "AVERTISSEMENT: pas de revision : l'image n'aura pas de label org.opencontainers.image.revision, promote ne pourra pas vérifier son code" ;;
  *[!0-9a-f]*) die "revision invalide : $revision (SHA de commit attendu)" ;;
  *)
    if [ "${#revision}" -lt 7 ] || [ "${#revision}" -gt 64 ]; then
      die "revision invalide : $revision (SHA de commit attendu)"
    fi
    ;;
esac

[ -d "$context" ] || die "répertoire de build introuvable : $context"
context_abs="$(cd "$context" && pwd)"
case "$dockerfile" in
  /*) dockerfile_abs="$dockerfile" ;;
  *) dockerfile_abs="$root/$dockerfile" ;;
esac

case "$strategy" in
  auto)
    if [ -f "$dockerfile" ]; then strategy=dockerfile; else strategy=buildpack; fi
    log "stratégie auto : $strategy"
    ;;
  dockerfile)
    [ -f "$dockerfile" ] || die "stratégie dockerfile, mais Dockerfile introuvable : $dockerfile"
    ;;
  buildpack) ;;
  *) die "stratégie inconnue : $strategy (auto, dockerfile ou buildpack)" ;;
esac

rm -f "$root/image.tar" "$root/image.ref"

if [ "$strategy" = dockerfile ]; then
  need_cmd executor
  log "kaniko : $dockerfile, contexte $context"
  set --
  if [ -n "$revision" ]; then set -- "--label=org.opencontainers.image.revision=$revision"; fi
  executor \
    --context="dir://$context_abs" \
    --dockerfile="$dockerfile_abs" \
    --destination="$DOMESTIK_IMAGE:build" \
    --no-push \
    --tar-path="$root/image.tar" \
    "$@"
  [ -f "$root/image.tar" ] || die "kaniko n'a pas produit image.tar"
  log "image construite : image.tar"
  exit 0
fi

build_id="$(input build_id)"
case "$build_id" in
  *[!A-Za-z0-9_.-]*) die "build_id invalide : $build_id" ;;
esac
creator="$(command -v creator || echo /cnb/lifecycle/creator)"
[ -x "$creator" ] || die "lifecycle creator introuvable (image du builder Paketo attendue)"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
registry_auth "$work/docker"
# lifecycle n'a pas d'option de label : le buildpack Paketo image-labels lit BP_OCI_REVISION dans
# l'environnement de la plateforme (<platform>/env/), comme vérifié au test jetable DOM-26.
mkdir -p "$work/platform/env"
if [ -n "$revision" ]; then printf '%s' "$revision" >"$work/platform/env/BP_OCI_REVISION"; fi
ref="$DOMESTIK_IMAGE:build-$build_id"
log "buildpacks : contexte $context, image temporaire $ref"
DOCKER_CONFIG="$work/docker" CNB_PLATFORM_API="${CNB_PLATFORM_API:-0.12}" "$creator" \
  -app="$context_abs" \
  -platform="$work/platform" \
  -layers="$work/layers" \
  -report="$work/report.toml" \
  "$ref"
digest="$(sed -n 's/^[[:space:]]*digest[[:space:]]*=[[:space:]]*"\(sha256:[0-9a-f]\{64\}\)".*/\1/p' "$work/report.toml" | head -n 1)"
[ -n "$digest" ] || die "digest absent du rapport de lifecycle ($ref)"
printf '%s@%s\n' "$DOMESTIK_IMAGE" "$digest" >"$root/image.ref"
log "image construite : $DOMESTIK_IMAGE@$digest (image.ref)"
