#!/bin/sh
# shellcheck shell=sh
# Composant changelog : tient CHANGELOG.md à jour à partir des Conventional Commits (git-cliff).
#
# Entrées :
#   mode     gitflow|simple, obligatoire
#     gitflow  sur release/x.y.z ou hotfix/x.y.z : version = nom de la branche ; la section x.y.z de
#              CHANGELOG.md est (ré)écrite à partir des commits depuis le dernier tag v*, commitée
#              et poussée sur cette branche. Aucun appel d'API.
#     simple   sur main : version suivante calculée par git-cliff depuis le dernier tag v* (feat ->
#              mineure, fix -> patch, ! ou BREAKING CHANGE -> majeure, hors convention -> patch,
#              « Others ») ; 0.1.0 sans tag. La branche domestik/release est recréée depuis HEAD
#              avec ce seul changement de CHANGELOG.md, puis la MR/PR domestik/release -> main est
#              ouverte, ou mise à jour si elle existe.
#   branch   branche du pipeline (GitLab $CI_COMMIT_BRANCH, GitHub github.ref_name), obligatoire
#   target   branche cible de la MR de release (simple ; défaut main)
#   config   configuration git-cliff du dépôt (défaut cliff.toml s'il existe ; sinon celle du
#            composant, ci-dessous)
#   repository  GitHub seulement : owner/repo (github.repository)
# Rien depuis le dernier tag : aucun commit, aucun appel d'API, code 0.
# Sortie : version (x.y.z) sur stdout et dans $DOMESTIK_OUTPUT (GitLab : DOMESTIK_VERSION).
# Variables : DOMESTIK_RELEASE_TOKEN (secret : jeton qui pousse la branche et ouvre la MR ; ses
# pushs déclenchent un pipeline, au contraire de GITHUB_TOKEN), DOMESTIK_RELEASE_USER (défaut
# x-access-token). GitLab : CI_API_V4_URL, CI_PROJECT_ID.
# Outils : git, git-cliff ; simple : curl et jq (GitLab), gh (GitHub). Installés avec apk s'ils
# manquent, dans l'image alpine du job.
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

mode="$(input mode)"
branch="$(input branch)"
target="$(input target main)"
release_branch=domestik/release
case "$mode" in
  gitflow | simple) ;;
  *) die "unknown mode: $mode (gitflow or simple)" ;;
esac
need_env DOMESTIK_RELEASE_TOKEN
platform=
if [ "$mode" = simple ]; then
  platform="$(ci_platform)"
  if [ "$platform" = gitlab ]; then ensure_pkgs git git-cliff curl jq; else ensure_pkgs git git-cliff gh:github-cli; fi
else
  ensure_pkgs git git-cliff
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
trust_cwd

config="$(input config "")"
if [ -z "$config" ] && [ -f cliff.toml ]; then config=cliff.toml; fi
if [ -n "$config" ]; then
  [ -f "$config" ] || die "git-cliff configuration not found: $config"
  log "git-cliff configuration: $config"
else
  config="$work/cliff.toml"
  # Configuration par défaut : sections Features, Bug Fixes… et Others (hors convention).
  cat >"$config" <<'EOF'
[changelog]
header = ""
body = """
{% if version %}\
## [{{ version | trim_start_matches(pat="v") }}] - {{ timestamp | date(format="%Y-%m-%d") }}
{% else %}\
## [unreleased]
{% endif %}\
{% for group, commits in commits | group_by(attribute="group") %}
### {{ group | striptags | trim }}
{% for commit in commits %}
- {% if commit.scope %}**{{ commit.scope }}:** {% endif %}\
{% if commit.breaking %}**BREAKING** {% endif %}\
{{ commit.message | split(pat="\n") | first | trim }} ({{ commit.id | truncate(length=8, end="") }})\
{% endfor %}
{% endfor %}
"""
footer = ""
trim = true

[git]
conventional_commits = true
filter_unconventional = false
split_commits = false
protect_breaking_commits = true
commit_parsers = [
  { message = "^chore\\(release\\)", skip = true },
  { message = "^Merge (branch|pull request|remote-tracking branch) ", skip = true },
  { message = "^feat", group = "<!-- 0 -->Features" },
  { message = "^fix", group = "<!-- 1 -->Bug Fixes" },
  { message = "^perf", group = "<!-- 2 -->Performance" },
  { message = "^refactor", group = "<!-- 3 -->Refactoring" },
  { message = "^docs?", group = "<!-- 4 -->Documentation" },
  { message = "^test", group = "<!-- 5 -->Tests" },
  { message = "^(build|ci)", group = "<!-- 6 -->Build and CI" },
  { message = "^(chore|style|revert)", group = "<!-- 7 -->Miscellaneous" },
  { message = ".*", group = "<!-- 8 -->Others" },
]
filter_commits = false
tag_pattern = "^v[0-9]+\\.[0-9]+\\.[0-9]+$"
topo_order = false
sort_commits = "oldest"

