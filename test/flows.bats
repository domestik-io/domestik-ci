#!/usr/bin/env bats
# Pipelines des composants de flow (templates/flow-*.yml, .github/workflows/{gitflow,simple}.yml) :
# jobs actifs par événement comparés aux golden de test/flows/ (make golden les réécrit), puis
# invariants du tableau 7.1 et des rulings R8/R9/R17/R20-R25 : push et promote jamais dans le même
# pipeline, push après test, deploy après test et scan, tag après promote, un déploiement à la fois
# par environnement, un job hors .pre/.post dans chaque pipeline GitLab, détection ancrée des
# merges de release (Simple).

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
        *", push, "*"| release "* | *"| release "*", push, "*)
          printf 'push et promote dans le même run : %s\n' "$b" >&2
          return 1
          ;;
      esac
    done <"$BATS_TEST_TMPDIR/blocks"
    grep -qE '^release( \[environment dev\])? : release-version, promote, release-tag' "$f"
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
    [ -s "$BATS_TEST_TMPDIR/deploys" ]
    while IFS= read -r l; do contains "$l" "domestik:promote,"; done <"$BATS_TEST_TMPDIR/deploys"
  done
  for f in "$BATS_FILE_TMPDIR"/github-*.txt; do
    # Le scan est une étape du job build : deploy attend test et build.
    grep -E '^deploy-(dev|staging)' "$f" >"$BATS_TEST_TMPDIR/deploys"
    while IFS= read -r l; do contains "$l" "[needs test,build]"; done <"$BATS_TEST_TMPDIR/deploys"
    grep -q '^build \[needs lint,test\] : build, tag, push, scan' "$f"
  done
}

@test "flows publish images only after test, and tag releases only after promote" {
  need_render
  for f in "$BATS_FILE_TMPDIR"/gitlab-*.txt; do
    grep '^domestik:push ' "$f" >"$BATS_TEST_TMPDIR/push"
    [ -s "$BATS_TEST_TMPDIR/push" ]
    while IFS= read -r l; do contains "$l" "domestik:test"; contains "$l" "domestik:lint"; done <"$BATS_TEST_TMPDIR/push"
    grep '^domestik:release-tag ' "$f" >"$BATS_TEST_TMPDIR/tag"
    [ -s "$BATS_TEST_TMPDIR/tag" ]
    while IFS= read -r l; do contains "$l" "needs [domestik:promote]"; done <"$BATS_TEST_TMPDIR/tag"
    grep '^domestik:promote ' "$f" >"$BATS_TEST_TMPDIR/promote"
    while IFS= read -r l; do contains "$l" "needs [domestik:release-version]"; done <"$BATS_TEST_TMPDIR/promote"
  done
  for f in "$BATS_FILE_TMPDIR"/github-*.txt; do
    grep '^build ' "$f" >"$BATS_TEST_TMPDIR/build"
    [ -s "$BATS_TEST_TMPDIR/build" ]
    while IFS= read -r l; do contains "$l" "[needs lint,test]"; done <"$BATS_TEST_TMPDIR/build"
  done
  # GitHub : build attend que test réussisse et que lint réussisse ou soit sauté.
  for w in "$ROOT"/.github/workflows/gitflow.yml "$ROOT"/.github/workflows/simple.yml; do
    contains "$(yq '.jobs.build.if' "$w")" "needs.test.result == 'success'"
    contains "$(yq '.jobs.build.if' "$w")" "needs.lint.result == 'skipped'"
  done
}

@test "flows give every GitLab pipeline a job outside .pre and .post" {
  need_render
  # GitLab ne crée pas de pipeline qui n'a que des jobs .pre/.post : la MR n'aurait aucun check.
  for f in "$BATS_FILE_TMPDIR"/gitlab-*.txt; do
    blocks "$f" >"$BATS_TEST_TMPDIR/blocks"
    while IFS= read -r b; do
      printf '%s\n' "$b" | tr '|' '\n' | grep -vE '^ *== |\((\.pre|\.post), ' | grep -q . \
        || { printf 'pipeline sans job hors .pre/.post : %s\n' "$b" >&2; return 1; }
    done <"$BATS_TEST_TMPDIR/blocks"
  done
  grep -A3 '^== merge request domestik/release' "$BATS_FILE_TMPDIR/gitlab-simple.txt" | grep -q '^domestik:release-check (test, '
  grep -A3 '^== pull request domestik/release' "$BATS_FILE_TMPDIR/github-simple.txt" | grep -q '^release-check : changelog'
}

