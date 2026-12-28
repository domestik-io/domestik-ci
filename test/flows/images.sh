#!/usr/bin/env bash
# Image choisie par les rules: GitLab (et entrées reçues) pour les jobs lint, test et build d'un
# dépôt donné : les jobs tournent dans gitlab-ci-local avec un script remplacé par un echo.
#
#   images.sh <composant> <dossier du dépôt> [entrée=valeur ...]
#
# <composant> : flow-gitflow, flow-simple, lint, test ou build (templates/<composant>.yml, ou
# $TEMPLATES/<composant>.yml). $BUILD_VARIABLES : variables: ajoutées par le client à
# domestik:build (« NOM: valeur », une par ligne) ; $GLOBAL_VARIABLES : variables: globales du fichier
# du client, même forme ; $PROJECT_VARIABLES : variables CI/CD du projet (« NOM=valeur », une par
# ligne). Sortie, une ligne par job, avec les INPUT_* puis les DOMESTIK_INPUT_* reçues :
#   job image PATH=… CONTEXT=… DOCKERFILE=… STRATEGY=… FLOW_PATH=… FLOW_CONTEXT=… …
set -euo pipefail

GITLAB_CI_LOCAL_VERSION=4.77.1
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
component="$1"
repo="$2"
shift 2
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

gcl() {
  if [ -n "${GITLAB_CI_LOCAL:-}" ]; then
    $GITLAB_CI_LOCAL "$@"
  elif command -v gitlab-ci-local >/dev/null 2>&1; then
    gitlab-ci-local "$@"
  else
    npx --yes "gitlab-ci-local@$GITLAB_CI_LOCAL_VERSION" "$@"
  fi
}

case "$component" in
  flow-*) jobs="lint test build" ;;
  *) jobs="$component" ;;
esac

cp -R "$repo/." "$tmp/"
cp "${TEMPLATES:-$root/templates}/$component.yml" "$tmp/component.yml"
{
  if [ -n "${GLOBAL_VARIABLES:-}" ]; then
    printf 'variables:\n'
    printf '%s\n' "$GLOBAL_VARIABLES" | sed 's/^/  /'
  fi
  printf 'include:\n  - local: component.yml\n'
  if [ "$#" -gt 0 ]; then
    printf '    inputs:\n'
    for i in "$@"; do printf '      %s: "%s"\n' "${i%%=*}" "${i#*=}"; done
  fi
  for j in $jobs; do
    image='$DOMESTIK_STACK_IMAGE'
    [ "$j" != build ] || image='$DOMESTIK_BUILD_IMAGE'
    printf '"domestik:%s":\n' "$j"
    printf '  script: ['\''echo "RESULT %s %s PATH=$INPUT_PATH CONTEXT=$INPUT_CONTEXT DOCKERFILE=$INPUT_DOCKERFILE STRATEGY=$INPUT_STRATEGY FLOW_PATH=$DOMESTIK_INPUT_PATH FLOW_CONTEXT=$DOMESTIK_INPUT_CONTEXT FLOW_DOCKERFILE=$DOMESTIK_INPUT_DOCKERFILE FLOW_STRATEGY=$DOMESTIK_INPUT_STRATEGY"'\'']\n' "$j" "$image"
    printf '  artifacts: {when: on_failure}\n'
    if [ "$j" = build ] && [ -n "${BUILD_VARIABLES:-}" ]; then
      printf '  variables:\n'
      printf '%s\n' "$BUILD_VARIABLES" | sed 's/^/    /'
    fi
  done
} >"$tmp/.gitlab-ci.yml"

image_name() { sed -n "s/^DOMESTIK_$1_IMAGE=//p" "$root/images.env"; }
names=()
for n in ALPINE:alpine GO:go PHP:php PYTHON:python NODE:node KANIKO:kaniko CNB:cnb CNB_PHP:cnb-php; do
  names+=(-e "s| $(image_name "${n%:*}") | ${n#*:} |")
done

cd "$tmp"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
git init -q -b main .
git -c user.name=t -c user.email=t@example.com add -A
git -c user.name=t -c user.email=t@example.com commit -qm "feat: x"
git checkout -q -b feature/x
args=()
for j in $jobs; do args+=("domestik:$j"); done
while IFS= read -r v; do
  [ -z "$v" ] || args+=(--variable "$v")
done <<<"${PROJECT_VARIABLES:-}"
gcl --force-shell-executor "${args[@]}" >"$tmp/out" 2>&1 || { cat "$tmp/out" >&2; exit 1; }
for j in $jobs; do
  sed -n "s/.*> RESULT \($j .*\)/\1/p" "$tmp/out" | sed "${names[@]}" | grep . || {
    cat "$tmp/out" >&2
    exit 1
  }
done
