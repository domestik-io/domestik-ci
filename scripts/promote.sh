#!/bin/sh
# shellcheck shell=sh
# Composant promote : publie l'image candidate (dernier rc, ou dernière image dev) sous le tag de
# release, par digest et sans reconstruire, après avoir vérifié que le code n'a pas changé.
#
# Entrées :
#   candidate_tag     tag de l'image validée (ex. 1.4.0-rc.3, dev-1234abcd), obligatoire
#   release_tag       tag de release (ex. 1.4.0), obligatoire
#   candidate_commit  commit de l'image candidate ; défaut : son label org.opencontainers.image.revision
#                     (posé par le composant build)
# Règle : git diff --name-only <commit candidat> HEAD ne doit contenir que CHANGELOG.md. Sinon le
# composant échoue : on ne reconstruit jamais entre la validation et la prod.
# Sortie : digest (sha256:…) sur stdout et dans $DOMESTIK_OUTPUT (GitLab : DOMESTIK_DIGEST).
# Variables : DOMESTIK_IMAGE, DOMESTIK_REGISTRY, DOMESTIK_REGISTRY_USER, DOMESTIK_REGISTRY_PASSWORD.
# Outils : crane, git (installés avec apk s'ils manquent, dans l'image alpine du job).
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

need_env DOMESTIK_IMAGE
candidate_tag="$(input candidate_tag)"
release_tag="$(input release_tag)"
commit="$(input candidate_commit "")"
valid_tag "$candidate_tag"
valid_tag "$release_tag"
ensure_pkgs crane git

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
registry_auth "$work/docker"
export DOCKER_CONFIG="$work/docker"
src="$DOMESTIK_IMAGE:$candidate_tag"
dst="$DOMESTIK_IMAGE:$release_tag"

digest="$(crane digest "$src" 2>"$work/err")" || die "image candidate introuvable : $src ($(head -c 300 "$work/err"))"
valid_digest "$digest"

if [ -z "$commit" ]; then
  crane config "$DOMESTIK_IMAGE@$digest" >"$work/config.json" || die "configuration de l'image $src illisible"
  commit="$(tr -d ' \n' <"$work/config.json" | sed -n 's/.*"org\.opencontainers\.image\.revision":"\([0-9a-f]*\)".*/\1/p')"
  [ -n "$commit" ] || die "l'image $src n'a pas de label org.opencontainers.image.revision (construite sans revision ?) : passer l'entrée candidate_commit"
fi
case "$commit" in
  *[!0-9a-f]* | '') die "commit candidat invalide : $commit" ;;
esac
[ "${#commit}" -ge 7 ] || die "commit candidat invalide : $commit"

# Le dépôt peut appartenir à un autre utilisateur que celui du conteneur (GitHub : docker run).
git config --global --add safe.directory "$(pwd)" 2>/dev/null || true
if ! git cat-file -e "$commit^{commit}" 2>/dev/null; then
  log "commit candidat $commit absent du clone, récupération"
  git fetch --quiet --no-tags --depth=1 origin "$commit" >&2 || die "commit candidat $commit introuvable dans le dépôt"
fi

# Différences de code entre l'image validée et HEAD, CHANGELOG.md mis à part.
git diff --name-only "$commit" HEAD >"$work/diff" || die "git diff $commit HEAD impossible"
grep -vx 'CHANGELOG.md' "$work/diff" >"$work/code" || true
if [ -s "$work/code" ]; then
  log "fichiers modifiés depuis le commit de l'image validée ($commit) :"
  head -n 50 "$work/code" | sed 's/^/  /' >&2
  die "le code diffère de l'image validée $src : on ne reconstruit pas entre la validation et la prod. Refaire une image candidate (rc) depuis ce code."
fi
log "code identique à l'image validée ($commit), CHANGELOG.md mis à part"

# Tag de release déjà présent (pipeline relancé) : accepté s'il pointe déjà sur la même image.
if existing="$(crane digest "$dst" 2>/dev/null)"; then
  [ "$existing" = "$digest" ] || die "le tag $release_tag existe déjà sur une autre image ($existing) : les tags de release sont immuables"
  log "déjà promu : $dst ($digest)"
else
  log "crane copy $DOMESTIK_IMAGE@$digest -> $dst"
  crane copy "$DOMESTIK_IMAGE@$digest" "$dst" >&2
  [ "$(crane digest "$dst")" = "$digest" ] || die "digest de $dst différent de l'image candidate après la copie"
  log "promu : $dst ($digest)"
fi
output digest "$digest"
printf '%s\n' "$digest"
