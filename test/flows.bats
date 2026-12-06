#!/usr/bin/env bats
# Pipelines des composants de flow (templates/flow-*.yml, .github/workflows/{gitflow,simple}.yml) :
# jobs actifs par événement comparés aux golden de test/flows/ (make golden les réécrit), puis
# invariants du tableau 7.1 et des rulings R8/R9/R17 : push et promote jamais dans le même
# pipeline, deploy après test et scan, un déploiement à la fois par environnement.

load helpers/common

# Rendu des quatre pipelines (flow x plateforme) une seule fois, dans $BATS_FILE_TMPDIR : les
# invariants portent sur ce rendu, pas sur les golden (qui pourraient être faux).
setup_file() {
  command -v yq >/dev/null || return 0
  if ! command -v gitlab-ci-local >/dev/null && ! command -v npx >/dev/null && [ -z "${GITLAB_CI_LOCAL:-}" ]; then
    return 0
  fi
  local p f
  for p in gitlab github; do
    for f in gitflow simple; do
      bash "$BATS_TEST_DIRNAME/flows/render.sh" "$p" "$f" >"$BATS_FILE_TMPDIR/$p-$f.txt"
    done
  done
  touch "$BATS_FILE_TMPDIR/rendered"
}

setup() {
  common_setup
  command -v yq >/dev/null || skip "yq absent"
}

# need_render : saute le test si setup_file n'a pas pu rendre les pipelines.
need_render() {
  [ -f "$BATS_FILE_TMPDIR/rendered" ] || skip "gitlab-ci-local (ou npx) absent"
}

# blocks FICHIER : un événement par ligne (« == nom » suivi de ses jobs, joints par « | »).
blocks() {
  awk '/^== / { if (b != "") print b; b = $0; next } { b = b " | " $0 } END { if (b != "") print b }' "$1"
}

@test "flows render expected jobs" {
  need_render
  for p in gitlab github; do
    for f in gitflow simple; do
      golden="$BATS_TEST_DIRNAME/flows/$p-$f.txt"
      if [ -n "${UPDATE_GOLDEN:-}" ]; then cp "$BATS_FILE_TMPDIR/$p-$f.txt" "$golden"; fi
      diff -u "$golden" "$BATS_FILE_TMPDIR/$p-$f.txt"
    done
  done
}

@test "flows never push and promote in the same pipeline" {
  need_render
  for f in "$BATS_FILE_TMPDIR"/gitlab-*.txt; do
    blocks "$f" >"$BATS_TEST_TMPDIR/blocks"
    while IFS= read -r b; do
      case "$b" in
        *"domestik:push ("*"domestik:promote ("* | *"domestik:promote ("*"domestik:push ("*)
          printf 'push et promote dans le même pipeline : %s\n' "$b" >&2
          return 1
          ;;
      esac
    done <"$BATS_TEST_TMPDIR/blocks"
    grep -q 'domestik:promote (' "$f"
  done
  for f in "$BATS_FILE_TMPDIR"/github-*.txt; do
    blocks "$f" >"$BATS_TEST_TMPDIR/blocks"
    while IFS= read -r b; do
      case "$b" in
        *", push, "*"release :"* | *"release :"*", push, "*)
          printf 'push et promote dans le même run : %s\n' "$b" >&2
          return 1
          ;;
      esac
    done <"$BATS_TEST_TMPDIR/blocks"
    grep -q 'release : release-tag, promote' "$f"
  done
}

@test "flows deploy only after test and scan" {
  need_render
  for f in "$BATS_FILE_TMPDIR"/gitlab-*.txt; do
    grep -E '^domestik:deploy-(dev|staging) ' "$f" >"$BATS_TEST_TMPDIR/deploys" || true
    [ -s "$BATS_TEST_TMPDIR/deploys" ]
    while IFS= read -r l; do
      contains "$l" "domestik:test"
      contains "$l" "domestik:scan"
      contains "$l" "domestik:push"
    done <"$BATS_TEST_TMPDIR/deploys"
    grep '^domestik:deploy-prod ' "$f" >"$BATS_TEST_TMPDIR/deploys"
    while IFS= read -r l; do contains "$l" "needs [domestik:promote]"; done <"$BATS_TEST_TMPDIR/deploys"
  done
  for f in "$BATS_FILE_TMPDIR"/github-*.txt; do
    # Le scan est une étape du job build : deploy attend test et build.
    grep -E '^deploy-(dev|staging)' "$f" >"$BATS_TEST_TMPDIR/deploys"
    while IFS= read -r l; do contains "$l" "[needs test,build]"; done <"$BATS_TEST_TMPDIR/deploys"
    grep -q 'build : build, tag, push, scan' "$f"
  done
}

