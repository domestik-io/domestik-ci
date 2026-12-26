#!/bin/sh
# shellcheck shell=sh
# Composant promote : publie l'image candidate (dernier rc, ou dernière image dev) sous le tag de
# release, par digest et sans reconstruire, après avoir vérifié que le code n'a pas changé.
#
# Entrées :
#   candidate_tag     tag de l'image validée (ex. 1.4.0-rc.3, dev-1234abcd) ; obligatoire sans
#                     candidate_from
#   candidate_from    calcul du candidat, au lieu de candidate_tag (flows) :
#                       rc      le plus grand <release_tag>-rc.<n> du registre (tri numérique sur n,
#                               crane ls) construit depuis la branche de release fusionnée. HEAD
#                               commit de merge : son label de révision est un ancêtre (ou égal) de
#                               la tête de cette branche (HEAD^2). Sinon (squash, rebase,
#                               fast-forward) : le code de sa révision est identique à HEAD, hors
#                               CHANGELOG.md. Les autres rc du même numéro sont ignorés (Gitflow)
#                       parent  dev-<8 premiers caractères de la base de la branche de release> :
#                               HEAD^2^1 (premier parent de la branche domestik/release fusionnée),
#                               HEAD^1 sans merge commit (squash, fast-forward). C'est l'image du
#                               merge de travail sur main d'où la MR de release est partie ; si main
#                               a avancé depuis, le contrôle du code ci-dessous fait échouer (Simple).
#                               L'image doit aussi être celle que dev fait tourner : même digest que
#                               envs/dev/image.yaml du repo de config (squash, rebase : la tête de
#                               main a pu échouer au scan ou ne pas être encore déployée)
#   component         composant du projet, pour candidate_from parent : lit
#                     components/<c>/envs/dev/image.yaml ; défaut DOMESTIK_COMPONENT, vide pour un
#                     projet sans composants
#   release_tag       tag de release (ex. 1.4.0) ; défaut DOMESTIK_VERSION (sortie GitLab de
#                     release-tag), obligatoire. Vide avec DOMESTIK_RELEASE=false (sortie de
#                     release-tag : pas de release dans ce pipeline) : rien à faire, code 0,
#                     sorties digest et tag vides
#   candidate_commit  commit de l'image candidate, seulement si l'image n'a pas de label
#                     org.opencontainers.image.revision (posé par build). Le label fait foi : une
#                     valeur qui le contredit fait échouer le composant.
# Règle : git diff --no-renames --name-only <commit candidat> HEAD ne doit contenir que
# CHANGELOG.md (sans détection de renommage : un fichier supprimé ne passe pas pour le changelog).
# Sinon le composant échoue : on ne reconstruit jamais entre la validation et la prod.
# Sorties : digest (sha256:…) sur stdout et dans $DOMESTIK_OUTPUT (GitLab : DOMESTIK_DIGEST) ;
# tag de release dans $DOMESTIK_OUTPUT (GitLab : DOMESTIK_TAG, tag par défaut de deploy).
# Variables : DOMESTIK_IMAGE, DOMESTIK_REGISTRY, DOMESTIK_REGISTRY_USER, DOMESTIK_REGISTRY_PASSWORD ;
# candidate_from parent : DOMESTIK_CONFIG_REPO, DOMESTIK_CONFIG_TOKEN, DOMESTIK_CONFIG_USER (défaut
# x-access-token), lecture du repo de config.
# Outils : crane, git ; yq en mode parent (installés avec apk s'ils manquent, image alpine du job).
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

if [ -z "${INPUT_RELEASE_TAG:-}" ] && [ "${DOMESTIK_RELEASE:-}" = false ]; then
  log "no release in this pipeline (DOMESTIK_RELEASE=false): nothing to promote"
  # Sorties vides : le dotenv existe toujours (GitLab ne manque jamais l'artifact).
  output digest ""
  output tag ""
  exit 0
fi
need_env DOMESTIK_IMAGE
candidate_tag="$(input candidate_tag "")"
candidate_from="$(input candidate_from "")"
release_tag="$(input release_tag "${DOMESTIK_VERSION:-}")"
commit="$(input candidate_commit "")"
valid_tag "$release_tag"
case "$candidate_from:$candidate_tag" in
  :) die "input candidate_tag or candidate_from is required" ;;
  ?*:?*) die "set candidate_tag or candidate_from, not both" ;;
  rc:* | parent:* | :*) ;;
  *) die "unknown candidate_from: $candidate_from (rc or parent)" ;;