[bump]
features_always_bump_minor = true
breaking_always_bump_major = true
initial_tag = "v0.1.0"
EOF
fi

# Dernier tag de version atteignable depuis HEAD, et commits (hors merges) depuis.
last="$(git describe --tags --abbrev=0 --match 'v[0-9]*.[0-9]*.[0-9]*' HEAD 2>/dev/null || true)"
if [ -n "$last" ]; then
  count="$(git rev-list --count --no-merges "$last..HEAD")"
else
  count="$(git rev-list --count --no-merges HEAD)"
fi
if [ "$count" -eq 0 ]; then
  log "nothing to release since ${last:-the first commit}: CHANGELOG.md unchanged"
  exit 0
fi

if [ "$mode" = gitflow ]; then
  case "$branch" in
    release/* | hotfix/*) version="${branch#*/}" ;;
    *) die "gitflow changelog runs on release/x.y.z or hotfix/x.y.z, not on $branch" ;;
  esac
  (valid_version "$version") || die "gitflow changelog runs on release/x.y.z or hotfix/x.y.z, not on $branch"
elif [ -z "$last" ]; then
  version=0.1.0
else
  version="$(git-cliff --config "$config" --bumped-version 2>"$work/err")" \
    || die "git-cliff cannot compute the next version: $(head -c 500 "$work/err")"
  version="${version#v}"
fi
valid_version "$version"
log "${last:-no previous tag}, $count commit(s) since: version $version"

# Section de la version, puis CHANGELOG.md : en-tête (tout ce qui précède la première entrée
# « ## [ »), nouvelle section, entrées précédentes sans l'ancienne section de cette version.
git-cliff --config "$config" --unreleased --tag "v$version" --strip all >"$work/section" 2>"$work/err" \
  || die "git-cliff failed: $(head -c 500 "$work/err")"
[ -f CHANGELOG.md ] || printf '# Changelog\n' >CHANGELOG.md

# trim FICHIER : FICHIER sans ses lignes vides de tête et de fin.
trim() {
  awk '{ l[++n] = $0 } END { f = 1; while (f <= n && l[f] ~ /^[ \t]*$/) f++; while (n >= f && l[n] ~ /^[ \t]*$/) n--; for (i = f; i <= n; i++) print l[i] }' "$1"
}
sed -n '/^## \[/q;p' CHANGELOG.md >"$work/header"
awk -v entry="## [$version]" '/^## \[/ { started = 1; skip = (index($0, entry) == 1) } started && !skip' CHANGELOG.md >"$work/entries"
{
  trim "$work/header"
  echo
  trim "$work/section"
  if [ -n "$(trim "$work/entries")" ]; then
    echo
    trim "$work/entries"
  fi
} >"$work/changelog"
cp "$work/changelog" CHANGELOG.md

# Identifiants du push : credential helper qui lit les variables au moment de l'appel (le jeton
# n'apparaît ni dans l'URL, ni sur une ligne de commande, ni dans .git/config) ; l'en-tête
# d'autorisation persisté par actions/checkout est neutralisé pour que ce jeton serve.
export DOMESTIK_RELEASE_USER="${DOMESTIK_RELEASE_USER:-x-access-token}" GIT_TERMINAL_PROMPT=0
# shellcheck disable=SC2016 # développé par le shell du helper, pas ici
helper='!f() { test "$1" = get || exit 0; printf "username=%s\npassword=%s\n" "$DOMESTIK_RELEASE_USER" "$DOMESTIK_RELEASE_TOKEN"; }; f'
remote="$(git remote get-url origin)" || die "no origin remote in the repository"
# Identifiants éventuels de l'URL du clone (GitLab : gitlab-ci-token:<jeton du job>@) retirés.
remote="$(printf '%s' "$remote" | sed 's|^\([a-z+]*://\)[^@/]*@|\1|')"
set -- -c credential.helper= -c "credential.helper=$helper" -c user.name="Domestik CI" -c user.email=ci@domestik.fr
for key in $(git config --name-only --get-regexp '^http\..*extraheader$' 2>/dev/null || true); do
  set -- "$@" -c "$key="