@test "flows serialize deployments per environment and fetch the whole history" {
  for f in gitflow simple; do
    t="$ROOT/templates/flow-$f.yml"
    for j in $(yq 'select(documentIndex == 1) | keys | .[] | select(test("^domestik:deploy-"))' "$t"); do
      env="${j#domestik:deploy-}"
      [ "$(yq "select(documentIndex == 1) | .[\"$j\"].resource_group" "$t")" = "domestik-deploy-$env" ]
      [ "$(yq "select(documentIndex == 1) | .[\"$j\"].variables.GIT_DEPTH" "$t")" = 0 ]
    done
    w="$ROOT/.github/workflows/$f.yml"
    for j in $(yq '.jobs | keys | .[] | select(test("^deploy-"))' "$w"); do
      env="${j#deploy-}"
      env="${env%-manual}"
      [ "$(yq ".jobs[\"$j\"].concurrency.group" "$w")" = "domestik-deploy-$env" ]
      [ "$(yq ".jobs[\"$j\"].concurrency.cancel-in-progress" "$w")" = false ]
      [ "$(yq ".jobs[\"$j\"].steps[0].with.fetch-depth" "$w")" = 0 ]
    done
  done
}

@test "flows skip tag pipelines and duplicate branch pipelines" {
  for f in gitflow simple; do
    t="$ROOT/templates/flow-$f.yml"
    [ "$(yq 'select(documentIndex == 1) | .workflow.rules[] | select(.if == "$CI_COMMIT_TAG") | .when' "$t")" = never ]
    [ "$(yq 'select(documentIndex == 1) | .workflow.rules[] | select(.if | test("CI_OPEN_MERGE_REQUESTS")) | .when' "$t")" = never ]
  done
  # Gitflow : une MR release -> main ouverte ne supprime pas les pipelines de release (rc), ni
  # une MR main -> develop ceux de main (prod).
  contains "$(yq 'select(documentIndex == 1) | .workflow.rules[] | select(.if | test("CI_OPEN_MERGE_REQUESTS")) | .if' "$ROOT/templates/flow-gitflow.yml")" 'feature'
  contains "$(yq 'select(documentIndex == 1) | .workflow.rules[] | select(.if | test("CI_OPEN_MERGE_REQUESTS")) | .if' "$ROOT/templates/flow-simple.yml")" '!= "main"'
}

@test "flow jobs run the same scripts as the unit components" {
  for f in gitflow simple; do
    t="$ROOT/templates/flow-$f.yml"
    for c in branch-rules lint test build push scan changelog release-tag promote deploy; do
      job="domestik:$c"
      [ "$c" != deploy ] || job="domestik:deploy-dev"
      yq "select(documentIndex == 1) | .[\"$job\"].script[-1]" "$t" >"$BATS_TEST_TMPDIR/flow.sh"
      yq "select(documentIndex == 1) | .[\"domestik:$c\"].script[0]" "$ROOT/templates/$c.yml" >"$BATS_TEST_TMPDIR/unit.sh"
      cmp -s "$BATS_TEST_TMPDIR/flow.sh" "$BATS_TEST_TMPDIR/unit.sh" || { echo "$f $job" >&2; return 1; }
    done
  done
}

@test "flows publish the domestik / status job last" {
  for f in gitflow simple; do
    [ "$(yq 'select(documentIndex == 1) | .["domestik / status"].stage' "$ROOT/templates/flow-$f.yml")" = .post ]
    w="$ROOT/.github/workflows/$f.yml"
    [ "$(yq '.jobs.status.if' "$w")" = 'always()' ]
    # status attend tous les autres jobs.
    [ "$(yq '.jobs | keys | .[] | select(. != "status")' "$w" | sort)" = "$(yq '.jobs.status.needs[]' "$w" | sort)" ]
  done
}
