#!/bin/sh
# shellcheck shell=busybox
# Lance un composant sur un runner GitHub Actions ou Forgejo Actions : son script, dans la même
# image de job que sur GitLab (images.env), avec docker run. Appelé par actions/<composant>.
#
#   gh-run.sh lint|test|build|push|scan
#
# Le dépôt du client ($GITHUB_WORKSPACE) est monté sur /workspace, ce dépôt-ci sur /domestik-ci.
# Les variables INPUT_* et DOMESTIK_* sont transmises par leur nom (docker run -e NOM), jamais par
# leur valeur. Les sorties du composant sont recopiées dans $GITHUB_OUTPUT.
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

component="${1:-}"
case "$component" in
  lint | test | build | push | scan) ;;
  *) die "composant inconnu : ${component:-?} (lint, test, build, push ou scan)" ;;
esac
need_cmd docker
root="$(cd "$(dirname "$0")/.." && pwd)"
workspace="${GITHUB_WORKSPACE:-$(pwd)}"
# shellcheck source=images.env
. "$root/images.env"

cd "$workspace"
case "$component" in
  lint | test)
    image="$(input image "")"
    if [ -z "$image" ]; then
      case "$(resolve_stack)" in
        node) image="$DOMESTIK_NODE_IMAGE" ;;
        python) image="$DOMESTIK_PYTHON_IMAGE" ;;
        php) image="$DOMESTIK_PHP_IMAGE" ;;
        go) image="$DOMESTIK_GO_IMAGE" ;;
      esac
    fi
    ;;
  build)
    strategy="$(input strategy auto)"
    if [ "$strategy" = dockerfile ] || { [ "$strategy" = auto ] && [ -f "$(input dockerfile Dockerfile)" ]; }; then
      image="$DOMESTIK_KANIKO_IMAGE"
    else
      image="$DOMESTIK_CNB_IMAGE"
    fi
    ;;
  push) image="$DOMESTIK_CRANE_IMAGE" ;;
  scan) image="$DOMESTIK_ALPINE_IMAGE" ;;
esac

out=".domestik-output-$component"
rm -f "$out"
# Arguments -e NOM, construits dans "$@" (sh POSIX n'a pas de tableaux).
set --
for name in $(env | grep -oE '^(INPUT|DOMESTIK)_[A-Za-z0-9_]*=' | tr -d = | sort -u); do
  [ "$name" = DOMESTIK_OUTPUT ] || set -- "$@" -e "$name"
done

log "composant $component dans $image"
status=0
docker run --rm \
  -v "$workspace:/workspace" -w /workspace \
  -v "$root:/domestik-ci:ro" \
  "$@" -e "DOMESTIK_OUTPUT=/workspace/$out" \
  --entrypoint "" "$image" sh "/domestik-ci/scripts/$component.sh" || status=$?

if [ -f "$out" ]; then
  if [ -n "${GITHUB_OUTPUT:-}" ]; then cat "$out" >>"$GITHUB_OUTPUT"; fi
  rm -f "$out"
fi
exit "$status"
