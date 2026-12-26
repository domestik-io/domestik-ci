#!/bin/sh
# shellcheck shell=sh
# Composant deploy : déploie une image en commitant envs/<env>/image.yaml dans le repo de config
# (components/<c>/envs/<env>/image.yaml avec un composant). ArgoCD fait le reste. Ne touche aucun autre fichier du repo de config.
#
# Entrées :
#   env     environnement (dev, staging, prod…), obligatoire
#   component  composant du projet ; défaut DOMESTIK_COMPONENT, vide pour un projet sans composants
#   tag     tag de l'image (ex. dev-1234abcd, 1.4.0) ; défaut DOMESTIK_TAG (sortie GitLab de push
#           et promote, publiée avec DOMESTIK_DIGEST), obligatoire
#   digest  digest de l'image (sha256:…) ; défaut DOMESTIK_DIGEST (sortie GitLab de push/promote)
#   version_from  latest-tag : au lieu de tag et digest (qui doivent rester vides), déploie la
#           version du plus grand tag git v<x.y.z> atteignable depuis HEAD, image <x.y.z> du
#           registre (tag de release immuable), digest lu avec crane. Échoue sans tag ou sans
#           image. Repli workflow_dispatch de GitHub (prod_approval manual, job deploy-prod-manual)
# Comportement :
#   - DOMESTIK_RELEASE=false (sortie de release-tag : merge sur main qui n'est pas une release) et
#     pas d'entrée tag : rien à déployer, code 0 ;
#   - avec un composant : components/<c>/ absent du repo de config, erreur ; sans composant : repo
#     de config qui a components/, erreur ;
#   - envs/<env>/ (ou components/<c>/envs/<env>/) absent du repo de config (pas d'env staging, par exemple) : aucun commit, code 0 ;
#   - image.yaml déjà à jour : aucun commit, code 0 ;
#   - la révision déployée (label org.opencontainers.image.revision de l'image de image.yaml) est
#     plus récente que la nôtre (la nôtre en est un ancêtre strict) : rien n'est écrit, code 0 ;
#     contrôle refait à chaque essai ; révision indéterminable : avertissement et déploiement ;
#   - push refusé parce qu'un autre pipeline a commité entre-temps : on repart de la branche à
#     jour, on réécrit image.yaml et on réessaie, 10 fois au plus.
# Variables : DOMESTIK_IMAGE, DOMESTIK_CONFIG_REPO (URL git du repo de config, sans identifiants),
# DOMESTIK_CONFIG_TOKEN ; DOMESTIK_CONFIG_USER (défaut x-access-token : GitHub l'exige, GitLab
# accepte tout nom non vide), DOMESTIK_DEPLOY_RETRY_DELAY (secondes, défaut 2).
# DOMESTIK_REGISTRY, DOMESTIK_REGISTRY_USER, DOMESTIK_REGISTRY_PASSWORD (optionnels : lecture des
# labels des images ; sans eux, accès anonyme). INPUT_REVISION : commit du pipeline, repli de notre
# révision si l'image n'a pas de label (GitLab CI_COMMIT_SHA, GitHub github.sha).
# Outils : git, yq, crane (installés avec apk s'ils manquent, dans l'image alpine du job).
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

version_from="$(input version_from "")"
if [ -z "${INPUT_TAG:-}" ] && [ -z "$version_from" ] && [ "${DOMESTIK_RELEASE:-}" = false ]; then
  log "no release in this pipeline (DOMESTIK_RELEASE=false): nothing to deploy"
  exit 0
fi
need_env DOMESTIK_IMAGE DOMESTIK_CONFIG_REPO DOMESTIK_CONFIG_TOKEN
env_name="$(input env)"
case "$env_name" in
  [a-z0-9]*) ;;
  *) die "invalid env: $env_name" ;;
esac
case "$env_name" in
  *[!a-z0-9-]*) die "invalid env: $env_name (lowercase letters, digits and hyphens)" ;;
esac
component="$(input component "${DOMESTIK_COMPONENT:-}")"
[ -z "$component" ] || valid_component "$component"
dir="$(env_dir "$component" "$env_name")"
case "$version_from" in
  '')
    tag="$(input tag "${DOMESTIK_TAG:-}")"
    valid_tag "$tag"
    digest="$(input digest "${DOMESTIK_DIGEST:-}")"
    valid_digest "$digest"
    ;;
  latest-tag)
    if [ -n "${INPUT_TAG:-}" ] || [ -n "${INPUT_DIGEST:-}" ]; then
      die "version_from latest-tag reads the tag and the digest itself: leave the tag and digest inputs empty"
    fi
    ;;
  *) die "unknown version_from: $version_from (latest-tag, or empty)" ;;