esac
if [ -n "$candidate_tag" ]; then valid_tag "$candidate_tag"; fi
if [ "$candidate_from" = parent ]; then
  need_env DOMESTIK_CONFIG_REPO DOMESTIK_CONFIG_TOKEN
  component="$(input component "${DOMESTIK_COMPONENT:-}")"
  [ -z "$component" ] || valid_component "$component"
  dev_file="$(env_dir "$component" dev)/image.yaml"
  ensure_pkgs crane git yq
else
  ensure_pkgs crane git
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
registry_auth "$work/docker"
export DOCKER_CONFIG="$work/docker"
# Le dépôt peut appartenir à un autre utilisateur que celui du conteneur (GitHub : docker run).
trust_cwd

# revision IMAGE : label org.opencontainers.image.revision de IMAGE (vide s'il n'y en a pas).
revision() {
  crane config "$1" >"$work/config.json" </dev/null || die "cannot read the configuration of image $1"
  tr -d ' \n' <"$work/config.json" | sed -n 's/.*"org\.opencontainers\.image\.revision":"\([0-9a-f]*\)".*/\1/p'
}

case "$candidate_from" in
  rc)
    crane ls "$DOMESTIK_IMAGE" >"$work/tags" 2>"$work/err" || die "cannot list the tags of $DOMESTIK_IMAGE ($(head -c 300 "$work/err"))"
    prefix="$release_tag-rc."
    # Numéros des rc de la release, du plus grand au plus petit.
    while IFS= read -r t; do
      case "$t" in "$prefix"*) ;; *) continue ;; esac
      n="${t#"$prefix"}"
      case "$n" in '' | *[!0-9]*) continue ;; esac
      printf '%s\n' "$n"
    done <"$work/tags" | sort -rn >"$work/rcs"
    [ -s "$work/rcs" ] || die "no $release_tag-rc.<n> image in $DOMESTIK_IMAGE: was the release/$release_tag or hotfix/$release_tag branch built?"
    # Merge commit : tête de la branche fusionnée (HEAD^2), dont le rc doit être un ancêtre. Squash,
    # rebase, fast-forward : pas de second parent, le rc doit avoir le code de HEAD.
    merged="$(git rev-parse --verify -q 'HEAD^2' || true)"
    candidate_tag=
    while IFS= read -r n; do
      rev="$(revision "$DOMESTIK_IMAGE:$prefix$n")" || exit 1
      # Révision absente du clone (branche de release supprimée après un squash ou un rebase) :
      # la forge la sert encore (refs/merge-requests/*, refs/pull/*) ; échec du fetch : rc ignoré.
      case "$rev" in *[!0-9a-f]*) rev= ;; esac
      if [ -n "$rev" ] && ! git cat-file -e "$rev^{commit}" 2>/dev/null </dev/null; then
        log "revision $rev of $prefix$n not in the clone, fetching it"
        git fetch --quiet --no-tags --depth=1 origin "$rev" </dev/null >&2 || log "cannot fetch $rev"
      fi
      if [ -n "$rev" ] && git cat-file -e "$rev^{commit}" 2>/dev/null </dev/null; then
        if [ -n "$merged" ]; then
          if git merge-base --is-ancestor "$rev" "$merged" </dev/null; then candidate_tag="$prefix$n"; break; fi
        elif git diff --no-renames --quiet "$rev" HEAD -- . ':!CHANGELOG.md' </dev/null; then
          candidate_tag="$prefix$n"
          break
        fi
      fi
      if [ -n "$merged" ]; then
        log "skipping $prefix$n: built from ${rev:-an unknown commit}, not from the merged release branch ($merged)"
      else
        log "skipping $prefix$n: built from ${rev:-an unknown commit}, whose code differs from HEAD"
      fi
    done <"$work/rcs"
    [ -n "$candidate_tag" ] || die "no $release_tag-rc.<n> image built from the merged release branch (${merged:-code of HEAD}): build the release branch again"
    ;;
  parent)
    # Base de la branche de release : premier parent de la branche fusionnée (merge commit), sinon
    # premier parent de HEAD (squash, fast-forward).
    base="$(git rev-parse --verify -q 'HEAD^2^1' || git rev-parse --verify -q 'HEAD^1')" \
      || die "HEAD has no parent commit: cannot find the image the release merge request started from"
    candidate_tag="dev-$(printf '%s' "$base" | cut -c1-8)"
    ;;
esac
valid_tag "$candidate_tag"
log "candidate: $candidate_tag"
src="$DOMESTIK_IMAGE:$candidate_tag"
dst="$DOMESTIK_IMAGE:$release_tag"

digest="$(crane digest "$src" 2>"$work/err")" || die "candidate image not found: $src ($(head -c 300 "$work/err"))"
valid_digest "$digest"

