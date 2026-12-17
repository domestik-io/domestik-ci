#!/usr/bin/env bash
# Rendu des pipelines des flows, par événement : la sortie est comparée aux golden de test/flows/
# par test/flows.bats (UPDATE_GOLDEN=1 les réécrit).
#
#   render.sh gitlab gitflow|simple   jobs actifs de templates/flow-<flow>.yml (gitlab-ci-local
#                                     --list-csv, dans un dépôt git jetable par événement), et
#                                     contrôle du graphe des needs (--validate-dependency-chain)
#   render.sh github gitflow|simple   jobs et étapes actifs de .github/workflows/<flow>.yml
#                                     (conditions if: évaluées par gh_jobs.py)
#
# gitlab-ci-local : $GITLAB_CI_LOCAL, sinon gitlab-ci-local du PATH, sinon npx (version épinglée).
# Les règles workflow: ne sont pas évaluées par gitlab-ci-local --list : flows.bats les vérifie à part.
set -euo pipefail

GITLAB_CI_LOCAL_VERSION=4.77.1
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
platform="$1"
flow="$2"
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

# Événements : nom ; branche du push (vide pour une MR) ; message du commit ; source ; cible ;
# prod_approval ; release (sortie de release-version que les scripts calculeraient : true, false,
# ou vide hors main ; GitHub seulement, GitLab la lit dans le dotenv au moment du job) ; événement
# (vide : push ou MR selon la branche ; dispatch : workflow_dispatch, GitHub seulement, repli de
# prod_approval manual).
events() {
  if [ "$flow" = gitflow ]; then
    cat <<'EOF'
push feature/x|feature/x|feat: x|||auto|
merge request feature/x -> develop||feat: x|feature/x|develop|auto|
merge request feature/x -> release/1.0.0||fix: x|feature/x|release/1.0.0|auto|
push develop|develop|Merge branch 'feature/x' into 'develop'|||auto|
push release/1.0.0|release/1.0.0|chore: start 1.0.0|||auto|
push hotfix/1.0.1|hotfix/1.0.1|fix: urgent|||auto|
merge request release/1.0.0 -> main||chore: start 1.0.0|release/1.0.0|main|auto|
merge release/1.0.0 on main|main|Merge branch 'release/1.0.0' into 'main'|||auto|true
merge release/1.0.0 on main, prod_approval manual|main|Merge branch 'release/1.0.0' into 'main'|||manual|true
merge request main -> develop||Merge branch 'release/1.0.0' into 'main'|main|develop|auto|
merge domestik/ci-setup on main (not a release)|main|Merge branch 'domestik/ci-setup' into 'main'|||auto|false
dispatch on main, prod_approval manual|main||||manual||dispatch
dispatch on main, prod_approval auto|main||||auto||dispatch
dispatch on develop, prod_approval manual|develop||||manual||dispatch
dispatch on release/1.0.0, prod_approval manual|release/1.0.0||||manual||dispatch
EOF
  else
    cat <<'EOF'
push fix/x|fix/x|fix: x|||auto|
merge request fix/x -> main||fix: x|fix/x|main|auto|
merge fix/x on main|main|Merge branch 'fix/x' into 'main'|||auto|
merge fix/x mentioning domestik/release on main|main|Merge branch 'fix/x' into 'main' (follows domestik/release)|||auto|
squash with chore(release): inside the title on main|main|fix: chore(release): wording|||auto|
merge request domestik/release -> main||chore(release): 1.1.0|domestik/release|main|auto|
merge domestik/release on main|main|Merge branch 'domestik/release' into 'main'|||auto|true
squash domestik/release on main|main|chore(release): 1.1.0|||auto|true
merge domestik/release on main, prod_approval manual|main|Merge branch 'domestik/release' into 'main'|||manual|true
dispatch on main, prod_approval manual|main||||manual||dispatch
dispatch on main, prod_approval auto|main||||auto||dispatch
dispatch on fix/x, prod_approval manual|fix/x||||manual||dispatch
EOF
  fi
}

