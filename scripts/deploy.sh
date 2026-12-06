#!/bin/sh
# shellcheck shell=sh
# Composant deploy : déploie une image en commitant envs/<env>/image.yaml dans le repo de config.
# ArgoCD fait le reste. Ne touche aucun autre fichier du repo de config.
#
# Entrées :
#   env     environnement (dev, staging, prod…), obligatoire
#   tag     tag de l'image (ex. dev-1234abcd, 1.4.0), obligatoire
#   digest  digest de l'image (sha256:…) ; défaut DOMESTIK_DIGEST (sortie GitLab de push/promote)
# Comportement :
#   - envs/<env>/ absent du repo de config (pas d'env staging, par exemple) : aucun commit, code 0 ;
#   - image.yaml déjà à jour : aucun commit, code 0 ;
#   - push refusé parce qu'un autre pipeline a commité entre-temps : on repart de la branche à
#     jour, on réécrit image.yaml et on réessaie, 5 fois au plus.
# Variables : DOMESTIK_IMAGE, DOMESTIK_CONFIG_REPO (URL git du repo de config, sans identifiants),
# DOMESTIK_CONFIG_TOKEN ; DOMESTIK_CONFIG_USER (défaut x-access-token : GitHub l'exige, GitLab
# accepte tout nom non vide), DOMESTIK_DEPLOY_RETRY_DELAY (secondes, défaut 2).
# Outils : git, yq (installés avec apk s'ils manquent, dans l'image alpine du job).
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

need_env DOMESTIK_IMAGE DOMESTIK_CONFIG_REPO DOMESTIK_CONFIG_TOKEN
env_name="$(input env)"
case "$env_name" in
  [a-z0-9]*) ;;
  *) die "env invalide : $env_name" ;;
esac
case "$env_name" in
  *[!a-z0-9-]*) die "env invalide : $env_name (minuscules, chiffres et tirets)" ;;
esac
tag="$(input tag)"
valid_tag "$tag"
digest="$(input digest "${DOMESTIK_DIGEST:-}")"
valid_digest "$digest"
delay="${DOMESTIK_DEPLOY_RETRY_DELAY:-2}"
case "$delay" in
  '' | *[!0-9]*) die "DOMESTIK_DEPLOY_RETRY_DELAY invalide : $delay (secondes)" ;;
esac
ensure_pkgs git yq

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
repo="$work/config"
file="envs/$env_name/image.yaml"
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

log "clone du repo de config"
git -c credential.helper= -c "credential.helper=$helper" \
  clone --quiet --depth=1 --single-branch "$DOMESTIK_CONFIG_REPO" "$repo" 2>"$work/err" \
  || die "clone du repo de config impossible : $(head -c 500 "$work/err")"
branch="$(git -C "$repo" symbolic-ref --short HEAD)"

export DOMESTIK_DEPLOY_REPOSITORY="$DOMESTIK_IMAGE" DOMESTIK_DEPLOY_TAG="$tag" DOMESTIK_DEPLOY_DIGEST="$digest"
attempt=1
while :; do
  if [ "$attempt" -gt 1 ]; then
    g fetch --quiet --depth=1 origin "$branch" 2>"$work/err" || die "fetch du repo de config impossible : $(head -c 500 "$work/err")"
    g reset --quiet --hard "origin/$branch"
  fi
  if [ ! -d "$repo/envs/$env_name" ]; then
    log "pas d'environnement $env_name dans le repo de config (envs/$env_name/ absent) : rien à déployer"
    exit 0
  fi
  # yq -i garde les commentaires et l'ordre des clés d'un image.yaml existant.
  [ -f "$repo/$file" ] || printf 'image: {}\n' >"$repo/$file"
  yq -i '.image.repository = strenv(DOMESTIK_DEPLOY_REPOSITORY) | .image.tag = strenv(DOMESTIK_DEPLOY_TAG) | .image.digest = strenv(DOMESTIK_DEPLOY_DIGEST)' "$repo/$file"
  g add -- "$file"
  if g diff --cached --quiet; then
    log "$file déjà à jour ($tag, $digest) : rien à commiter"
    exit 0
  fi
  g commit --quiet -m "chore($env_name): deploy $tag" -- "$file"
  if g push --quiet origin "HEAD:refs/heads/$branch" 2>"$work/err"; then
    log "déployé : $file -> $tag ($digest), branche $branch"
    exit 0
  fi
  # Seule une course (la branche a avancé) justifie un nouvel essai ; un refus de hook ou de
  # branche protégée (« [remote rejected] ») échoue tout de suite avec sa cause.
  case "$(cat "$work/err")" in
    *"[remote rejected]"*) die "push du repo de config refusé par le serveur : $(head -c 500 "$work/err")" ;;
    *non-fast-forward* | *"fetch first"* | *"[rejected]"*) ;;
    *) die "push du repo de config refusé : $(head -c 500 "$work/err")" ;;
  esac
  [ "$attempt" -lt 5 ] || die "push du repo de config refusé 5 fois (commits concurrents) : abandon ($(head -c 500 "$work/err"))"
  log "push refusé, un autre pipeline a commité entre-temps (essai $attempt/5) : nouvel essai"
  sleep "$((delay * attempt))"
  attempt=$((attempt + 1))
done
