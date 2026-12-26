#!/bin/sh
# shellcheck shell=sh
# Composant changelog : tient CHANGELOG.md à jour à partir des Conventional Commits (git-cliff).
#
# Entrées :
#   mode     gitflow|simple|check, obligatoire
#     gitflow  sur release/x.y.z ou hotfix/x.y.z : version = nom de la branche ; la section x.y.z de
#              CHANGELOG.md est (ré)écrite à partir des commits depuis le dernier tag v*, commitée
#              et poussée sur cette branche. Aucun appel d'API.
#     simple   sur main : version suivante calculée par git-cliff depuis le dernier tag v* (feat ->
#              mineure, fix -> patch, ! ou BREAKING CHANGE -> majeure, hors convention -> patch,
#              « Others ») ; 0.1.0 sans tag. La branche domestik/release est recréée depuis HEAD
#              avec ce seul changement de CHANGELOG.md, puis la MR/PR domestik/release -> main est
#              ouverte, ou mise à jour si elle existe. Garde-fou : si HEAD ne change que
#              CHANGELOG.md par rapport à HEAD^1 et que la première version du CHANGELOG n'est pas
#              taguée, c'est un merge de la MR de release que le flow n'a pas reconnu (message de
#              commit modifié) : échec explicite, au lieu de rouvrir la même MR en boucle.
#     check    contrôle de la MR/PR de release (job domestik:release-check des flows) : échoue si
#              HEAD change autre chose que CHANGELOG.md par rapport à base. Ni jeton, ni API.
#   Sur GitHub (gitflow et simple), les pushs faits avec github.token ne déclenchent aucun
#   workflow : après avoir vérifié que le commit poussé ne change que CHANGELOG.md par rapport à
#   son parent, le composant pose lui-même le statut de commit « domestik / status » = success
#   sur ce commit (API statuses, permission statuses: write), pour que la PR ait son check requis.
#   branch   branche du pipeline (GitLab $CI_COMMIT_BRANCH, GitHub github.ref_name), obligatoire
#   target   branche cible de la MR de release (simple ; défaut main)
#   config   configuration git-cliff du dépôt (défaut cliff.toml s'il existe ; sinon celle du
#            composant, ci-dessous)
#   base     check : commit de base de la MR (GitLab $CI_MERGE_REQUEST_DIFF_BASE_SHA ; défaut
#            HEAD^1, le premier parent du commit de merge que GitHub teste pour une PR)
#   repository  GitHub seulement : owner/repo (github.repository)
# Rien depuis le dernier tag : aucun commit, aucun appel d'API, code 0.
# Sortie : version (x.y.z) sur stdout et dans $DOMESTIK_OUTPUT (GitLab : DOMESTIK_VERSION).
# Variables : DOMESTIK_RELEASE_TOKEN (gitflow, simple : jeton qui pousse la branche et ouvre la
# MR ; GitLab : secret du projet, ses pushs déclenchent un pipeline ; GitHub : github.token),
# DOMESTIK_RELEASE_USER (défaut x-access-token). GitLab : CI_API_V4_URL, CI_PROJECT_ID.
# Outils : git, git-cliff ; curl et jq (simple, GitLab), gh (GitHub). Installés avec apk s'ils
# manquent, dans l'image alpine du job.
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

mode="$(input mode)"
release_branch=domestik/release
case "$mode" in
  gitflow | simple | check) ;;
  *) die "unknown mode: $mode (gitflow, simple or check)" ;;
esac

# Contrôle de la MR/PR de release : rien d'autre que CHANGELOG.md.
if [ "$mode" = check ]; then
  ensure_pkgs git
  trust_cwd
  base="$(input base 'HEAD^1')"
  git rev-parse -q --verify "$base^{commit}" >/dev/null \
    || die "base commit $base not found in the clone (full history needed)"
  files="$(git diff --no-renames --name-only "$base" HEAD)" || die "git diff $base HEAD failed"
  others="$(printf '%s\n' "$files" | grep -Fvx -e 'CHANGELOG.md' -e '' || true)"
  if [ -n "$others" ]; then
    log "files changed by the release branch, apart from CHANGELOG.md:"
    printf '%s\n' "$others" | head -n 50 | sed 's/^/  /' >&2
    die "the release merge request may only change CHANGELOG.md (written by the changelog job): merging it would release code that was never deployed to dev"
  fi
  log "the release merge request only changes CHANGELOG.md"
  exit 0
fi

