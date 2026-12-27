#!/usr/bin/env bats
# Tests de scripts/lib.sh, la bibliothèque commune (sh POSIX) des scripts de composants.

load helpers/common

setup() {
  common_setup
  LIB="$SCRIPTS/lib.sh"
}

# lib CODE : source lib.sh puis exécute CODE, sous le shell testé.
lib() {
  run --separate-stderr $SH -c ". '$LIB'; $1"
}

@test "log writes a prefixed line to stderr only" {
  lib "log 'bonjour'"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$stderr" = "[domestik] bonjour" ]
}

@test "die prints an error and exits 1" {
  lib "die 'raté'; echo jamais"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ "$stderr" = "[domestik] error: raté" ]
}

@test "need_env fails on a missing variable and names it" {
  lib "need_env DOMESTIK_IMAGE"
  [ "$status" -eq 1 ]
  contains "$stderr" "DOMESTIK_IMAGE"
}

@test "need_env fails on an empty variable" {
  DOMESTIK_IMAGE= lib "need_env DOMESTIK_IMAGE"
  [ "$status" -eq 1 ]
  contains "$stderr" "DOMESTIK_IMAGE"
}

@test "need_env never prints the value of a variable" {
  export DOMESTIK_REGISTRY_PASSWORD=s3cr3t
  lib "need_env DOMESTIK_REGISTRY_PASSWORD DOMESTIK_IMAGE"
  [ "$status" -eq 1 ]
  excludes "$stderr" "s3cr3t"
  excludes "$output" "s3cr3t"
}

@test "need_env succeeds when every variable is set" {
  export DOMESTIK_IMAGE=r/p DOMESTIK_REGISTRY=r
  lib "need_env DOMESTIK_IMAGE DOMESTIK_REGISTRY && echo ok"
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}

@test "need_env rejects an invalid variable name" {
  # Sans validation du nom, cette charge serait exécutée par l'eval de _value.
  lib 'need_env '"'"'X:-$(touch pwned)}${Y'"'"
  [ "$status" -eq 1 ]
  contains "$stderr" "invalid variable name"
  [ ! -e pwned ]
}

@test "need_cmd fails on a missing command and names it" {
  lib "need_cmd domestik-outil-absent"
  [ "$status" -eq 1 ]
  contains "$stderr" "domestik-outil-absent"
}

@test "lib enables errexit and nounset" {
  lib 'echo "$-"'
  [ "$status" -eq 0 ]
  contains "$output" "e"
  contains "$output" "u"
}

@test "lib enables pipefail when the shell supports it" {
  if ! $SH -c 'set -o pipefail' 2>/dev/null; then skip "pipefail absent de $SH"; fi
  lib 'false | true; echo jamais'
  [ "$status" -ne 0 ]
  excludes "$output" "jamais"
}

@test "input reads INPUT_<NAME> with a default" {
  export INPUT_CONTEXT=app
  lib 'printf "%s|%s\n" "$(input context .)" "$(input strategy auto)"'
  [ "$status" -eq 0 ]
  [ "$output" = "app|auto" ]
}

@test "input without default fails when the input is empty" {
  lib 'input tag'
  [ "$status" -eq 1 ]
  contains "$stderr" "tag"
}

@test "output writes name=value for GitHub by default" {
  export DOMESTIK_OUTPUT="$WORK/out"
  lib 'output digest sha256:abc'
  [ "$status" -eq 0 ]
  [ "$(cat "$WORK/out")" = "digest=sha256:abc" ]
}

@test "output writes DOMESTIK_<NAME> in dotenv format for GitLab" {
  export DOMESTIK_OUTPUT="$WORK/push.env" DOMESTIK_OUTPUT_FORMAT=dotenv
  lib 'output digest sha256:abc'
  [ "$status" -eq 0 ]
  [ "$(cat "$WORK/push.env")" = "DOMESTIK_DIGEST=sha256:abc" ]
}