@test "flows recognize only anchored release merges in simple" {
  need_render
  for p in gitlab github; do
    blocks "$BATS_FILE_TMPDIR/$p-simple.txt" >"$BATS_TEST_TMPDIR/blocks"
    for e in "mentioning domestik/release" "with chore(release): inside"; do
      b="$(grep -F "$e" "$BATS_TEST_TMPDIR/blocks")"
      [ -n "$b" ]
      contains "$b" "changelog"
      excludes "$b" "promote"
      excludes "$b" "release-version"
    done
    for e in "== merge domestik/release on main |" "== squash domestik/release on main |"; do
      b="$(grep -F "$e" "$BATS_TEST_TMPDIR/blocks")"
      contains "$b" "promote"
      excludes "$b" "changelog"
    done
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

@test "flows declare the GitLab environment of each deploy job (dev, staging, production)" {
  # Le nom `production` est celui de l'environnement protégé que pose l'opérateur (et celui du
  # workflow GitHub). Le composant unitaire deploy, lui, nomme le sien d'après son entrée `env`.
  for f in gitflow simple; do
    t="$ROOT/templates/flow-$f.yml"
    [ "$(yq 'select(documentIndex == 1) | .["domestik:deploy-dev"].environment.name' "$t")" = dev ]
    [ "$(yq 'select(documentIndex == 1) | .["domestik:deploy-prod"].environment.name' "$t")" = production ]
    if [ "$f" = gitflow ]; then
      [ "$(yq 'select(documentIndex == 1) | .["domestik:deploy-staging"].environment.name' "$t")" = staging ]
    else
      [ "$(yq 'select(documentIndex == 1) | .["domestik:deploy-staging"]' "$t")" = null ]
    fi
    # Tout job deploy-* a un environnement, du même nom que son suffixe (prod -> production).
    for j in $(yq 'select(documentIndex == 1) | keys | .[] | select(test("^domestik:deploy-"))' "$t"); do
      env="${j#domestik:deploy-}"
      [ "$env" != prod ] || env=production
      [ "$(yq "select(documentIndex == 1) | .[\"$j\"].environment.name" "$t")" = "$env" ]
    done
    # Sur GitHub, l'approbation manuelle de la prod utilise le même environnement.
    [ "$(yq '.jobs["deploy-prod-manual"].environment' "$ROOT/.github/workflows/$f.yml")" = production ]
  done
}

# GitLab ne donne une variable CI à portée d'environnement qu'au job qui déclare cet
# environnement : un job sans lui perd ses identifiants, un job en trop les reçoit (lint, test).
# `action: access` donne les variables sans créer de déploiement.
@test "gitlab jobs that read a secret declare its environment" {
  for f in gitflow simple; do
    t="$ROOT/templates/flow-$f.yml"
    promote=domestik-registry
    # Simple : promote compare l'image candidate à envs/dev/image.yaml du repo de config.
    [ "$f" = gitflow ] || promote=dev
    {
      echo "domestik:build domestik-registry access"
      echo "domestik:push domestik-registry access"
      echo "domestik:scan domestik-registry access"
      echo "domestik:promote $promote access"
      echo "domestik:changelog domestik-release access"
      echo "domestik:release-version domestik-release access"
      echo "domestik:release-tag domestik-release access"
      echo "domestik:deploy-dev dev -"
      echo "domestik:deploy-prod production -"
      [ "$f" != gitflow ] || echo "domestik:deploy-staging staging -"
    } | sort >"$BATS_TEST_TMPDIR/expected"
    # Un job hors de cette table qui déclare un environnement fait une ligne en trop.
    yq 'select(documentIndex == 1) | to_entries | .[] | select(.key != "workflow" and .value.environment != null) | .key + " " + .value.environment.name + " " + (.value.environment.action // "-")' "$t" \
      | sort >"$BATS_TEST_TMPDIR/actual"
    diff -u "$BATS_TEST_TMPDIR/expected" "$BATS_TEST_TMPDIR/actual"
  done
}

@test "gitlab unit components declare the environment of their secrets" {
  # "name action" de l'environnement du job domestik:<composant> ("-" : sans action).
  env_of() {
    yq "select(documentIndex == 1) | .[\"domestik:$1\"].environment | .name + \" \" + (.action // \"-\")" "$ROOT/templates/$1.yml"
  }
  # « $[ » et « [ » séparés : bats-lint refuse les deux crochets accolés.
  input='$['
  for c in build push scan; do
    [ "$(env_of "$c")" = "domestik-registry access" ]
  done
  for c in changelog release-tag; do
    [ "$(env_of "$c")" = "domestik-release access" ]
  done
  [ "$(env_of promote)" = "${input}[ inputs.environment ]] access" ]
  [ "$(yq 'select(documentIndex == 0) | .spec.inputs.environment.default' "$ROOT/templates/promote.yml")" = domestik-registry ]
  [ "$(env_of deploy)" = "${input}[ inputs.env ]] -" ]
  for c in branch-rules lint test; do
    run yq "select(documentIndex == 1) | .[] | select(has(\"environment\")) | .environment" "$ROOT/templates/$c.yml"
    [ "$status" -eq 0 ]
    [ "$output" = "" ]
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
    for c in branch-rules lint test build push scan changelog release-tag release-version release-check promote deploy; do
      job="domestik:$c"
      case "$c" in
        deploy) job="domestik:deploy-dev" ;;
        release-version) c=release-tag ;;
        release-check) [ "$f" = simple ] || continue; c=changelog ;;
      esac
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

