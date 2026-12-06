#!/usr/bin/env bats
# Tests de scripts/branch-rules.sh : noms de branches et cibles de MR du flow.

load helpers/common

setup() {
  common_setup
}

# rules FLOW BRANCHE [CIBLE] : lance branch-rules pour un push (sans cible) ou une MR.
rules() {
  INPUT_FLOW="$1" INPUT_BRANCH="$2" INPUT_TARGET="${3:-}" run_script branch-rules
}

@test "branch-rules rejects feature to main in gitflow" {
  rules gitflow feature/login main
  [ "$status" -eq 1 ]
  contains "$stderr" "feature/login -> main"
  contains "$stderr" "only release/x.y.z and hotfix/x.y.z"
}

@test "branch-rules accepts the gitflow merge requests" {
  rules gitflow feature/login develop
  [ "$status" -eq 0 ]
  rules gitflow release/1.4.0 main
  [ "$status" -eq 0 ]
  rules gitflow hotfix/1.4.1 main
  [ "$status" -eq 0 ]
  rules gitflow main develop
  [ "$status" -eq 0 ]
  rules gitflow feature/fix-typo release/1.4.0
  [ "$status" -eq 0 ]
}

@test "branch-rules accepts the operator branches into main in gitflow" {
  rules gitflow domestik/ci-setup
  [ "$status" -eq 0 ]
  rules gitflow domestik/ci-setup main
  [ "$status" -eq 0 ]
  rules gitflow domestik/ci-flow main
  [ "$status" -eq 0 ]
  rules gitflow domestik/ci-flow develop
  [ "$status" -eq 1 ]
  rules gitflow domestik/other main
  [ "$status" -eq 1 ]
  contains "$stderr" "branch name domestik/other"
}

@test "branch-rules rejects other gitflow merge requests" {
  rules gitflow develop main
  [ "$status" -eq 1 ]
  rules gitflow bugfix/x develop
  [ "$status" -eq 1 ]
  contains "$stderr" "branch name bugfix/x"
  rules gitflow feature/x feature/y
  [ "$status" -eq 1 ]
  contains "$stderr" "target"
}

@test "branch-rules checks gitflow branch names on push" {
  for b in main develop feature/login release/1.4.0 hotfix/1.4.1; do
    rules gitflow "$b"
    [ "$status" -eq 0 ]
  done
  for b in wip release/1.4 release/v1.4.0 hotfix/latest feature/; do
    rules gitflow "$b"
    [ "$status" -eq 1 ]
    contains "$stderr" "branch name $b"
  done
}

@test "branch-rules simple accepts any branch and merge request" {
  rules simple wip
  [ "$status" -eq 0 ]
  rules simple anything main
  [ "$status" -eq 0 ]
  rules simple domestik/release main
  [ "$status" -eq 0 ]
}

@test "branch-rules rejects an unknown flow" {
  rules trunk main
  [ "$status" -eq 1 ]
  contains "$stderr" "unknown flow"
}