render_gitlab() {
  local name="$1" branch="$2" msg="$3" src="$4" dst="$5" approval="$6" dir
  dir="$tmp/repo-$RANDOM"
  mkdir -p "$dir"
  cp "$root/templates/flow-$flow.yml" "$dir/flow.yml"
  printf 'include:\n  - local: flow.yml\n    inputs:\n      stack: node\n      prod_approval: %s\n' "$approval" >"$dir/.gitlab-ci.yml"
  echo '{}' >"$dir/package.json"
  (
    cd "$dir"
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    git init -q -b main .
    git -c user.name=t -c user.email=t@example.com add -A
    git -c user.name=t -c user.email=t@example.com commit -qm "$msg"
    if [ -n "$branch" ] && [ "$branch" != main ]; then git checkout -q -b "$branch"; fi
    if [ -z "$branch" ]; then git checkout -q -B "$src"; fi
  )
  # gitlab-ci-local ne lit pas CI_COMMIT_MESSAGE dans git : il est passé explicitement.
  local -a args=(--variable "CI_COMMIT_MESSAGE=$msg" --ignore-predefined-vars CI_COMMIT_MESSAGE,CI_COMMIT_BRANCH,CI_PIPELINE_SOURCE)
  if [ -z "$branch" ]; then
    args+=(--unset-variable CI_COMMIT_BRANCH --variable CI_PIPELINE_SOURCE=merge_request_event
      --variable "CI_MERGE_REQUEST_SOURCE_BRANCH_NAME=$src" --variable "CI_MERGE_REQUEST_TARGET_BRANCH_NAME=$dst")
  fi
  echo "== $name"
  (cd "$dir" && gcl "${args[@]}" --list-csv) 2>"$tmp/err" | tail -n +2 \
    | awk -F';' '{ print $1 " (" $2 ", " $3 ")" ($6 != "" ? " needs " $6 : "") }' \
    || { cat "$tmp/err" >&2; exit 1; }
  if ! (cd "$dir" && gcl "${args[@]}" --validate-dependency-chain) >"$tmp/chain" 2>&1; then
    echo "invalid needs for $name:" >&2
    cat "$tmp/chain" >&2
    exit 1
  fi
}

render_github() {
  local name="$1" branch="$2" msg="$3" src="$4" dst="$5" approval="$6" release="$7" event="$8"
  yq -o=json "$root/.github/workflows/$flow.yml" >"$tmp/wf.json"
  if [ "$event" = dispatch ]; then
    jq -n --arg b "$branch" --arg a "$approval" \
      '{github: {event_name: "workflow_dispatch", ref_name: $b, ref: ("refs/heads/" + $b), repository_owner: "acme"},
        inputs: {stack: "node", prod_approval: $a}}'
  elif [ -n "$branch" ]; then
    jq -n --arg b "$branch" --arg m "$msg" --arg a "$approval" --arg r "$release" \
      '{github: {event_name: "push", ref_name: $b, ref: ("refs/heads/" + $b), repository_owner: "acme", event: {head_commit: {message: $m}}},
        inputs: {stack: "node", prod_approval: $a},
        steps: {"release-version": {outputs: {release: $r}}}, job_outputs: {release: {release: $r}}}'
  else
    jq -n --arg s "$src" --arg d "$dst" --arg a "$approval" \
      '{github: {event_name: "pull_request", ref_name: "7/merge", repository_owner: "acme", head_ref: $s, base_ref: $d}, inputs: {stack: "node", prod_approval: $a}}'
  fi >"$tmp/ctx.json"
  echo "== $name"
  python3 "$here/gh_jobs.py" "$tmp/wf.json" "$tmp/ctx.json"
}

# GitHub : les messages de merge sont ceux de GitHub.
events | while IFS='|' read -r name branch msg src dst approval release event; do
  if [ "$platform" = github ]; then
    msg="$(printf '%s' "$msg" | sed "s#^Merge branch '\\([^']*\\)' into '[^']*'#Merge pull request \\#7 from acme/\\1#")"
    name="$(printf '%s' "$name" | sed 's/merge request/pull request/')"
    render_github "$name" "$branch" "$msg" "$src" "$dst" "$approval" "$release" "$event"
  elif [ "$event" != dispatch ]; then
    render_gitlab "$name" "$branch" "$msg" "$src" "$dst" "$approval"
  fi
done
