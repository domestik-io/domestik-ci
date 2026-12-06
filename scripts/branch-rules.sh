#!/bin/sh
# shellcheck shell=sh
# Composant branch-rules : vérifie le nom de la branche et la cible d'une MR/PR selon le flow.
#
# Entrées :
#   flow    gitflow|simple (défaut gitflow)
#   branch  branche poussée, ou branche source de la MR, obligatoire
#   target  branche cible de la MR ; vide pour un push
# Gitflow :
#   noms       main, develop, feature/<nom>, release/x.y.z, hotfix/x.y.z ; domestik/ci-setup et
#              domestik/ci-flow (branches de l'opérateur : mise en place et changement du fichier CI)
#   cibles     main     <- release/x.y.z, hotfix/x.y.z, domestik/ci-setup, domestik/ci-flow (ces
#                          deux merges ne sont pas des releases : rien n'est tagué ni déployé)
#              develop  <- feature/*, release/*, hotfix/*, main (retour après une release)
#              release/x.y.z, hotfix/x.y.z <- feature/* (correctifs de stabilisation)
# Simple : toute branche, toute MR (le flow n'impose pas de noms).
# Aucune variable, aucun outil en dehors du shell.
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

flow="$(input flow gitflow)"
branch="$(input branch)"
target="$(input target "")"

case "$flow" in
  simple)
    log "simple flow: no branch naming rule (${branch}${target:+ -> $target})"
    exit 0
    ;;
  gitflow) ;;
  *) die "unknown flow: $flow (gitflow or simple)" ;;
esac

# kind NOM : catégorie gitflow d'une branche (main, develop, feature, release, hotfix), vide si
# le nom ne suit pas le flow.
kind() {
  case "$1" in
    main | develop) echo "$1" ;;
    domestik/ci-setup | domestik/ci-flow) echo operator ;;
    feature/?*) echo feature ;;
    release/* | hotfix/*)
      if (valid_version "${1#*/}") 2>/dev/null; then echo "${1%%/*}"; fi
      ;;
  esac
  return 0
}

names="main, develop, feature/<name>, release/x.y.z or hotfix/x.y.z"
src="$(kind "$branch")"
[ -n "$src" ] || die "branch name $branch does not follow gitflow: expected $names"
if [ -z "$target" ]; then
  log "branch $branch follows gitflow"
  exit 0
fi

dst="$(kind "$target")"
case "$dst:$src" in
  main:release | main:hotfix | main:operator) ;;
  main:*) die "merge request $branch -> $target refused: only release/x.y.z and hotfix/x.y.z branches (and the operator branches domestik/ci-setup, domestik/ci-flow) merge into main" ;;
  develop:feature | develop:release | develop:hotfix | develop:main) ;;
  develop:*) die "merge request $branch -> $target refused: develop takes feature/*, release/*, hotfix/* and main" ;;
  release:feature | hotfix:feature) ;;
  release:* | hotfix:*) die "merge request $branch -> $target refused: release and hotfix branches only take feature/* fixes" ;;
  *) die "merge request $branch -> $target refused: the target must be develop, main, release/x.y.z or hotfix/x.y.z" ;;
esac
log "merge request $branch -> $target follows gitflow"
