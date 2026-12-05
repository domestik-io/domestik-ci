#!/bin/sh
# shellcheck shell=busybox
# Composant push : pousse l'image construite par build vers $DOMESTIK_IMAGE:<tag>, avec crane.
#
# Entrée : tag (obligatoire, ex. dev-1234abcd, 1.4.0-rc.2).
# Lit image.tar (crane push) ou, à défaut, image.ref (crane copy par digest, sans reconstruire).
# Sortie : digest (sha256:…) sur stdout et dans $DOMESTIK_OUTPUT (GitLab : DOMESTIK_DIGEST).
# Variables : DOMESTIK_IMAGE, DOMESTIK_REGISTRY, DOMESTIK_REGISTRY_USER, DOMESTIK_REGISTRY_PASSWORD.
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

need_env DOMESTIK_IMAGE
need_cmd crane
tag="$(input tag)"
case "$tag" in
  [A-Za-z0-9_]*) ;;
  *) die "tag invalide : $tag" ;;
esac
case "$tag" in
  *[!A-Za-z0-9_.-]*) die "tag invalide : $tag" ;;
esac
[ "${#tag}" -le 128 ] || die "tag invalide (plus de 128 caractères)"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
registry_auth "$work/docker"
export DOCKER_CONFIG="$work/docker"
dst="$DOMESTIK_IMAGE:$tag"

if [ -f image.tar ]; then
  log "crane push image.tar -> $dst"
  crane push image.tar "$dst" >&2
elif [ -f image.ref ]; then
  src="$(cat image.ref)"
  log "crane copy $src -> $dst"
  crane copy "$src" "$dst" >&2
else
  die "ni image.tar ni image.ref dans le répertoire de travail (le composant build a-t-il tourné ?)"
fi

digest="$(crane digest "$dst")"
log "poussé : $dst ($digest)"
output digest "$digest"
printf '%s\n' "$digest"
