#!/usr/bin/env bats
# Tests de scripts/changelog.sh : vrai git, vrai git-cliff, faux curl (API GitLab) et faux gh.
# Focus de revue : rien à publier -> aucun appel d'API ; premier release d'un dépôt sans tag -> 0.1.0.

load helpers/common

MR_LIST=/api/v4/projects/42/merge_requests

setup() {
  common_setup
  command -v git-cliff >/dev/null || skip "git-cliff absent"
  client_repo
  fake_api
  export GITLAB_CI=true CI_API_V4_URL=https://gitlab.example.com/api/v4 CI_PROJECT_ID=42
  export DOMESTIK_RELEASE_TOKEN=s3cr3t INPUT_MODE=simple INPUT_BRANCH=main
  api_response GET "$MR_LIST" 200 '[]'
  api_response POST "$MR_LIST" 201 '{"iid":7,"web_url":"https://gitlab.example.com/acme/shop/-/merge_requests/7"}'
}

# released FICHIER : contenu de FICHIER sur la branche domestik/release poussée dans origin.
released() {
  git --git-dir="$ORIGIN" show "domestik/release:$1"
}

@test "changelog first release is 0.1.0" {
  commit 'feat: first feature'
  run_script changelog
  [ "$status" -eq 0 ]
  [ "$output" = 0.1.0 ]
  changelog="$(released CHANGELOG.md)"
  contains "$changelog" "## [0.1.0]"
  contains "$changelog" "first feature"
  [ "$(git --git-dir="$ORIGIN" log -1 --format=%s domestik/release)" = "chore(release): 0.1.0" ]
  called "^curl GET https://gitlab.example.com/api/v4/projects/42/merge_requests\?state=opened&source_branch=domestik%2Frelease&target_branch=main$"
  called '^curl POST https://gitlab.example.com/api/v4/projects/42/merge_requests$'
  called '^data .*"source_branch":"domestik/release".*"target_branch":"main".*"title":"chore\(release\): 0.1.0"'
}

@test "changelog feat bumps minor, fix bumps patch, breaking bumps major" {
  git tag v1.2.0
  commit 'fix: a bug'
  run_script changelog
  [ "$status" -eq 0 ]
  [ "$output" = 1.2.1 ]
  git tag v1.2.1
  commit 'fix: another bug'
  commit 'feat(api): a feature'
  run_script changelog
  [ "$status" -eq 0 ]
  [ "$output" = 1.3.0 ]
  git tag v1.3.0
  commit 'feat!: drop the old API'
  run_script changelog
  [ "$status" -eq 0 ]
  [ "$output" = 2.0.0 ]
  git tag v2.0.0
  commit 'fix: z

BREAKING CHANGE: the footer counts too'
  run_script changelog
  [ "$status" -eq 0 ]
  [ "$output" = 3.0.0 ]
}

@test "changelog no-op when nothing to release" {
  git tag v1.2.0
  run_script changelog
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  contains "$stderr" "nothing to release since v1.2.0"
  not_called '^curl'
  not_called '^gh'
  run git --git-dir="$ORIGIN" rev-parse --verify -q refs/heads/domestik/release
  [ "$status" -ne 0 ]
}

@test "changelog no-op in gitflow mode too" {
  git tag v1.2.0
  git checkout -q -b release/1.3.0 && git push -q origin HEAD:refs/heads/release/1.3.0 && git checkout -q --detach
  before="$(git --git-dir="$ORIGIN" rev-parse release/1.3.0)"
  INPUT_MODE=gitflow INPUT_BRANCH=release/1.3.0 run_script changelog
  [ "$status" -eq 0 ]
  contains "$stderr" "nothing to release since v1.2.0"
  [ "$(git --git-dir="$ORIGIN" rev-parse release/1.3.0)" = "$before" ]
  not_called '^curl'
}

@test "changelog non conventional commits go to Others as patch" {
  git tag v1.2.0
  commit 'random change without convention'
  run_script changelog
  [ "$status" -eq 0 ]
  [ "$output" = 1.2.1 ]
  changelog="$(released CHANGELOG.md)"
  contains "$changelog" "### Others"
  contains "$changelog" "random change without convention"
}