# branch : pas en mode check (pipeline de MR GitLab : CI_COMMIT_BRANCH y est vide).
branch="$(input branch)"
target="$(input target main)"
need_env DOMESTIK_RELEASE_TOKEN
# gitflow n'appelle aucune API hors GitHub (statut de commit) : plateforme indéterminée acceptée.
if [ "$mode" = simple ]; then platform="$(ci_platform)"; else platform="$( (ci_platform) 2>/dev/null || echo other)"; fi
if [ "$platform" = github ]; then
  ensure_pkgs git git-cliff gh:github-cli
elif [ "$mode" = simple ]; then
  ensure_pkgs git git-cliff curl jq
else
  ensure_pkgs git git-cliff
fi
repository=
if [ "$platform" = github ]; then repository="$(input repository)"; fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
trust_cwd

# Garde-fou (simple) : un merge de la MR de release non reconnu par le flow arrive ici comme un
# merge de travail. Il ne change que CHANGELOG.md et sa version n'est pas taguée : on s'arrête.
if [ "$mode" = simple ] && parent="$(git rev-parse -q --verify 'HEAD^1')" && [ -f CHANGELOG.md ]; then
  if [ "$(git diff --no-renames --name-only "$parent" HEAD)" = CHANGELOG.md ]; then
    first="$(sed -n 's/^## \[\([^]]*\)\].*/\1/p' CHANGELOG.md | head -n 1)"
    if [ -n "$first" ] && (valid_version "$first") 2>/dev/null \
      && ! git rev-parse -q --verify "refs/tags/v$first" >/dev/null; then
      die "HEAD only changes CHANGELOG.md (release $first) but tag v$first does not exist: this is a merge of the release merge request that the flow did not recognize (its commit message must start with \"Merge branch 'domestik/release'\" or \"chore(release): \"). Nothing was released: release $first by hand (release-tag, promote, deploy) or revert this merge"
    fi
  fi
fi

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
# ... remplacés par l'utilisateur de release (sans mot de passe : il vient du helper). Le runner
# GitLab 19 pose url.<URL du jeton du job>.insteadOf = <URL de l'instance> : insteadOf est une
# correspondance de préfixe, et l'URL sans utilisateur serait réécrite vers le jeton du job (push
# refusé, 403). Avec « https://<utilisateur>@hôte/… », le préfixe ne correspond plus.
case "$remote" in
  *://*) remote="${remote%%://*}://$DOMESTIK_RELEASE_USER@${remote#*://}" ;;
esac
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

# commit_status SHA : sur GitHub, statut « domestik / status » = success sur SHA, s'il ne change
# que CHANGELOG.md par rapport à son parent (ou rien). Ailleurs, rien.
commit_status() {
  [ "$platform" = github ] || return 0
  _changed="$(git diff --no-renames --name-only "$1^1" "$1")" || die "git diff $1^1 $1 failed"
  case "$_changed" in
    '' | CHANGELOG.md) ;;
    *) die "commit $1 changes more than CHANGELOG.md: no domestik / status posted" ;;
  esac
  gh api -X POST "repos/$repository/statuses/$1" -f state=success -f "context=domestik / status" \
    -f "description=CHANGELOG.md only, checked by the domestik changelog job" >/dev/null 2>"$work/err" \
    || die "cannot set the domestik / status commit status on $1: $(head -c 300 "$work/err")"
  log "domestik / status set to success on $1 (CHANGELOG.md only: pushes with github.token start no workflow)"
}

title="chore(release): $version"
if [ "$platform" = github ]; then release_auth "$work"; fi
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
      commit_status "$(git rev-parse HEAD)"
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
commit_status "$(git rev-parse HEAD)"

body="Release $version, prepared by Domestik from the commits since ${last:-the first commit}. Merging it tags v$version and deploys to production.

$(cat "$work/section")"
if [ "$platform" = gitlab ]; then
  release_auth "$work"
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
  number="$(gh pr list --repo "$repository" --head "$release_branch" --base "$target" --state open \
    --json number --jq '.[0].number // empty' 2>"$work/err")" || die "gh pr list failed: $(head -c 300 "$work/err")"
  printf '%s' "$body" >"$work/body.md"
  if [ -n "$number" ]; then
    # Not `gh pr edit`: the gh of the job image reads projectCards, a GraphQL field GitHub removed.
    gh api -X PATCH "repos/$repository/pulls/$number" -f "title=$title" -F "body=@$work/body.md" \
      >/dev/null 2>"$work/err" \
      || die "cannot update pull request #$number: $(head -c 300 "$work/err")"
    log "updated pull request #$number $release_branch -> $target"
  else
    gh pr create --repo "$repository" --head "$release_branch" --base "$target" --title "$title" \
      --body-file "$work/body.md" >&2 || die "gh pr create failed"
    log "opened pull request $release_branch -> $target"
  fi
fi
output version "$version"
printf '%s\n' "$version"
