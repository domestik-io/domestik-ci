#!/usr/bin/env bats
# Tests de scripts/lint.sh : linter de la stack, sans effet s'il n'est pas configuré.

load helpers/common

setup() {
  common_setup
  stub npm; stub pip; stub python; stub go
  stub_script composer 'case "$1" in run-script) [ "$2" = "--list" ] && printf "%s\n" "  ${COMPOSER_SCRIPTS:-}";; esac; exit 0'
}

@test "lint node runs npm run lint --if-present" {
  touch package.json package-lock.json
  run_script lint
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "$(printf 'npm ci\nnpm run lint --if-present')" ]
}

@test "lint python runs ruff when it is declared" {
  printf 'fastapi\nruff==0.14.*\n' >requirements.txt
  run_script lint
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "$(printf 'pip install -r requirements.txt\npython -m ruff check .')" ]
}

@test "lint python is a no-op without ruff" {
  printf 'fastapi\n' >requirements.txt
  run_script lint
  [ "$status" -eq 0 ]
  [ ! -s "$CALLS" ]
  contains "$stderr" "no linter configured"
}

@test "lint go runs go vet" {
  touch go.mod
  run_script lint
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "go vet ./..." ]
}

@test "lint php runs the composer lint script when defined" {
  touch composer.json
  COMPOSER_SCRIPTS=lint run_script lint
  [ "$status" -eq 0 ]
  called '^composer run-script lint$'
}

@test "lint php is a no-op without a lint script" {
  touch composer.json
  COMPOSER_SCRIPTS=test run_script lint
  [ "$status" -eq 0 ]
  not_called '^composer run-script lint$'
  contains "$stderr" "no linter configured"
}

@test "lint script input overrides default" {
  touch package.json
  INPUT_SCRIPT='npm run lint:strict' run_script lint
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "npm run lint:strict" ]
}

@test "lint python without any dependency file does not read stdin" {
  stub pip
  stub python
  INPUT_STACK=python run_script lint <<<'ruff'
  [ "$status" -eq 0 ]
  contains "$stderr" "no linter configured"
  not_called '^(pip|python)'
}

# B01 : les scripts tiers (postinstall npm, setup.py, scripts Composer) ne voient aucun secret de
# déploiement.
@test "lint never passes the DOMESTIK_* secrets to npm" {
  touch package.json
  export_secrets
  env_dump_stub npm
  run_script lint
  [ "$status" -eq 0 ]
  assert_no_secret
}

@test "lint never passes the DOMESTIK_* secrets to pip" {
  echo ruff >requirements.txt
  export_secrets
  env_dump_stub pip
  run_script lint
  [ "$status" -eq 0 ]
  assert_no_secret
}

@test "lint never passes the DOMESTIK_* secrets to composer" {
  touch composer.json
  export_secrets
  env_dump_stub composer
  run_script lint
  [ "$status" -eq 0 ]
  assert_no_secret
}

@test "lint never passes the DOMESTIK_* secrets to the script input" {
  export_secrets
  env_dump_stub custom
  INPUT_SCRIPT='custom --strict' run_script lint
  [ "$status" -eq 0 ]
  assert_no_secret
}

# Gabarit fastapi : ruff déclaré dans requirements-dev.txt, installé avant le lint.
@test "lint python installs requirements-dev.txt when ruff is declared there" {
  touch requirements.txt
  echo 'ruff==0.8.0' >requirements-dev.txt
  run_script lint
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "$(printf 'pip install -r requirements.txt\npip install -r requirements-dev.txt\npython -m ruff check .')" ]
}

# DOM-113 : entrée path, le dossier du dépôt où tourne le composant.
node_in() {
  mkdir -p "$1"
  touch "$1/package.json" "$1/package-lock.json"
  stub_script npm 'pwd -P >>"$CALLS"'
}

physical() { (cd -- "$1" && pwd -P); }

@test "lint runs in path" {
  touch go.mod
  node_in apps/web
  INPUT_PATH=apps/web run_script lint
  [ "$status" -eq 0 ]
  called '^npm ci$'
  called "^$(physical "$WORK/apps/web")$"
  not_called '^go '
}

@test "lint runs the script input in path" {
  mkdir -p apps/web
  stub_script custom 'pwd -P >>"$CALLS"'
  INPUT_PATH=apps/web INPUT_SCRIPT=custom run_script lint
  [ "$status" -eq 0 ]
  called "^$(physical "$WORK/apps/web")$"
}

@test "lint fails when path is missing" {
  touch package.json
  INPUT_PATH=apps/web run_script lint
  [ "$status" -eq 1 ]
  contains "$stderr" "path not found: apps/web"
  [ ! -s "$CALLS" ]
}

@test "lint rejects a path outside the repository" {
  touch package.json
  local p
  for p in ../x /etc .. a/../.. ./apps apps/ a//b 'a b' 'a#b' "$(printf '%0256d' 0)"; do
    mkdir -p apps a/b "a b" "a#b"
    INPUT_PATH="$p" run_script lint
    [ "$status" -eq 1 ] || { echo "accepted: $p" >&2; return 1; }
    contains "$stderr" "input path must stay inside the repository"
  done
  [ ! -s "$CALLS" ]
}

@test "lint refuses a path whose symlink leads outside the repository" {
  touch package.json
  node_in "$BATS_TEST_TMPDIR/outside"
  node_in "$BATS_TEST_TMPDIR/work-evil"
  mkdir apps
  ln -s "$BATS_TEST_TMPDIR/outside" apps/out
  ln -s ../../work-evil apps/trap
  ln -s .. parent
  local p
  for p in apps/out apps/trap parent; do
    INPUT_PATH="$p" run_script lint
    [ "$status" -eq 1 ] || { echo "accepted: $p" >&2; return 1; }
    contains "$stderr" "input path must stay inside the repository"
  done
  not_called '^npm'
}

@test "lint follows a symlink that stays inside the repository" {
  node_in real/web
  ln -s real link
  INPUT_PATH=link/web run_script lint
  [ "$status" -eq 0 ]
  called "^$(physical "$WORK/real/web")$"
}

@test "lint accepts a path that starts with a dash" {
  local p
  for p in - -x; do
    : >"$CALLS"
    node_in "./$p"
    OLDPWD=/ INPUT_PATH="$p" run_script lint
    [ "$status" -eq 0 ]
    called "^$(physical "$WORK/$p")$"
  done
}

@test "lint in path still passes no DOMESTIK_* secret" {
  mkdir -p apps/web && touch apps/web/package.json
  export_secrets
  env_dump_stub npm
  INPUT_PATH=apps/web run_script lint
  [ "$status" -eq 0 ]
  assert_no_secret
}

# GitLab : l'entrée du flow arrive en DOMESTIK_INPUT_PATH ; INPUT_PATH peut servir au client.
@test "lint reads path from DOMESTIK_INPUT_PATH, and INPUT_PATH only without it" {
  mkdir -p apps/web && touch apps/web/package.json
  stub_script npm 'pwd -P >>"$CALLS"'
  INPUT_PATH=elsewhere DOMESTIK_INPUT_PATH=apps/web run_script lint
  [ "$status" -eq 0 ]
  called "^$(cd apps/web && pwd -P)$"
  touch package.json
  local v
  for v in "" .; do
    : >"$CALLS"
    INPUT_PATH=elsewhere DOMESTIK_INPUT_PATH="$v" run_script lint
    [ "$status" -eq 0 ]
    called "^npm run lint --if-present$"
    called "^$(pwd -P)$"
  done
}