@test "changelog groups sections and keeps previous entries" {
  printf '# Changelog\n\nNotes du projet.\n\n## [1.2.0] - 2026-01-01\n\n### Features\n\n- old feature\n' >CHANGELOG.md
  git add CHANGELOG.md && git commit -qm 'docs: changelog'
  git tag v1.2.0
  commit 'feat: new feature'
  commit 'fix: a fix'
  run_script changelog
  [ "$status" -eq 0 ]
  changelog="$(released CHANGELOG.md)"
  [ "$(printf '%s\n' "$changelog" | head -n 3)" = "$(printf '# Changelog\n\nNotes du projet.')" ]
  [ "$(printf '%s\n' "$changelog" | grep -n '^## \[' | cut -d: -f2 | cut -c1-10)" = "$(printf '## [1.3.0]\n## [1.2.0]')" ]
  contains "$changelog" "### Features"
  contains "$changelog" "### Bug Fixes"
  contains "$changelog" "- old feature"
  # Seul CHANGELOG.md change sur la branche de release.
  [ "$(git --git-dir="$ORIGIN" diff --name-only main domestik/release)" = CHANGELOG.md ]
}

@test "changelog updates the open release MR instead of opening another" {
  api_response GET "$MR_LIST" 200 '[{"iid":7}]'
  api_response PUT "$MR_LIST/7" 200 '{"iid":7}'
  commit 'feat: first feature'
  run_script changelog
  [ "$status" -eq 0 ]
  called '^curl PUT https://gitlab.example.com/api/v4/projects/42/merge_requests/7$'
  not_called '^curl POST'
}

@test "changelog never prints or passes the release token" {
  commit 'feat: first feature'
  run_script changelog
  [ "$status" -eq 0 ]
  excludes "$output$stderr" s3cr3t
  excludes "$(cat "$CALLS")" s3cr3t
  called '^config .* -rw-------$'
}

@test "changelog fails clearly when the API refuses the MR" {
  api_response POST "$MR_LIST" 403 '{"message":"403 Forbidden"}'
  commit 'feat: first feature'
  run_script changelog
  [ "$status" -eq 1 ]
  contains "$stderr" "HTTP 403"
}

@test "changelog requires the release token" {
  unset DOMESTIK_RELEASE_TOKEN
  commit 'feat: first feature'
  run_script changelog
  [ "$status" -eq 1 ]
  contains "$stderr" "DOMESTIK_RELEASE_TOKEN"
}

@test "changelog gitflow updates CHANGELOG.md on the release branch" {
  git tag v1.3.0
  git checkout -q -b release/1.4.0
  commit 'feat: on the release'
  git push -q origin HEAD:refs/heads/release/1.4.0
  git checkout -q --detach
  INPUT_MODE=gitflow INPUT_BRANCH=release/1.4.0 run_script changelog
  [ "$status" -eq 0 ]
  [ "$output" = 1.4.0 ]
  [ "$(git --git-dir="$ORIGIN" log -1 --format=%s release/1.4.0)" = "chore(release): 1.4.0" ]
  contains "$(git --git-dir="$ORIGIN" show release/1.4.0:CHANGELOG.md)" "## [1.4.0]"
  [ "$(git --git-dir="$ORIGIN" diff --name-only release/1.4.0~1 release/1.4.0)" = CHANGELOG.md ]
  not_called '^curl'
  # Relancé sur le commit du changelog : rien ne change, aucun commit.
  git fetch -q origin release/1.4.0 && git checkout -q --detach FETCH_HEAD
  head="$(git --git-dir="$ORIGIN" rev-parse release/1.4.0)"
  INPUT_MODE=gitflow INPUT_BRANCH=release/1.4.0 run_script changelog
  [ "$status" -eq 0 ]
  [ "$(git --git-dir="$ORIGIN" rev-parse release/1.4.0)" = "$head" ]
}

@test "changelog gitflow takes the version from a hotfix branch" {
  git tag v1.4.0
  commit 'fix: urgent'
  INPUT_MODE=gitflow INPUT_BRANCH=hotfix/1.4.1 run_script changelog
  [ "$status" -eq 0 ]
  [ "$output" = 1.4.1 ]
  contains "$(git --git-dir="$ORIGIN" show hotfix/1.4.1:CHANGELOG.md)" "## [1.4.1]"
}

@test "changelog gitflow rejects a branch without version" {
  commit 'feat: x'
  INPUT_MODE=gitflow INPUT_BRANCH=feature/x run_script changelog
  [ "$status" -eq 1 ]
  contains "$stderr" "release/x.y.z or hotfix/x.y.z"
}

@test "changelog simple on GitHub opens the PR with gh" {
  unset GITLAB_CI
  export DOMESTIK_PLATFORM=github INPUT_REPOSITORY=acme/shop
  stub_script gh '[ -z "${GH_TOKEN:-}" ] || echo "gh token set" >>"$CALLS"
case "$*" in "pr list"*) echo "" ;; esac'
  commit 'feat: first feature'
  run_script changelog
  [ "$status" -eq 0 ]
  [ "$output" = 0.1.0 ]
  called '^gh pr list --repo acme/shop --head domestik/release --base main --state open'
  called '^gh pr create --repo acme/shop --head domestik/release --base main --title chore\(release\): 0.1.0'
  called '^gh token set$'
  # Push fait avec github.token : aucun workflow ; le statut requis est posé sur le commit poussé.
  head="$(git --git-dir="$ORIGIN" rev-parse domestik/release)"
  called "^gh api -X POST repos/acme/shop/statuses/$head -f state=success -f context=domestik / status "
  not_called '^curl'
  excludes "$(cat "$CALLS")" s3cr3t
}