@test "github flows use github.token for the release jobs and may set commit statuses" {
  for f in gitflow simple; do
    w="$ROOT/.github/workflows/$f.yml"
    # Pas de nouveau secret : DOMESTIK_RELEASE_TOKEN reste propre à GitLab.
    excludes "$(cat "$w")" DOMESTIK_RELEASE_TOKEN
    [ "$(yq '.jobs.changelog.permissions.statuses' "$w")" = write ]
    [ "$(yq '.jobs.changelog.steps[-1].with.token // ""' "$w")" = "" ]
    # Sans release (release=false), ni promote, ni tag, ni deploy-prod.
    [ "$(yq '.jobs.release.steps[] | select(.id == "promote") | .if' "$w")" = "steps.release-version.outputs.release == 'true'" ]
    [ "$(yq '.jobs.release.steps[] | select(.id == "release-tag") | .if' "$w")" = "steps.release-version.outputs.release == 'true'" ]
    contains "$(yq '.jobs.deploy-prod.if' "$w")" "needs.release.outputs.release == 'true'"
  done
}

# A01/B08 (contrat C1) : sur GitHub, prod_approval manual ne déploie jamais la prod au merge de
# release (GitHub Free : pas de relecteur sur l'environnement production) ; seul un
# workflow_dispatch sur main lance deploy-prod-manual, qui déploie le dernier tag v<x.y.z>.
@test "github flows deploy prod in manual mode only from a workflow_dispatch on main" {
  for f in gitflow simple; do
    w="$ROOT/.github/workflows/$f.yml"
    cond="$(yq '.jobs.deploy-prod-manual.if' "$w")"
    contains "$cond" "github.event_name == 'workflow_dispatch'"
    contains "$cond" "github.ref == 'refs/heads/main'"
    contains "$cond" "inputs.prod_approval == 'manual'"
    excludes "$cond" "needs.release"
    [ "$(yq '.jobs.deploy-prod-manual.needs // ""' "$w")" = "" ]
    [ "$(yq '.jobs.deploy-prod-manual.steps[] | select(.uses == "domestik-io/domestik-ci/actions/deploy@v1") | .with.version_from' "$w")" = latest-tag ]
    [ "$(yq '.jobs.deploy-prod-manual.steps[] | select(.uses == "domestik-io/domestik-ci/actions/deploy@v1") | .with.tag // ""' "$w")" = "" ]
    # Le job release tague et promeut, sans jamais déployer.
    [ "$(yq '[.jobs.release.steps[] | select(.uses // "" | test("actions/deploy@"))] | length' "$w")" = 0 ]
    contains "$(yq '.jobs.deploy-prod.if' "$w")" "inputs.prod_approval != 'manual'"
  done
  need_render
  for f in gitflow simple; do
    blocks "$BATS_FILE_TMPDIR/github-$f.txt" >"$BATS_TEST_TMPDIR/blocks"
    b="$(grep -F "== merge" "$BATS_TEST_TMPDIR/blocks" | grep -F "prod_approval manual")"
    [ -n "$b" ]
    # Simple : release a un environnement, entre le nom du job et ses étapes.
    contains "${b/ \[environment dev\]/}" "release : release-version, promote, release-tag"
    excludes "$b" "deploy-prod"
    b="$(grep -F "== dispatch on main, prod_approval manual |" "$BATS_TEST_TMPDIR/blocks")"
    contains "$b" "deploy-prod-manual [environment production] : deploy"
    for j in "| lint" "| test" "| build" "| release " "| deploy-dev" "| deploy-staging" "| changelog" "| deploy-prod "; do
      excludes "$b" "$j"
    done
    while IFS= read -r b; do
      excludes "$b" "deploy-prod"
      for j in "| build" "| release " "| deploy-dev" "| deploy-staging" "| changelog"; do excludes "$b" "$j"; done
    done < <(grep -F "== dispatch" "$BATS_TEST_TMPDIR/blocks" | grep -vF "== dispatch on main, prod_approval manual |")
  done
}

@test "flows run changelog only after every job that validates the commit" {
  need_render
  # changelog pousse un commit qui ne change que CHANGELOG.md ; sur GitHub il y pose lui-même
  # « domestik / status » = success : il ne doit tourner qu'après test, build (push, scan) et le
  # déploiement du commit parent.
  for f in "$BATS_FILE_TMPDIR"/github-*.txt; do
    grep '^changelog ' "$f" >"$BATS_TEST_TMPDIR/changelog"
    [ -s "$BATS_TEST_TMPDIR/changelog" ]
    while IFS= read -r l; do
      contains "$l" "[needs test,build,deploy-"
    done <"$BATS_TEST_TMPDIR/changelog"
  done
  for f in "$BATS_FILE_TMPDIR"/gitlab-*.txt; do
    grep '^domestik:changelog ' "$f" >"$BATS_TEST_TMPDIR/changelog"
    [ -s "$BATS_TEST_TMPDIR/changelog" ]
    while IFS= read -r l; do contains "$l" "needs [domestik:deploy-"; done <"$BATS_TEST_TMPDIR/changelog"
    # Le déploiement attendu attend lui-même test, scan et push.
    grep -E '^domestik:deploy-(dev|staging) ' "$f" >"$BATS_TEST_TMPDIR/deploys"
    while IFS= read -r l; do
      contains "$l" "domestik:test"; contains "$l" "domestik:scan"; contains "$l" "domestik:push"
    done <"$BATS_TEST_TMPDIR/deploys"
    # Pas de prod sans tag.
    grep '^domestik:deploy-prod ' "$f" >"$BATS_TEST_TMPDIR/prod"
    [ -s "$BATS_TEST_TMPDIR/prod" ]
    while IFS= read -r l; do contains "$l" "domestik:release-tag"; done <"$BATS_TEST_TMPDIR/prod"
  done
}