# Le label de l'image fait foi : candidate_commit ne sert que si l'image n'en a pas, et ne peut
# jamais le contredire (sinon une entrée mal câblée désactiverait la vérification du code).
label="$(revision "$DOMESTIK_IMAGE@$digest")" || exit 1
if [ -n "$label" ] && [ -n "$commit" ]; then
  # Égaux si l'un est le préfixe de l'autre (SHA court ou complet).
  _n="${#label}"
  if [ "${#commit}" -lt "$_n" ]; then _n="${#commit}"; fi
  _a="$(printf '%s' "$label" | cut -c "1-$_n")"
  _b="$(printf '%s' "$commit" | cut -c "1-$_n")"
  [ "$_a" = "$_b" ] || die "candidate_commit ($commit) contradicts the org.opencontainers.image.revision label of image $src ($label): the label is authoritative, remove the candidate_commit input"
fi
if [ -n "$label" ]; then commit="$label"; fi
[ -n "$commit" ] || die "image $src has no org.opencontainers.image.revision label (built without revision?): set the candidate_commit input"
case "$commit" in
  *[!0-9a-f]* | '') die "invalid candidate commit: $commit" ;;
esac
[ "${#commit}" -ge 7 ] || die "invalid candidate commit: $commit"

if ! git cat-file -e "$commit^{commit}" 2>/dev/null; then
  log "candidate commit $commit not in the clone, fetching it"
  git fetch --quiet --no-tags --depth=1 origin "$commit" >&2 || die "candidate commit $commit not found in the repository"
fi

# Différences de code entre l'image validée et HEAD, CHANGELOG.md mis à part.
git diff --no-renames --name-only "$commit" HEAD >"$work/diff" || die "git diff $commit HEAD failed"
grep -Fvx 'CHANGELOG.md' "$work/diff" >"$work/code" || true
if [ -s "$work/code" ]; then
  log "files changed since the validated image commit ($commit):"
  head -n 50 "$work/code" | sed 's/^/  /' >&2
  die "code differs from the validated image: $src is not built from this code; we never rebuild between validation and prod. Build a new candidate (rc) image from this code."
fi
log "code identical to the validated image ($commit), apart from CHANGELOG.md"

# Tag de release déjà présent (pipeline relancé) : vide s'il n'existe pas encore.
existing="$(crane digest "$dst" 2>/dev/null || true)"

# Mode parent : l'image candidate doit être celle que dev fait tourner ($dev_file du repo
# de config, même digest) : elle a passé test, scan et deploy-dev. Seulement avant une publication :
# si le tag de release existe déjà (reprise après un release-tag en échec), dev a pu bouger depuis
# et rien n'est publié. Identifiants par credential helper (ni URL, ni ligne de commande).
if [ "$candidate_from" = parent ] && [ -z "$existing" ]; then
  export DOMESTIK_CONFIG_USER="${DOMESTIK_CONFIG_USER:-x-access-token}" GIT_TERMINAL_PROMPT=0
  # shellcheck disable=SC2016 # développé par le shell du helper, pas ici
  helper='!f() { test "$1" = get || exit 0; printf "username=%s\npassword=%s\n" "$DOMESTIK_CONFIG_USER" "$DOMESTIK_CONFIG_TOKEN"; }; f'
  git -c credential.helper= -c "credential.helper=$helper" \
    clone --quiet --depth=1 --single-branch "$DOMESTIK_CONFIG_REPO" "$work/config" 2>"$work/err" </dev/null \
    || die "cannot clone the config repo to check the image deployed in dev: $(head -c 500 "$work/err")"
  check_component_dir "$work/config" "$component"
  dev_digest=
  if [ -f "$work/config/$dev_file" ]; then
    dev_digest="$(yq '.image.digest | select(tag == "!!str")' "$work/config/$dev_file" 2>/dev/null || true)"
  fi
  [ "$dev_digest" = "$digest" ] || die "candidate $src ($digest) is not the image deployed in dev ($dev_file of the config repo: ${dev_digest:-no digest}): run the release again once this commit is deployed in dev"
  log "candidate is the image deployed in dev ($digest)"
fi

# Tag de release déjà présent (pipeline relancé) : accepté s'il pointe déjà sur la même image.
if [ -n "$existing" ]; then
  [ "$existing" = "$digest" ] || die "tag $release_tag already exists on another image ($existing): release tags are immutable"
  log "already promoted: $dst ($digest)"
else
  log "crane copy $DOMESTIK_IMAGE@$digest -> $dst"
  crane copy "$DOMESTIK_IMAGE@$digest" "$dst" >&2
  [ "$(crane digest "$dst")" = "$digest" ] || die "digest of $dst differs from the candidate image after the copy"
  log "promoted: $dst ($digest)"
fi
output digest "$digest"
output tag "$release_tag"
printf '%s\n' "$digest"