# `gh pr edit` of the job image (gh 2.72) reads projectCards, a field GitHub removed (DOM-103).
GH_OPEN_PR='case "$*" in
  "pr list"*) echo 12 ;;
  "pr edit"*) echo "GraphQL: Projects (classic) is being deprecated (repository.pullRequest.projectCards)" >&2; exit 1 ;;
  *"body=@"*) for a in "$@"; do case "$a" in body=@*) sed "s/^/body: /" "${a#body=@}" >>"$CALLS" ;; esac; done ;;
esac'

@test "changelog simple on GitHub updates the open PR through the REST API" {
  unset GITLAB_CI
  export DOMESTIK_PLATFORM=github INPUT_REPOSITORY=acme/shop
  stub_script gh "$GH_OPEN_PR"
  commit 'feat: first feature'
  run_script changelog
  [ "$status" -eq 0 ]
  [ "$output" = 0.1.0 ]
  called '^gh api -X PATCH repos/acme/shop/pulls/12 -f title=chore\(release\): 0.1.0 -F body=@'
  called '^body: Release 0.1.0, prepared by Domestik'
  called '^body: - first feature'
  not_called '^gh pr (edit|create)'
}

@test "changelog simple on GitHub reports why the open PR cannot be updated" {
  unset GITLAB_CI
  export DOMESTIK_PLATFORM=github INPUT_REPOSITORY=acme/shop
  stub_script gh 'case "$*" in
  "pr list"*) echo 12 ;;
  *"pulls/12"*) echo "gh: Resource not accessible by integration (HTTP 403)" >&2; exit 1 ;;
esac'
  commit 'feat: first feature'
  run_script changelog
  [ "$status" -eq 1 ]
  contains "$stderr" "cannot update pull request #12"
  contains "$stderr" "HTTP 403"
}

@test "changelog gitflow on GitHub sets the required status on the changelog commit" {
  unset GITLAB_CI
  export DOMESTIK_PLATFORM=github INPUT_REPOSITORY=acme/shop
  stub gh
  git tag v1.3.0
  git checkout -q -b release/1.4.0
  commit 'feat: on the release'
  git push -q origin HEAD:refs/heads/release/1.4.0
  INPUT_MODE=gitflow INPUT_BRANCH=release/1.4.0 run_script changelog
  [ "$status" -eq 0 ]
  head="$(git --git-dir="$ORIGIN" rev-parse release/1.4.0)"
  called "^gh api -X POST repos/acme/shop/statuses/$head -f state=success -f context=domestik / status "
}

@test "changelog sets no status on GitLab" {
  commit 'feat: first feature'
  run_script changelog
  [ "$status" -eq 0 ]
  not_called 'statuses'
}

@test "changelog fails loudly on an unrecognized release merge" {
  # La MR de release 1.1.0 a été fusionnée avec un message que le flow ne reconnaît pas : le
  # pipeline l'a traitée comme un merge de travail.
  git tag v1.0.0
  commit 'feat: new feature'
  printf '# Changelog\n\n## [1.1.0] - 2026-12-06\n\n### Features\n\n- new feature\n' >CHANGELOG.md
  git add CHANGELOG.md && git commit -qm 'Release 1.1.0 (edited merge message)'
  run_script changelog
  [ "$status" -eq 1 ]
  contains "$stderr" "tag v1.1.0 does not exist"
  contains "$stderr" "did not recognize"
  not_called '^curl'
  run git --git-dir="$ORIGIN" rev-parse -q --verify domestik/release
  [ "$status" -ne 0 ]
}

@test "changelog accepts a changelog-only commit of a tagged release" {
  printf '# Changelog\n\n## [1.0.0] - 2026-12-06\n' >CHANGELOG.md
  git add CHANGELOG.md && git commit -qm 'docs: changelog typo'
  git tag v1.0.0
  commit 'fix: after the release'
  printf '# Changelog\n\n## [1.0.0] - 2026-12-06\n\nfixed typo\n' >CHANGELOG.md
  git add CHANGELOG.md && git commit -qm 'docs: changelog wording'
  run_script changelog
  [ "$status" -eq 0 ]
  [ "$output" = 1.0.1 ]
}