@test "github flows guard every job downstream of a conditional job with !cancelled() && !failure()" {
  # Le success() implicite d'un job porte sur toute la chaîne des needs : si lint est sauté (hors PR),
  # deploy-dev, deploy-staging et changelog, qui dépendent de build (lui-même derrière lint), sont
  # sautés alors que test et build ont réussi. Tout job dont un ancêtre indirect (hors de ses needs
  # directs) porte un `if` doit donc commencer sa condition par « !cancelled() && !failure() && ».
  for f in gitflow simple; do
    yq -o=json '.' "$ROOT/.github/workflows/$f.yml" >"$BATS_TEST_TMPDIR/$f.json"
    run python3 - "$BATS_TEST_TMPDIR/$f.json" <<'PY'
import json, re, sys
jobs = json.load(open(sys.argv[1]))["jobs"]
def needs(j):
    n = jobs[j].get("needs", [])
    return [n] if isinstance(n, str) else n
def ancestors(j):
    out = set()
    for n in needs(j):
        out |= {n} | ancestors(n)
    return out
bad = []
for j in jobs:
    cond = " ".join(str(jobs[j].get("if", "")).split())
    direct = set(needs(j))
    indirect = ancestors(j) - direct
    if not any("if" in jobs[a] for a in indirect):
        continue
    if re.search(r"\balways\(\)", cond):
        continue
    if not cond.startswith("!cancelled() && !failure() && ("):
        bad.append(j)
print("\n".join(bad))
sys.exit(1 if bad else 0)
PY
    [ "$status" -eq 0 ] || { printf '%s : jobs sans garde !cancelled() && !failure() :\n%s\n' "$f" "$output" >&2; return 1; }
  done
}

