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
  contains "$stderr" "[domestik] error:"
}

@test "generated promote and deploy components validate their inputs like the originals" {
  extract promote
  extract deploy
  export DOMESTIK_IMAGE=harbor.example.com/acme-shop/shop
  INPUT_CANDIDATE_TAG='bad tag' INPUT_RELEASE_TAG=1.0.0 run --separate-stderr $SH "$BATS_TEST_TMPDIR/promote.sh"
  [ "$status" -eq 1 ]
  contains "$stderr" "invalid tag"
  DOMESTIK_CONFIG_REPO=file:///nowhere DOMESTIK_CONFIG_TOKEN=x INPUT_ENV=dev INPUT_TAG=dev-1 INPUT_DIGEST=sha256:abc \
    run --separate-stderr $SH "$BATS_TEST_TMPDIR/deploy.sh"
  [ "$status" -eq 1 ]
  contains "$stderr" "invalid digest"
}

@test "generated deploy component waits for promote and push when present" {
  [ "$(yq 'select(documentIndex == 1) | .["domestik:deploy"].needs | length' "$ROOT/templates/deploy.yml")" = 2 ]
  [ "$(yq 'select(documentIndex == 1) | .["domestik:deploy"].needs[0].job' "$ROOT/templates/deploy.yml")" = domestik:promote ]
  [ "$(yq 'select(documentIndex == 1) | .["domestik:deploy"].needs[0].optional' "$ROOT/templates/deploy.yml")" = true ]
  [ "$(yq 'select(documentIndex == 1) | .["domestik:deploy"].needs[1].job' "$ROOT/templates/deploy.yml")" = domestik:push ]
  [ "$(yq 'select(documentIndex == 1) | .["domestik:deploy"].needs[1].optional' "$ROOT/templates/deploy.yml")" = true ]
}

@test "generated branch-rules and changelog components behave like the originals" {
  extract branch-rules
  INPUT_FLOW=gitflow INPUT_BRANCH=feature/x INPUT_TARGET=main run --separate-stderr $SH "$BATS_TEST_TMPDIR/branch-rules.sh"
  [ "$status" -eq 1 ]
  contains "$stderr" "only release/x.y.z and hotfix/x.y.z"
  command -v git-cliff >/dev/null || skip "git-cliff absent"
  extract changelog
  client_repo
  git tag v1.0.0
  stub curl
  DOMESTIK_RELEASE_TOKEN=x GITLAB_CI=true INPUT_MODE=simple INPUT_BRANCH=main run --separate-stderr $SH "$BATS_TEST_TMPDIR/changelog.sh"
  [ "$status" -eq 0 ]
  contains "$stderr" "nothing to release since v1.0.0"
  not_called '^curl'
  # La configuration git-cliff recopiée dans le composant est complète (section Others).
  commit 'random change'
  DOMESTIK_RELEASE_TOKEN=x INPUT_MODE=gitflow INPUT_BRANCH=release/1.0.1 run --separate-stderr $SH "$BATS_TEST_TMPDIR/changelog.sh"
  [ "$status" -eq 0 ]
  contains "$(git --git-dir="$ORIGIN" show release/1.0.1:CHANGELOG.md)" "### Others"
}

# Dans un pipeline de MR, GitLab laisse « $CI_COMMIT_BRANCH » littéral (variable non définie) et le
# shell lit « $CI_COMMIT_BRANCHfeature/x » comme un seul nom : la branche perd son préfixe.
@test "gitlab sources and components never concatenate two variables without braces" {
  run grep -nE '\$[A-Za-z_][A-Za-z0-9_]*\$[A-Za-z_{]' "$ROOT"/gitlab/*.yml "$ROOT"/templates/branch-rules.yml "$ROOT"/templates/flow-*.yml
  # seules les lignes INPUT_* (valeurs YAML GitLab) sont concernées : les scripts shell recopiés sont exclus
  hits="$(printf '%s\n' "$output" | grep -E ':[[:space:]]+INPUT_[A-Z_]+: ' || true)"
  if [ -n "$hits" ]; then
    printf 'concaténation sans accolades :\n%s\n' "$hits" >&2
    return 1
  fi
}