@test "changelog check accepts a release branch that only changes CHANGELOG.md" {
  base="$(git rev-parse HEAD)"
  printf '# Changelog\n' >CHANGELOG.md
  git add CHANGELOG.md && git commit -qm 'chore(release): 0.1.0'
  # Pipeline de MR GitLab : ni jeton de release, ni CI_COMMIT_BRANCH.
  unset DOMESTIK_RELEASE_TOKEN INPUT_BRANCH
  INPUT_MODE=check INPUT_BASE="$base" run_script changelog
  [ "$status" -eq 0 ]
  contains "$stderr" "only changes CHANGELOG.md"
  # Défaut : HEAD^1 (premier parent du commit de merge testé par GitHub).
  INPUT_MODE=check run_script changelog
  [ "$status" -eq 0 ]
}

@test "changelog check rejects a release branch that changes code" {
  base="$(git rev-parse HEAD)"
  printf '# Changelog\n' >CHANGELOG.md && echo 'v2' >app.txt
  git add -A && git commit -qm 'chore(release): 0.1.0'
  INPUT_MODE=check INPUT_BASE="$base" run_script changelog
  [ "$status" -eq 1 ]
  contains "$stderr" "app.txt"
  contains "$stderr" "may only change CHANGELOG.md"
}

# jobtoken_rewrite : comme le runner GitLab 19 (fichier inclus .gitlab-runner.ext.conf) :
# url.https://gitlab-ci-token:<jeton>@HÔTE.insteadOf = https://HÔTE. git remote get-url renvoie donc
# l'URL avec le jeton du job (le script la nettoie), et tout push vers « https://HÔTE/… » est
# réécrit vers ce jeton : ici un hôte .test qui ne résout pas, donc un push refusé. Une URL qui
# porte un utilisateur n'a plus ce préfixe, donc n'est pas réécrite ; un second insteadOf
# l'aiguille vers le vrai origin du test.
jobtoken_rewrite() {
  git remote set-url origin https://gitlab.example.test/acme/shop.git
  git config "url.https://gitlab-ci-token:jobtoken@gitlab.example.test.insteadOf" https://gitlab.example.test
  git config "url.file://$ORIGIN.insteadOf" "https://${DOMESTIK_RELEASE_USER}@gitlab.example.test/acme/shop.git"
}

@test "changelog simple pushes to a URL with the release user, out of reach of the job token insteadOf rule" {
  git tag v1.2.0
  commit 'feat: new feature'
  export DOMESTIK_RELEASE_USER=release-bot
  jobtoken_rewrite
  run_script changelog
  [ "$status" -eq 0 ]
  [ "$output" = 1.3.0 ]
  contains "$(released CHANGELOG.md)" "new feature"
  excludes "$stderr" s3cr3t
  excludes "$output" s3cr3t
}

@test "changelog gitflow pushes to a URL with the release user, out of reach of the job token insteadOf rule" {
  git tag v1.2.0
  git checkout -q -b release/1.3.0 && commit 'feat: new feature'
  git push -q origin HEAD:refs/heads/release/1.3.0
  git checkout -q --detach
  commit 'fix: a fix'
  export DOMESTIK_RELEASE_USER=release-bot
  jobtoken_rewrite
  INPUT_MODE=gitflow INPUT_BRANCH=release/1.3.0 run_script changelog
  [ "$status" -eq 0 ]
  excludes "$stderr" s3cr3t
  contains "$(git --git-dir="$ORIGIN" show release/1.3.0:CHANGELOG.md)" "### Features"
}

# B12/M10 : la détection de renommage de git diff ferait passer un fichier supprimé pour le
# nouveau CHANGELOG.md, et le « . » du motif masquerait CHANGELOG_md.
@test "changelog check rejects a deletion paired with a new CHANGELOG.md" {
  rm -f CHANGELOG.md
  seq 1 200 | sed 's/^/line /' >NOTES.md
  git add -A && git commit -qm 'docs: notes'
  base="$(git rev-parse HEAD)"
  git mv NOTES.md CHANGELOG.md && echo '## [0.1.0]' >>CHANGELOG.md
  git add -A && git commit -qm 'chore(release): 0.1.0'
  INPUT_MODE=check INPUT_BASE="$base" run_script changelog
  [ "$status" -eq 1 ]
  contains "$stderr" "NOTES.md"
}

@test "changelog check rejects a file whose name only looks like CHANGELOG.md" {
  base="$(git rev-parse HEAD)"
  echo x >CHANGELOG_md
  git add -A && git commit -qm 'chore(release): 0.1.0'
  INPUT_MODE=check INPUT_BASE="$base" run_script changelog
  [ "$status" -eq 1 ]
  contains "$stderr" "CHANGELOG_md"
}