esac
delay="${DOMESTIK_DEPLOY_RETRY_DELAY:-2}"
case "$delay" in
  '' | *[!0-9]*) die "invalid DOMESTIK_DEPLOY_RETRY_DELAY: $delay (seconds)" ;;
esac
ensure_pkgs git yq crane

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
repo="$work/config"
file="$dir/image.yaml"
export DOMESTIK_CONFIG_USER="${DOMESTIK_CONFIG_USER:-x-access-token}" GIT_TERMINAL_PROMPT=0
# Identifiants fournis par un credential helper qui lit les variables au moment de l'appel : le
# token n'apparaît ni dans l'URL, ni dans la ligne de commande, ni dans .git/config.
# shellcheck disable=SC2016 # développé par le shell du helper, pas ici
helper='!f() { test "$1" = get || exit 0; printf "username=%s\npassword=%s\n" "$DOMESTIK_CONFIG_USER" "$DOMESTIK_CONFIG_TOKEN"; }; f'

# g ARGS… : git dans le clone du repo de config, avec les identifiants et l'auteur des commits.
g() {
  git -C "$repo" -c credential.helper= -c "credential.helper=$helper" \
    -c user.name="Domestik CI" -c user.email=ci@domestik.fr "$@"
}

trust_cwd

# Registre : identifiants optionnels, utilisés seulement pour lire les labels des images.
mkdir -p "$work/docker"
if [ -n "${DOMESTIK_REGISTRY:-}" ] && [ -n "${DOMESTIK_REGISTRY_USER:-}" ] && [ -n "${DOMESTIK_REGISTRY_PASSWORD:-}" ]; then
  registry_auth "$work/docker"
else
  log "no registry credentials: reading image labels anonymously"
fi
export DOCKER_CONFIG="$work/docker"

# version_from latest-tag : plus grand tag v<x.y.z> atteignable depuis HEAD (tri de version de
# git), puis digest de l'image <x.y.z> du registre.
if [ "$version_from" = latest-tag ]; then
  release=
  for _t in $(git tag --merged HEAD --list 'v*' --sort=-v:refname 2>/dev/null); do
    if (valid_version "${_t#v}") 2>/dev/null; then
      release="$_t"
      break
    fi
  done
  [ -n "$release" ] || die "no release tag v<x.y.z> reachable from HEAD: nothing to deploy (release first, then run this deployment)"
  tag="${release#v}"
  digest="$(crane digest "$DOMESTIK_IMAGE:$tag" 2>"$work/err")" \
    || die "release image $DOMESTIK_IMAGE:$tag of $release not found: $(head -c 300 "$work/err")"
  valid_digest "$digest"
  log "latest release reachable from HEAD: $release ($DOMESTIK_IMAGE:$tag, $digest)"
fi
pipeline_commit="$(input revision "${CI_COMMIT_SHA:-${GITHUB_SHA:-}}")"

# revision_of IMAGE_REF : label org.opencontainers.image.revision de l'image (vide si illisible).
revision_of() {
  crane config "$1" >"$work/cfg" 2>/dev/null || return 0
  tr -d ' \n' <"$work/cfg" | sed -n 's/.*"org\.opencontainers\.image\.revision":"\([0-9a-f]*\)".*/\1/p'
}

unshallow_tried=
# have_commit SHA : vrai si le commit est dans l'historique de l'application ; une seule tentative
# de git fetch --unshallow si le clone est superficiel.
have_commit() {
  git cat-file -e "$1^{commit}" 2>/dev/null && return 0
  if [ -z "$unshallow_tried" ] && [ "$(git rev-parse --is-shallow-repository 2>/dev/null)" = true ]; then
    unshallow_tried=1
    git fetch --quiet --unshallow >/dev/null 2>&1 || log "warning: git fetch --unshallow failed"
    git cat-file -e "$1^{commit}" 2>/dev/null && return 0
  fi
  return 1
}

# Notre révision : label de l'image déployée, sinon le commit du pipeline.
our_rev="$(revision_of "$DOMESTIK_IMAGE@$digest")"
if [ -z "$our_rev" ]; then our_rev="$pipeline_commit"; fi

