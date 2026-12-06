#!/bin/sh
# shellcheck shell=sh
# Composant push : pousse l'image construite par build vers $DOMESTIK_IMAGE:<tag>, avec crane.
#
# Entrée : tag (obligatoire, ex. dev-1234abcd, 1.4.0-rc.2).
# Lit image.tar (crane push) ou, à défaut, image.ref (crane copy par digest, sans reconstruire).
# Sorties : digest (sha256:…) sur stdout et dans $DOMESTIK_OUTPUT (GitLab : DOMESTIK_DIGEST) ;
# tag dans $DOMESTIK_OUTPUT (GitLab : DOMESTIK_TAG, tag par défaut de deploy).
# Variables : DOMESTIK_IMAGE, DOMESTIK_REGISTRY, DOMESTIK_REGISTRY_USER, DOMESTIK_REGISTRY_PASSWORD.
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

need_env DOMESTIK_IMAGE
need_cmd crane
tag="$(input tag)"
valid_tag "$tag"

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
  die "neither image.tar nor image.ref in the working directory (did the build component run?)"
fi

digest="$(crane digest "$dst")"
log "pushed: $dst ($digest)"
output digest "$digest"
output tag "$tag"
printf '%s\n' "$digest"