@test "detect_stack finds each stack and prefers php over node" {
  for f in go.mod composer.json requirements.txt pyproject.toml package.json; do
    rm -rf "$WORK/p" && mkdir -p "$WORK/p" && touch "$WORK/p/$f"
    lib "cd '$WORK/p' && detect_stack"
    [ "$status" -eq 0 ]
    case "$f" in
      go.mod) [ "$output" = go ] ;;
      composer.json) [ "$output" = php ] ;;
      package.json) [ "$output" = node ] ;;
      *) [ "$output" = python ] ;;
    esac
  done
  rm -rf "$WORK/p" && mkdir -p "$WORK/p" && touch "$WORK/p/package.json" "$WORK/p/composer.json"
  lib "cd '$WORK/p' && detect_stack"
  [ "$output" = php ]
}

@test "detect_stack fails clearly when nothing is recognised" {
  lib "detect_stack"
  [ "$status" -eq 1 ]
  contains "$stderr" "stack"
}

@test "registry_auth writes a docker config without printing the password" {
  export DOMESTIK_REGISTRY=harbor.example.com DOMESTIK_REGISTRY_USER='robot$p+push' DOMESTIK_REGISTRY_PASSWORD=s3cr3t
  lib "registry_auth '$WORK/docker'"
  [ "$status" -eq 0 ]
  excludes "$output$stderr" "s3cr3t"
  run jq -r '.auths["harbor.example.com"].auth' "$WORK/docker/config.json"
  [ "$(printf '%s' "$output" | base64 -d)" = 'robot$p+push:s3cr3t' ]
  [ "$(ls -l "$WORK/docker/config.json" | cut -c1-10)" = "-rw-------" ]
}

@test "ensure_pkgs installs the package named after the colon" {
  stub_script apk 'printf "#!/bin/sh\n" >"$(dirname "$0")/domestik-gh"; chmod +x "$(dirname "$0")/domestik-gh"'
  lib "ensure_pkgs sh domestik-gh:domestik-github-cli"
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "apk add --no-cache --quiet domestik-github-cli" ]
  contains "$stderr" "installing domestik-github-cli (apk)"
}

@test "ensure_pkgs fails on a command still missing" {
  stub apk
  lib "ensure_pkgs domestik-nope:domestik-nope-pkg"
  [ "$status" -eq 1 ]
  contains "$stderr" "command domestik-nope not found"
}

@test "ci_platform reads DOMESTIK_PLATFORM, GITLAB_CI then GITHUB_ACTIONS" {
  DOMESTIK_PLATFORM=github GITLAB_CI=true lib "ci_platform"
  [ "$output" = github ]
  GITLAB_CI=true lib "ci_platform"
  [ "$output" = gitlab ]
  GITHUB_ACTIONS=true lib "ci_platform"
  [ "$output" = github ]
  DOMESTIK_PLATFORM=gitea lib "ci_platform"
  [ "$status" -eq 1 ]
  env -u GITLAB_CI -u GITHUB_ACTIONS $SH -c ". '$LIB'; ci_platform" 2>"$WORK/err" || true
  contains "$(cat "$WORK/err")" "unknown CI platform"
}

@test "valid_version accepts x.y.z only" {
  for v in 0.1.0 1.4.0 10.20.30; do
    lib "valid_version $v"
    [ "$status" -eq 0 ]
  done
  for v in 1.4 1.4.0.1 v1.4.0 01.2.3 1.2.x 1..2 1.2.3-rc.1 ''; do
    lib "valid_version '$v'"
    [ "$status" -eq 1 ]
  done
}

@test "env_dir puts the environment under the component when there is one" {
  lib "env_dir '' dev; env_dir web prod"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'envs/dev\ncomponents/web/envs/prod')" ]
}

@test "valid_component accepts component names and refuses the others" {
  for c in a app web-2 abcdefghijklmnopqrst; do
    lib "valid_component '$c'"
    [ "$status" -eq 0 ]
  done
  for c in '' 2web -web web- Web wEb 'a b' 'a/b' '../x' abcdefghijklmnopqrstu; do
    lib "valid_component '$c'"
    [ "$status" -eq 1 ]
    contains "$stderr" "invalid component"
  done
}
