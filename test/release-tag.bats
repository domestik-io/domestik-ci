#!/usr/bin/env bats
# Tests de scripts/release-tag.sh : vrai git, faux curl (API GitLab) et faux gh.

load helpers/common

setup() {
  common_setup
  client_repo
  fake_api
  export GITLAB_CI=true CI_API_V4_URL=https://gitlab.example.com/api/v4 CI_PROJECT_ID=42
  export DOMESTIK_RELEASE_TOKEN=s3cr3t DOMESTIK_OUTPUT="$WORK/out"
  SHA="$(git rev-parse HEAD)"
  export INPUT_SHA="$SHA"
  api_response POST /api/v4/projects/42/repository/tags 201 '{"name":"v1.4.0"}'
}

@test "release-tag reads version from branch name" {
  api_response GET "/api/v4/projects/42/repository/commits/$SHA/merge_requests" 200 \
    '[{"iid":3,"state":"merged","source_branch":"release/1.4.0","target_branch":"main"}]'
  INPUT_MODE=gitflow run_script release-tag
  [ "$status" -eq 0 ]
  [ "$output" = 1.4.0 ]
  [ "$(cat out)" = "$(printf 'version=1.4.0\nrelease=true')" ]
  called "^curl GET https://gitlab.example.com/api/v4/projects/42/repository/tags/v1.4.0$"
  called '^curl POST https://gitlab.example.com/api/v4/projects/42/repository/tags$'
  called "^data .*\"tag_name\":\"v1.4.0\".*\"ref\":\"$SHA\""
}

@test "release-tag reads a hotfix version from the merge commit message when the API finds no MR" {
  api_response GET "/api/v4/projects/42/repository/commits/$SHA/merge_requests" 200 '[]'
  git commit -q --allow-empty -m "Merge branch 'hotfix/1.4.1' into 'main'

See merge request acme/shop!4"
  export INPUT_SHA="$(git rev-parse HEAD)"
  INPUT_MODE=gitflow run_script release-tag
  [ "$status" -eq 0 ]
  [ "$output" = 1.4.1 ]
}

@test "release-tag reads a GitHub merge message" {
  git commit -q --allow-empty -m "Merge pull request #12 from acme/release/2.0.0

chore: release"
  export INPUT_SHA="$(git rev-parse HEAD)"
  INPUT_MODE=gitflow run_script release-tag
  [ "$status" -eq 0 ]
  [ "$output" = 2.0.0 ]
}

@test "release-tag does nothing on a main merge that is not a release" {
  api_response GET "/api/v4/projects/42/repository/commits/$SHA/merge_requests" 200 \
    '[{"iid":3,"state":"merged","source_branch":"domestik/ci-setup","target_branch":"main"}]'
  INPUT_MODE=gitflow run_script release-tag
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  contains "$stderr" "no release in this pipeline"
  [ "$(cat out)" = release=false ]
  not_called '^curl POST'
  not_called 'repository/tags'
}

@test "release-tag fails when it cannot tell whether the merge is a release" {
  api_response GET "/api/v4/projects/42/repository/commits/$SHA/merge_requests" 500 '{"message":"boom"}'
  INPUT_MODE=gitflow run_script release-tag
  [ "$status" -eq 1 ]
  contains "$stderr" "could not be read"
  not_called '^curl POST'
}

@test "release-tag with create false checks the tag without creating it" {
  printf '## [1.5.0] - 2026-12-06\n' >CHANGELOG.md
  INPUT_MODE=simple INPUT_CREATE=false run_script release-tag
  [ "$status" -eq 0 ]
  [ "$output" = 1.5.0 ]
  [ "$(cat out)" = "$(printf 'version=1.5.0\nrelease=true')" ]
  called "^curl GET https://gitlab.example.com/api/v4/projects/42/repository/tags/v1.5.0$"
  not_called '^curl POST'
}

@test "release-tag with create false still refuses a tag on another commit" {
  printf '## [1.5.0] - 2026-12-06\n' >CHANGELOG.md
  api_response GET /api/v4/projects/42/repository/tags/v1.5.0 200 '{"name":"v1.5.0","commit":{"id":"0123456789abcdef0123456789abcdef01234567"}}'
  INPUT_MODE=simple INPUT_CREATE=false run_script release-tag
  [ "$status" -eq 1 ]
  contains "$stderr" "already exists on another commit"
}

@test "release-tag reads version from changelog" {
  printf '# Changelog\n\n## [1.5.0] - 2026-12-06\n\n### Features\n\n- x\n\n## [1.4.0] - 2026-11-01\n' >CHANGELOG.md
  INPUT_MODE=simple run_script release-tag
  [ "$status" -eq 0 ]
  [ "$output" = 1.5.0 ]
  called "^data .*\"tag_name\":\"v1.5.0\""
}

@test "release-tag fails without a version in the changelog" {
  printf '# Changelog\n\nnothing yet\n' >CHANGELOG.md
  INPUT_MODE=simple run_script release-tag
  [ "$status" -eq 1 ]
  contains "$stderr" "no ## [x.y.z] entry in CHANGELOG.md"
}

@test "release-tag accepts an existing tag on the same commit" {
  printf '## [1.5.0] - 2026-12-06\n' >CHANGELOG.md
  api_response GET /api/v4/projects/42/repository/tags/v1.5.0 200 "{\"name\":\"v1.5.0\",\"commit\":{\"id\":\"$SHA\"}}"
  INPUT_MODE=simple run_script release-tag
  [ "$status" -eq 0 ]
  [ "$output" = 1.5.0 ]
  not_called '^curl POST'
}

@test "release-tag refuses an existing tag on another commit" {
  printf '## [1.5.0] - 2026-12-06\n' >CHANGELOG.md
  api_response GET /api/v4/projects/42/repository/tags/v1.5.0 200 '{"name":"v1.5.0","commit":{"id":"0123456789abcdef0123456789abcdef01234567"}}'
  INPUT_MODE=simple run_script release-tag
  [ "$status" -eq 1 ]
  contains "$stderr" "tag v1.5.0 already exists on another commit"
  not_called '^curl POST'
}

@test "release-tag never prints or passes the release token" {
  printf '## [1.5.0] - 2026-12-06\n' >CHANGELOG.md
  INPUT_MODE=simple run_script release-tag
  [ "$status" -eq 0 ]
  excludes "$output$stderr$(cat "$CALLS")" s3cr3t
  called '^config .* -rw-------$'
}

@test "release-tag on GitHub reads the merged PR and creates the tag with gh" {
  unset GITLAB_CI
  export DOMESTIK_PLATFORM=github INPUT_REPOSITORY=acme/shop
  stub_script gh 'case "$*" in
  *"/commits/"*"/pulls"*) echo release/3.1.0 ;;
  *"git/ref/tags/"*) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
esac'
  INPUT_MODE=gitflow run_script release-tag
  [ "$status" -eq 0 ]
  [ "$output" = 3.1.0 ]
  called "^gh api repos/acme/shop/commits/$SHA/pulls"
  called "^gh api -X POST repos/acme/shop/git/refs -f ref=refs/tags/v3.1.0 -f sha=$SHA$"
  not_called '^curl'
}
