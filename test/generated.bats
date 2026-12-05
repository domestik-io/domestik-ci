#!/usr/bin/env bats
# Le script recopié dans un composant GitLab (templates/<nom>.yml, make generate) se comporte
# comme scripts/<nom>.sh : on l'extrait du composant et on le lance tel quel.

load helpers/common

setup() {
  common_setup
  command -v yq >/dev/null || skip "yq absent"
}

# extract NOM : écrit le script du job domestik:NOM du composant publié dans $WORK/NOM.sh.
extract() {
  yq "select(documentIndex == 1) | .\"domestik:$1\".script[0]" "$ROOT/templates/$1.yml" >"$BATS_TEST_TMPDIR/$1.sh"
}

@test "generated test component runs the stack default command" {
  extract test
  stub go
  touch go.mod
  run --separate-stderr $SH "$BATS_TEST_TMPDIR/test.sh"
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "go test ./..." ]
}

@test "generated build component picks kaniko with a Dockerfile" {
  extract build
  export DOMESTIK_IMAGE=harbor.example.com/acme-shop/shop
  stub_script executor 'for a; do case "$a" in --tar-path=*) : >"${a#--tar-path=}";; esac; done'
  touch Dockerfile
  run --separate-stderr $SH "$BATS_TEST_TMPDIR/build.sh"
  [ "$status" -eq 0 ]
  called "^executor .*--no-push"
  [ -f image.tar ]
}

@test "generated scripts fail like the originals (lib inlined)" {
  extract push
  run --separate-stderr $SH "$BATS_TEST_TMPDIR/push.sh"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"[domestik] ERREUR:"* ]]
}
