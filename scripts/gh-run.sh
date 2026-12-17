#!/bin/sh
# shellcheck shell=sh
# Lance un composant sur un runner GitHub Actions ou Forgejo Actions : son script, dans la même
# image de job que sur GitLab (images.env), avec docker run. Appelé par actions/<composant>.
#
#   gh-run.sh lint|test|build|push|scan|promote|deploy|changelog|release-tag|branch-rules
#
# Le dépôt du client ($GITHUB_WORKSPACE) est monté sur /workspace, ce dépôt-ci sur /domestik-ci :
# gh-run.sh doit donc tourner sur l'hôte du runner, pas dans un conteneur (job « container: »,
# act_runner en mode conteneur), sinon ces chemins ne sont pas ceux que voit le démon Docker.
# Les variables sont transmises par leur nom (docker run -e NOM), jamais par leur valeur, et
# seulement celles dont le composant a besoin : lint et test (scripts tiers, postinstall…) ne
# reçoivent aucun identifiant. Les sorties du composant sont recopiées dans $GITHUB_OUTPUT.
# Le composant tourne avec umask 0000 (comme sur un runner GitLab) : le runner, qui n'est pas
# l'utilisateur du conteneur, peut ensuite nettoyer le workspace.
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

component="${1:-}"
case "$component" in
  lint | test | build | push | scan | promote | deploy | changelog | release-tag | branch-rules) ;;
  *) die "unknown component: ${component:-?} (lint, test, build, push, scan, promote, deploy, changelog, release-tag or branch-rules)" ;;
esac
need_cmd docker
root="$(cd "$(dirname "$0")/.." && pwd)"
workspace="${GITHUB_WORKSPACE:-$(pwd)}"
# shellcheck source=images.env
. "$root/images.env"

if [ -f /.dockerenv ] || [ -f /run/.containerenv ]; then
  log "warning: gh-run.sh is running inside a container: the -v $workspace and -v $root mounts refer to paths on the Docker daemon host, which may not exist (a host-mode runner is expected)"
fi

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
      # jammy-full (buildpack PHP) pour un projet PHP, jammy-base sinon.
      if [ -f "$(input context .)/composer.json" ]; then
        image="$DOMESTIK_CNB_PHP_IMAGE"
      else
        image="$DOMESTIK_CNB_IMAGE"
      fi
      # L'image Paketo tourne sous l'utilisateur cnb (uid 1002), le workspace appartient à celui
      # du runner : lifecycle doit pouvoir y écrire (application, image.ref).
      chmod -R a+rwX "$workspace"
    fi
    ;;
  push) image="$DOMESTIK_CRANE_IMAGE" ;;
  scan | promote | deploy | changelog | release-tag | branch-rules) image="$DOMESTIK_ALPINE_IMAGE" ;;
esac

out=".domestik-output-$component"
rm -f "$out"
# Variables transmises : toutes les INPUT_*, les DOMESTIK_* dont le composant a besoin, et les BP_*
# pour un build buildpacks.
case "$component" in
  lint | test | branch-rules) pass='^INPUT_' ;;
  # Jeton de release seulement (ni registre, ni repo de config) ; DOMESTIK_PLATFORM=github, posé
  # par l'action, remplace les variables GITHUB_* qui ne sont pas transmises.
  changelog | release-tag) pass='^(INPUT_|DOMESTIK_PLATFORM$|DOMESTIK_RELEASE_TOKEN$|DOMESTIK_RELEASE_USER$)' ;;
  build)
    if [ "$image" = "$DOMESTIK_CNB_IMAGE" ] || [ "$image" = "$DOMESTIK_CNB_PHP_IMAGE" ]; then
      # BP_* : configuration des buildpacks Paketo (BP_NODE_VERSION…), comme sur GitLab.
      pass='^(INPUT_|BP_|DOMESTIK_IMAGE$|DOMESTIK_REGISTRY$|DOMESTIK_REGISTRY_USER$|DOMESTIK_REGISTRY_PASSWORD$)'
    else
      pass='^(INPUT_|DOMESTIK_IMAGE$)'
    fi
    ;;
  *) pass='^(INPUT_|DOMESTIK_)' ;;
esac
# Arguments -e NOM, construits dans "$@" (sh POSIX n'a pas de tableaux).
set --
for name in $(env | grep -oE '^(INPUT|DOMESTIK|BP)_[A-Za-z0-9_]*=' | tr -d = | grep -E "$pass" | sort -u); do
  [ "$name" = DOMESTIK_OUTPUT ] || set -- "$@" -e "$name"
done

log "component $component in $image"
status=0
docker run --rm \
  -v "$workspace:/workspace" -w /workspace \
  -v "$root:/domestik-ci:ro" \
  "$@" -e "DOMESTIK_OUTPUT=/workspace/$out" \
  --entrypoint "" "$image" sh -c 'umask 0000 && exec sh "$0"' "/domestik-ci/scripts/$component.sh" || status=$?

if [ -f "$out" ]; then
  if [ -n "${GITHUB_OUTPUT:-}" ]; then cat "$out" >>"$GITHUB_OUTPUT"; fi
  rm -f "$out"
fi
exit "$status"