# A14 : l'opérateur pose la variable Actions DOMESTIK_CONFIG_USER (nom d'utilisateur du jeton du
# repo de config) ; tout job qui reçoit DOMESTIK_CONFIG_TOKEN doit aussi la recevoir.
@test "github flows pass DOMESTIK_CONFIG_USER to every job that has DOMESTIK_CONFIG_TOKEN" {
  for f in gitflow simple; do
    w="$ROOT/.github/workflows/$f.yml"
    jobs="$(yq '.jobs | to_entries | .[] | select(.value.env.DOMESTIK_CONFIG_TOKEN) | .key' "$w")"
    [ -n "$jobs" ]
    for j in $jobs; do
      [ "$(yq ".jobs[\"$j\"].env.DOMESTIK_CONFIG_USER" "$w")" = '${{ vars.DOMESTIK_CONFIG_USER }}' ] \
        || { echo "$f $j : DOMESTIK_CONFIG_USER absent" >&2; return 1; }
    done
  done
}

# DOM-59 : tout job qui lit le repo de config reçoit le composant du dépôt (variable vide pour un
# projet sans composants).
@test "flows pass DOMESTIK_COMPONENT to every job that reads the config repo" {
  for f in gitflow simple; do
    w="$ROOT/.github/workflows/$f.yml"
    jobs="$(yq '.jobs | to_entries | .[] | select(.value.env.DOMESTIK_CONFIG_REPO) | .key' "$w")"
    [ -n "$jobs" ]
    for j in $jobs; do
      [ "$(yq ".jobs[\"$j\"].env.DOMESTIK_COMPONENT" "$w")" = '${{ vars.DOMESTIK_COMPONENT }}' ] \
        || { echo "$f $j : DOMESTIK_COMPONENT absent" >&2; return 1; }
    done
  done
}

# B02 (décision 5) : sur GitLab, le build buildpacks prend jammy-base, et jammy-full seulement
# pour un projet PHP (composer.json), comme gh-run.sh sur GitHub.
@test "gitlab build jobs pick the Paketo full builder only for a PHP project" {
  base="$(sed -n 's/^DOMESTIK_CNB_IMAGE=//p' "$ROOT/images.env")"
  full="$(sed -n 's/^DOMESTIK_CNB_PHP_IMAGE=//p' "$ROOT/images.env")"
  contains "$base" builder-jammy-base
  contains "$full" builder-jammy-full
  for t in build flow-gitflow flow-simple; do
    f="$ROOT/templates/$t.yml"
    j='select(documentIndex == 1) | .["domestik:build"]'
    [ "$(yq "$j.variables.DOMESTIK_BUILD_IMAGE" "$f")" = "$base" ]
    [ "$(yq "$j.rules[] | select(.exists // [] | contains([\"composer.json\"])) | .variables.DOMESTIK_BUILD_IMAGE" "$f")" = "$full" ]
    # La règle PHP vient après toute règle kaniko (un Dockerfile l'emporte sur composer.json), et
    # when: on_success est la dernière.
    kaniko="$(sed -n 's/^DOMESTIK_KANIKO_IMAGE=//p' "$ROOT/images.env")"
    idx() { yq "$j.rules | to_entries | .[] | select(.value.variables.DOMESTIK_BUILD_IMAGE == \"$1\") | .key" "$f"; }
    php="$(idx "$full")"
    [ -n "$php" ]
    [ -n "$(idx "$kaniko")" ]
    for k in $(idx "$kaniko"); do
      [ "$k" -lt "$php" ] || { echo "$t : règle kaniko $k après la règle PHP $php" >&2; return 1; }
    done
    [ "$(yq "$j.rules | length" "$f")" -eq $((php + 2)) ]
    [ "$(yq "$j.rules[-1].when" "$f")" = on_success ]
  done
}

# GitHub ne donne un secret d'environnement qu'au job qui déclare cet environnement :
# DOMESTIK_CONFIG_TOKEN est posé dans dev, staging et production.
@test "github jobs that read the config token declare an environment" {
  for f in gitflow simple; do
    w="$ROOT/.github/workflows/$f.yml"
    {
      echo "deploy-dev dev"
      echo "deploy-prod production"
      echo "deploy-prod-manual production"
      if [ "$f" = gitflow ]; then echo "deploy-staging staging"; else echo "release dev"; fi
    } | sort >"$BATS_TEST_TMPDIR/expected"
    yq '.jobs | to_entries | .[] | select(.value.environment != null) | .key + " " + .value.environment' "$w" |
      sort >"$BATS_TEST_TMPDIR/actual"
    diff -u "$BATS_TEST_TMPDIR/expected" "$BATS_TEST_TMPDIR/actual"
    # Le jeton lu au niveau du job comme d'une étape.
    yq '.jobs | to_entries | .[] | select([.value | .. | select(tag == "!!str") | select(test("secrets\.DOMESTIK_CONFIG_TOKEN"))] | length > 0) | .key' "$w" |
      sort >"$BATS_TEST_TMPDIR/readers"
    cut -d' ' -f1 "$BATS_TEST_TMPDIR/expected" | diff -u - "$BATS_TEST_TMPDIR/readers"
  done
}

# github_examples : extrait les blocs « ```yaml github » du README et de docs/ dans
# $BATS_TEST_TMPDIR/examples, un fichier par bloc : <page, « / » remplacés par « _ »>.<n>.yml.
github_examples() {
  mkdir -p "$BATS_TEST_TMPDIR/examples"
  local f page
  for f in "$ROOT"/README.md "$ROOT"/docs/*.md "$ROOT"/docs/components/*.md; do
    page="${f#"$ROOT"/}"
    awk -v d="$BATS_TEST_TMPDIR/examples/${page//\//_}" '/^```yaml github$/ { out = d "." ++n ".yml"; next }
      /^```/ { out = "" } out != "" { print > out }' "$f"
  done
}

# « secrets: inherit » donnerait au catalogue tous les secrets du dépôt du client : chaque appel
# d'un workflow réutilisable dans la documentation passe les trois secrets par leur nom.
@test "client examples pass the secrets by name" {
  run grep -rn "secrets: inherit" "$ROOT/README.md" "$ROOT/docs"
  [ "$status" -eq 1 ]
  github_examples
  for n in DOMESTIK_CONFIG_TOKEN DOMESTIK_REGISTRY_PASSWORD DOMESTIK_REGISTRY_USER; do
    printf '%s=${{ secrets.%s }}\n' "$n" "$n"
  done >"$BATS_TEST_TMPDIR/expected"
  calls=0
  for b in "$BATS_TEST_TMPDIR"/examples/*.yml; do
    run yq '.jobs | to_entries | .[] | select(.value.uses // "" | test("^domestik-io/domestik-ci/\.github/workflows/")) | .key' "$b"
    [ "$status" -eq 0 ]
    for j in $output; do
      calls=$((calls + 1))
      [ "$(J="$j" yq '.jobs[strenv(J)].secrets | tag' "$b")" = '!!map' ] || { echo "${b##*/}: $j" >&2; return 1; }
      J="$j" yq '.jobs[strenv(J)].secrets | to_entries | .[] | .key + "=" + .value' "$b" | sort |
        diff -u "$BATS_TEST_TMPDIR/expected" - || { echo "${b##*/}: $j" >&2; return 1; }
    done
  done
  [ "$calls" -gt 0 ]
  # Aucun appel documenté hors d'un bloc « yaml github », que ce test ne lirait pas.
  [ "$(cat "$ROOT"/README.md "$ROOT"/docs/*.md "$ROOT"/docs/components/*.md |
    grep -c '^ *uses: domestik-io/domestik-ci/\.github/workflows/')" = "$calls" ]
}

# Un job documenté qui lit DOMESTIK_CONFIG_TOKEN (secret d'environnement) déclare le sien ; un job
# qui appelle un workflow réutilisable n'en a pas, il ne fait que passer le secret.
@test "documented github jobs that read the config token declare an environment" {
  github_examples
  : >"$BATS_TEST_TMPDIR/readers"
  for b in "$BATS_TEST_TMPDIR"/examples/*.yml; do
    run yq '.jobs | to_entries | .[] | select(.value.uses == null) | select([.value | .. | select(tag == "!!str") | select(test("secrets\.DOMESTIK_CONFIG_TOKEN"))] | length > 0) | .key + " " + (.value.environment // "-")' "$b"
    [ "$status" -eq 0 ]
    [ -z "$output" ] || printf '%s\n' "$output" | sed "s|^|${b##*/} |" >>"$BATS_TEST_TMPDIR/readers"
  done
  [ -s "$BATS_TEST_TMPDIR/readers" ]
  run grep -- ' -$' "$BATS_TEST_TMPDIR/readers"
  echo "$output"
  [ "$status" -eq 1 ]
}

# DOM-113 : entrées path, context, dockerfile et strategy. L'image des jobs est celle que les
# rules: de GitLab choisissent (test/flows/images.sh, gitlab-ci-local).

need_gcl() {
  command -v gitlab-ci-local >/dev/null || command -v npx >/dev/null || [ -n "${GITLAB_CI_LOCAL:-}" ] ||
    skip "gitlab-ci-local (ou npx) absent"
}

# repo DOSSIER NOM... : dépôt d'essai $BATS_TEST_TMPDIR/DOSSIER avec les fichiers NOM.
repo() {
  local d="$BATS_TEST_TMPDIR/$1" f
  shift
  mkdir -p "$d"
  : >"$d/README"
  for f in "$@"; do
    mkdir -p "$d/$(dirname "$f")"
    echo '{}' >"$d/$f"
  done
  printf '%s\n' "$d"
}

# images COMPOSANT DOSSIER [entrée=valeur ...] : sortie de images.sh.
images() {
  bash "$BATS_TEST_DIRNAME/flows/images.sh" "$@"
}

# image_of_job SORTIE JOB : image choisie pour JOB.
image_of_job() {
  printf '%s\n' "$1" | awk -v j="$2" '$1 == j { print $2 }'
}

# expect_images COMPOSANT DOSSIER LINT BUILD [entrée=valeur ...] : images de lint/test et de build
# (« - » : le composant n'a pas ce job).
expect_images() {
  local component="$1" dir="$2" stack="$3" build="$4" out j
  shift 4
  out="$(images "$component" "$dir" "$@")"
  for j in lint test build; do
    case "$component:$j" in
      flow-*:* | "$j:$j") ;;
      *) continue ;;
    esac
    local want="$stack"
    [ "$j" != build ] || want="$build"
    [ "$(image_of_job "$out" "$j")" = "$want" ] || {
      printf '%s %s %s : %s attendu %s, obtenu :\n%s\n' "$component" "${dir##*/}" "$*" "$j" "$want" "$out" >&2
      return 1
    }
  done
}

