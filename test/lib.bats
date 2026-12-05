#!/usr/bin/env bats
# Tests de scripts/lib.sh, la bibliothèque commune des scripts de composants.

bats_require_minimum_version 1.5.0

setup() {
  LIB="$BATS_TEST_DIRNAME/../scripts/lib.sh"
}

@test "log writes a prefixed line to stderr only" {
  run --separate-stderr bash -c ". '$LIB'; log 'bonjour'"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$stderr" = "[domestik] bonjour" ]
}

@test "die prints an error and exits 1" {
  run --separate-stderr bash -c ". '$LIB'; die 'raté'; echo jamais"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ "$stderr" = "[domestik] ERREUR: raté" ]
}

@test "need_env fails on a missing variable and names it" {
  run --separate-stderr bash -c "unset DOMESTIK_IMAGE; . '$LIB'; need_env DOMESTIK_IMAGE"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"DOMESTIK_IMAGE"* ]]
}

@test "need_env fails on an empty variable" {
  run --separate-stderr bash -c "DOMESTIK_IMAGE= ; . '$LIB'; need_env DOMESTIK_IMAGE"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"DOMESTIK_IMAGE"* ]]
}

@test "need_env never prints the value of a variable" {
  run --separate-stderr bash -c "export DOMESTIK_REGISTRY_PASSWORD=s3cr3t; unset DOMESTIK_IMAGE; . '$LIB'; need_env DOMESTIK_REGISTRY_PASSWORD DOMESTIK_IMAGE"
  [ "$status" -eq 1 ]
  [[ "$stderr" != *"s3cr3t"* ]]
  [[ "$output" != *"s3cr3t"* ]]
}

@test "need_env succeeds when every variable is set" {
  run bash -c "export DOMESTIK_IMAGE=r/p DOMESTIK_REGISTRY=r; . '$LIB'; need_env DOMESTIK_IMAGE DOMESTIK_REGISTRY && echo ok"
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}

@test "need_cmd fails on a missing command and names it" {
  run --separate-stderr bash -c ". '$LIB'; need_cmd domestik-outil-absent"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"domestik-outil-absent"* ]]
}

@test "lib enables errexit, nounset and pipefail" {
  run bash -c ". '$LIB'; echo \"\$-\"; set -o | grep -E '^pipefail[[:space:]]+on'"
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == *e* ]]
  [[ "${lines[0]}" == *u* ]]
  [[ "${lines[1]}" == pipefail* ]]
}