done

# push_to BRANCHE [--force] : pousse HEAD sur BRANCHE de origin. Code 2 si refusé parce que la
# branche a avancé (un pipeline plus récent s'en charge).
push_to() {
  _ref="HEAD:refs/heads/$1"
  shift
  if git "$@" push --quiet "$remote" "$_ref" 2>"$work/err"; then return 0; fi
  case "$(cat "$work/err")" in
    *"[remote rejected]"*) die "push to $_ref rejected by the server: $(head -c 500 "$work/err")" ;;
    *non-fast-forward* | *"fetch first"* | *"[rejected]"*) return 2 ;;
  esac
  die "push to $_ref refused: $(head -c 500 "$work/err")"
}

title="chore(release): $version"
if [ "$mode" = gitflow ]; then
  git add CHANGELOG.md
  if git diff --cached --quiet; then
    log "CHANGELOG.md already up to date for $version"
  else
    git "$@" commit --quiet -m "$title" -- CHANGELOG.md
    rc=0
    push_to "$branch" "$@" || rc=$?
    if [ "$rc" -eq 2 ]; then
      log "warning: $branch moved on since this pipeline started: CHANGELOG.md is left to the newer pipeline"
    else
      log "CHANGELOG.md updated on $branch ($version)"
    fi
  fi
  output version "$version"
  printf '%s\n' "$version"
  exit 0
fi

# Simple : domestik/release = HEAD + CHANGELOG.md, recréée à chaque fois (poussée en force).
git checkout --quiet -B "$release_branch"
git add CHANGELOG.md
git "$@" commit --quiet --allow-empty -m "$title" -- CHANGELOG.md
git "$@" push --quiet --force "$remote" "HEAD:refs/heads/$release_branch" 2>"$work/err" \
  || die "push of $release_branch refused: $(head -c 500 "$work/err")"
log "$release_branch pushed ($version)"

body="Release $version, prepared by Domestik from the commits since ${last:-the first commit}. Merging it tags v$version and deploys to production.

$(cat "$work/section")"
release_auth "$work"
if [ "$platform" = gitlab ]; then
  q="state=opened&source_branch=$(printf '%s' "$release_branch" | sed 's|/|%2F|g')&target_branch=$target"
  code="$(gitlab_api "$work" GET "merge_requests?$q")"
  case "$code" in
    2??) ;;
    *) die "cannot list merge requests (HTTP $code): $(head -c 300 "$work/body")" ;;
  esac
  iid="$(jq -r '.[0].iid // empty' "$work/body")"
  jq -nc --arg t "$title" --arg d "$body" --arg s "$release_branch" --arg b "$target" \
    '{source_branch: $s, target_branch: $b, title: $t, description: $d, remove_source_branch: true}' >"$work/mr.json"
  if [ -n "$iid" ]; then
    case "$iid" in *[!0-9]*) die "unexpected merge request iid: $iid" ;; esac
    code="$(gitlab_api "$work" PUT "merge_requests/$iid" "$work/mr.json")"
    what="updated merge request !$iid"
  else
    code="$(gitlab_api "$work" POST merge_requests "$work/mr.json")"
    what="opened merge request"
  fi
  case "$code" in
    2??) ;;
    *) die "cannot open or update the release merge request (HTTP $code): $(head -c 300 "$work/body")" ;;
  esac
  log "$what $release_branch -> $target: $(jq -r '.web_url // empty' "$work/body")"
else
  repository="$(input repository)"
  number="$(gh pr list --repo "$repository" --head "$release_branch" --base "$target" --state open \
    --json number --jq '.[0].number // empty' 2>"$work/err")" || die "gh pr list failed: $(head -c 300 "$work/err")"
  printf '%s' "$body" >"$work/body.md"
  if [ -n "$number" ]; then
    gh pr edit "$number" --repo "$repository" --title "$title" --body-file "$work/body.md" >&2 \
      || die "gh pr edit $number failed"
    log "updated pull request #$number $release_branch -> $target"
  else
    gh pr create --repo "$repository" --head "$release_branch" --base "$target" --title "$title" \
      --body-file "$work/body.md" >&2 || die "gh pr create failed"
    log "opened pull request $release_branch -> $target"
  fi
fi
output version "$version"
printf '%s\n' "$version"