# Table : fichiers du dépôt | image lint/test | image build.
image_table() {
  cat <<'EOF'
Dockerfile|alpine|kaniko
composer.json|php|cnb-php
composer.json Dockerfile|php|kaniko
package.json|node|cnb
go.mod|go|cnb
requirements.txt|python|cnb
|alpine|cnb
EOF
}

@test "gitlab flows choose the same images as before without the new inputs" {
  need_gcl
  local files stack build n=0 d
  while IFS='|' read -r files stack build; do
    n=$((n + 1))
    d="$(repo "r$n" $files)"
    expect_images flow-gitflow "$d" "$stack" "$build"
    expect_images flow-simple "$d" "$stack" "$build"
  done < <(image_table)
}

@test "gitlab flows choose the images from path when it is given" {
  need_gcl
  local files stack build n=0 d f in_path
  while IFS='|' read -r files stack build; do
    n=$((n + 1))
    in_path=
    for f in $files; do in_path="$in_path apps/web/$f"; done
    # Leurres à la racine : ni go.mod ni Dockerfile n'y décident quand path est donné.
    d="$(repo "r$n" go.mod Dockerfile $in_path)"
    expect_images flow-gitflow "$d" "$stack" "$build" path=apps/web
  done < <(image_table)
  expect_images flow-simple "$(repo s go.mod Dockerfile apps/web/package.json)" node cnb path=apps/web
  # path « . » vaut path vide.
  expect_images flow-gitflow "$(repo dot go.mod Dockerfile)" go kaniko path=.
}

@test "gitlab flows look for the Dockerfile where the script will" {
  need_gcl
  local d
  d="$(repo a Dockerfile apps/web/package.json)"
  # dockerfile donné : lui seul décide.
  expect_images flow-gitflow "$d" node kaniko path=apps/web context=. dockerfile=Dockerfile
  expect_images flow-gitflow "$d" node cnb path=apps/web dockerfile=docker/missing.Dockerfile
  expect_images flow-gitflow "$d" node cnb path=apps/web
  expect_images flow-gitflow "$(repo b apps/web/package.json docker/app.Dockerfile)" node kaniko path=apps/web dockerfile=docker/app.Dockerfile
  # strategy est honorée.
  expect_images flow-gitflow "$d" alpine cnb strategy=buildpack
  expect_images flow-gitflow "$(repo c package.json)" node kaniko strategy=dockerfile
  expect_images flow-simple "$d" alpine cnb strategy=buildpack
  # composer.json du contexte, de path ou de la racine : jammy-full.
  expect_images flow-gitflow "$(repo e app/composer.json)" alpine cnb-php context=app
  expect_images flow-gitflow "$(repo f composer.json apps/web/package.json)" node cnb-php path=apps/web
}