# deployed_is_newer : vrai si image.yaml désigne une image dont la révision est plus récente que
# la nôtre (la nôtre en est un ancêtre strict). Indéterminable : faux, avec un avertissement.
deployed_is_newer() {
  [ -f "$repo/$file" ] || return 1
  _drepo="$(yq '.image.repository | select(tag == "!!str")' "$repo/$file" 2>/dev/null || true)"
  _ddigest="$(yq '.image.digest | select(tag == "!!str")' "$repo/$file" 2>/dev/null || true)"
  if [ -z "$_drepo" ] || [ -z "$_ddigest" ]; then
    log "warning: no deployed image in $file: revision order not checked"
    return 1
  fi
  # Valeurs d'un fichier du repo de config, pas de confiance : validées avant crane.
  case "$_drepo" in
    -* | *[!A-Za-z0-9._/:-]*)
      log "warning: invalid image.repository in $file: revision order not checked"
      return 1
      ;;
  esac
  if ! (valid_digest "$_ddigest") >/dev/null 2>&1; then
    log "warning: invalid image.digest in $file: revision order not checked"
    return 1
  fi
  _drev="$(revision_of "$_drepo@$_ddigest")"
  if [ -z "$_drev" ] || [ -z "$our_rev" ]; then
    log "warning: revision of the deployed image or of this one unknown: revision order not checked"
    return 1
  fi
  if ! have_commit "$our_rev" || ! have_commit "$_drev"; then
    log "warning: revision $_drev or $our_rev not in the application history: revision order not checked"
    return 1
  fi
  if ! _o="$(git rev-parse "$our_rev^{commit}" 2>/dev/null)" || ! _d="$(git rev-parse "$_drev^{commit}" 2>/dev/null)"; then
    log "warning: git cannot resolve revision $our_rev or $_drev: revision order not checked"
    return 1
  fi
  [ "$_o" != "$_d" ] || return 1
  _rc=0
  git merge-base --is-ancestor "$_o" "$_d" 2>/dev/null || _rc=$?
  if [ "$_rc" -gt 1 ]; then
    log "warning: git merge-base failed (code $_rc): revision order not checked"
    return 1
  fi
  [ "$_rc" -eq 0 ] || return 1
  log "deployed revision $_d is newer than $_o: nothing to deploy"
}

log "cloning the config repo"
git -c credential.helper= -c "credential.helper=$helper" \
  clone --quiet --depth=1 --single-branch "$DOMESTIK_CONFIG_REPO" "$repo" 2>"$work/err" \
  || die "cannot clone the config repo: $(head -c 500 "$work/err")"
branch="$(git -C "$repo" symbolic-ref --short HEAD)"

export DOMESTIK_DEPLOY_REPOSITORY="$DOMESTIK_IMAGE" DOMESTIK_DEPLOY_TAG="$tag" DOMESTIK_DEPLOY_DIGEST="$digest"
attempt=1
while :; do
  if [ "$attempt" -gt 1 ]; then
    g fetch --quiet --depth=1 origin "$branch" 2>"$work/err" || die "cannot fetch the config repo: $(head -c 500 "$work/err")"
    g reset --quiet --hard "origin/$branch"
  fi
  check_component_dir "$repo" "$component"
  if [ ! -d "$repo/$dir" ]; then
    log "no $env_name environment in the config repo ($dir/ missing): nothing to deploy"
    exit 0
  fi
  if deployed_is_newer; then exit 0; fi
  # yq -i garde les commentaires et l'ordre des clés d'un image.yaml existant.
  [ -f "$repo/$file" ] || printf 'image: {}\n' >"$repo/$file"
  yq -i '.image.repository = strenv(DOMESTIK_DEPLOY_REPOSITORY) | .image.tag = strenv(DOMESTIK_DEPLOY_TAG) | .image.digest = strenv(DOMESTIK_DEPLOY_DIGEST)' "$repo/$file"
  g add -- "$file"
  if g diff --cached --quiet; then
    log "$file already up to date ($tag, $digest): nothing to commit"
    exit 0
  fi
  g commit --quiet -m "chore($env_name): deploy $tag" -- "$file"
  if g push --quiet origin "HEAD:refs/heads/$branch" 2>"$work/err"; then
    log "deployed: $file -> $tag ($digest), branch $branch"
    exit 0
  fi
  # Seule une course (la branche a avancé) justifie un nouvel essai ; un refus de hook ou de
  # branche protégée (« [remote rejected] ») échoue tout de suite avec sa cause.
  case "$(cat "$work/err")" in
    *"[remote rejected]"*) die "push to the config repo rejected by the server: $(head -c 500 "$work/err")" ;;
    *non-fast-forward* | *"fetch first"* | *"[rejected]"*) ;;
    *) die "push to the config repo refused: $(head -c 500 "$work/err")" ;;
  esac
  [ "$attempt" -lt 10 ] || die "push to the config repo refused 10 times (concurrent commits): giving up ($(head -c 500 "$work/err"))"
  log "push refused, another pipeline committed in the meantime (attempt $attempt/10): retrying"
  sleep "$((delay * attempt))"
  attempt=$((attempt + 1))
done