@test "gitlab flows keep kaniko when the client overrides INPUT_DOCKERFILE on domestik:build" {
  need_gcl
  local d
  d="$(repo a Dockerfile docker/app.Dockerfile)"
  BUILD_VARIABLES='INPUT_DOCKERFILE: docker/app.Dockerfile' expect_images flow-gitflow "$d" alpine kaniko
  out="$(BUILD_VARIABLES='INPUT_DOCKERFILE: docker/app.Dockerfile' images flow-gitflow "$d")"
  contains "$out" "DOCKERFILE=docker/app.Dockerfile"
  # Comme en v1.4.0, une variable du client ne change pas l'image des flows.
  BUILD_VARIABLES='INPUT_STRATEGY: buildpack' expect_images flow-simple "$d" alpine kaniko
}

@test "gitlab unit components choose their image from path, and as before without it" {
  need_gcl
  local d
  d="$(repo a go.mod Dockerfile apps/web/package.json)"
  expect_images lint "$d" go -
  expect_images test "$d" go -
  expect_images build "$d" - kaniko
  expect_images lint "$d" node - path=apps/web
  expect_images test "$d" node - path=apps/web
  expect_images build "$d" - cnb path=apps/web
  expect_images build "$d" - kaniko path=apps/web context=. dockerfile=Dockerfile
  expect_images build "$(repo b apps/web/Dockerfile)" - kaniko path=apps/web
  expect_images build "$(repo c app/composer.json)" - cnb-php context=app
  BUILD_VARIABLES='INPUT_DOCKERFILE: other' expect_images build "$d" - kaniko
}

@test "flows render path, context and dockerfile" {
  need_gcl
  local d out f w j
  d="$(repo a Dockerfile apps/web/package.json)"
  for f in gitflow simple; do
    out="$(images "flow-$f" "$d" path=apps/web context=. dockerfile=Dockerfile strategy=auto)"
    contains "$out" "lint node PATH= CONTEXT= DOCKERFILE= STRATEGY= FLOW_PATH=apps/web "
    contains "$out" "test node PATH= CONTEXT= DOCKERFILE= STRATEGY= FLOW_PATH=apps/web "
    contains "$out" "build kaniko PATH= CONTEXT= DOCKERFILE= STRATEGY= FLOW_PATH=apps/web FLOW_CONTEXT=. FLOW_DOCKERFILE=Dockerfile FLOW_STRATEGY=auto"
    w="$ROOT/.github/workflows/$f.yml"
    [ "$(yq '.on.workflow_call.inputs.strategy.type' "$w")" = string ]
    for j in path context dockerfile; do
      [ "$(yq ".on.workflow_call.inputs.$j.type" "$w")" = string ]
      [ "$(yq ".jobs.build.steps[] | select(.uses == \"domestik-io/domestik-ci/actions/build@v1\") | .with.$j" "$w")" = "\${{ inputs.$j }}" ]
    done
    for j in lint test; do
      [ "$(yq ".jobs.$j.steps[] | select(.uses == \"domestik-io/domestik-ci/actions/$j@v1\") | .with.path" "$w")" = '${{ inputs.path }}' ]
    done
  done
}

@test "flows default context and dockerfile to path" {
  need_gcl
  local out f a w i
  out="$(images flow-gitflow "$(repo a apps/web/Dockerfile)" path=apps/web)"
  contains "$out" "build kaniko PATH= CONTEXT= DOCKERFILE= STRATEGY= FLOW_PATH=apps/web FLOW_CONTEXT= FLOW_DOCKERFILE= FLOW_STRATEGY=auto"
  for f in gitflow simple; do
    w="$ROOT/.github/workflows/$f.yml"
    for i in path context dockerfile; do
      [ "$(yq ".on.workflow_call.inputs.$i.default" "$w")" = "" ]
      [ "$(yq ".on.workflow_call.inputs.$i | has(\"default\")" "$w")" = true ]
    done
    [ "$(yq '.on.workflow_call.inputs.strategy.default' "$w")" = auto ]
  done
  for i in path context dockerfile; do
    a="$ROOT/actions/build/action.yml"
    [ "$(yq ".inputs.$i.default" "$a")" = "" ]
    [ "$(yq ".inputs.$i | has(\"default\")" "$a")" = true ]
    [ "$(yq ".runs.steps[0].env.INPUT_$(printf '%s' "$i" | tr a-z A-Z)" "$a")" = "\${{ inputs.$i }}" ]
  done
  for f in lint test; do
    a="$ROOT/actions/$f/action.yml"
    [ "$(yq '.inputs.path.default' "$a")" = . ]
    [ "$(yq '.runs.steps[0].env.INPUT_PATH' "$a")" = '${{ inputs.path }}' ]
  done
}

# R3 : une entrée voyage par une variable d'environnement, jamais dans le texte d'une commande.
@test "flows and actions never put an input inside a run or script command" {
  local f
  for f in "$ROOT"/actions/*/action.yml "$ROOT"/.github/workflows/gitflow.yml "$ROOT"/.github/workflows/simple.yml; do
    run yq '.. | select(tag == "!!map" and has("run")) | .run' "$f"
    [ "$status" -eq 0 ]
    excludes "$output" 'inputs.path'
    excludes "$output" 'inputs.context'
    excludes "$output" 'inputs.dockerfile'
    excludes "$output" 'inputs.strategy'
  done
  for f in "$ROOT"/gitlab/*.yml; do
    run yq 'select(documentIndex == 1) | .[] | select(tag == "!!map" and has("script")) | .script[]' "$f"
    [ "$status" -eq 0 ]
    excludes "$output" 'inputs.'
  done
}

# Un client v1 pose peut-être déjà ces variables : globales, sur le job surchargé ou dans son projet.
@test "gitlab flows leave the build variables a client sets to the script, as in v1.4.0" {
  need_gcl
  local d out f v
  d="$(repo a Dockerfile Dockerfile.prod frontend/package.json)"
  v="$(printf 'INPUT_DOCKERFILE: Dockerfile.prod\nINPUT_CONTEXT: frontend\nINPUT_STRATEGY: buildpack')"
  for f in gitflow simple; do
    out="$(GLOBAL_VARIABLES="$v" images "flow-$f" "$d")"
    contains "$out" "build kaniko PATH= CONTEXT=frontend DOCKERFILE=Dockerfile.prod STRATEGY=buildpack "
  done
  out="$(PROJECT_VARIABLES='INPUT_DOCKERFILE=Dockerfile.prod' images flow-gitflow "$d")"
  contains "$out" "build kaniko PATH= CONTEXT= DOCKERFILE=Dockerfile.prod STRATEGY= "
  # Entrée du flow et variable du client : le script reçoit les deux, celle du client l'emporte.
  out="$(GLOBAL_VARIABLES='INPUT_CONTEXT: frontend' images flow-gitflow "$d" context=.)"
  contains "$out" "CONTEXT=frontend "
  contains "$out" "FLOW_CONTEXT=. "
}

# INPUT_PATH est un nom nouveau : un client peut s'en servir pour autre chose.
@test "gitlab flows and unit components ignore a client INPUT_PATH" {
  need_gcl
  local d out f c
  d="$(repo a go.mod Dockerfile other/package.json)"
  for f in gitflow simple; do
    out="$(GLOBAL_VARIABLES='INPUT_PATH: other' images "flow-$f" "$d")"
    contains "$out" "lint go PATH=other "
    contains "$out" "test go PATH=other "
    contains "$out" "build kaniko PATH=other "
    contains "$out" "FLOW_PATH= "
  done
  PROJECT_VARIABLES='INPUT_PATH=other' expect_images flow-gitflow "$d" go kaniko
  for c in lint test build; do
    out="$(GLOBAL_VARIABLES='INPUT_PATH: other' images "$c" "$d")"
    case "$c" in
      build) contains "$out" "build kaniko PATH=other " ;;
      *) contains "$out" "$c go PATH=other " ;;
    esac
    out="$(PROJECT_VARIABLES='INPUT_PATH=other' images "$c" "$d")"
    case "$c" in
      build) contains "$out" "build kaniko " ;;
      *) contains "$out" "$c go " ;;
    esac
  done
  # Le script ne lit que DOMESTIK_INPUT_PATH, que chaque job GitLab définit, même vide.
  for c in lint test build flow-gitflow flow-simple; do
    for f in lint test build; do
      case "$c:$f" in
        flow-*:* | "$f:$f") ;;
        *) continue ;;
      esac
      [ "$(yq "select(documentIndex == 1) | .\"domestik:$f\".variables | has(\"DOMESTIK_INPUT_PATH\")" "$ROOT/templates/$c.yml")" = true ]
      [ "$(yq "select(documentIndex == 1) | .\"domestik:$f\".variables | has(\"INPUT_PATH\")" "$ROOT/templates/$c.yml")" = false ]
    done
  done
}

# GitHub : sans path, le script ne distingue pas l'entrée du flow de celle de l'action publiée ; le
# workflow passe donc la stratégie dockerfile quand un dockerfile est nommé.
@test "github flows turn a named dockerfile into the dockerfile strategy" {
  local f expr
  for f in gitflow simple; do
    expr="$(yq '.jobs.build.steps[] | select(.uses == "domestik-io/domestik-ci/actions/build@v1") | .with.strategy' "$ROOT/.github/workflows/$f.yml")"
    run python3 - "$BATS_TEST_DIRNAME/flows" "$expr" <<'PY'
import sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
from gh_jobs import Parser
for dockerfile, strategy, want in [
    ("", "auto", "auto"),
    ("", "dockerfile", "dockerfile"),
    ("", "buildpack", "buildpack"),
    ("docker/app", "auto", "dockerfile"),
    ("docker/app", "dockerfile", "dockerfile"),
    ("docker/app", "buildpack", "buildpack"),
]:
    got = Parser(sys.argv[2], {"inputs": {"dockerfile": dockerfile, "strategy": strategy}}, True).parse()
    if got != want:
        sys.exit(f"dockerfile={dockerfile!r} strategy={strategy!r}: {got!r}, expected {want!r}")
PY
    [ "$status" -eq 0 ] || { echo "$f: $output" >&2; return 1; }
  done
}
