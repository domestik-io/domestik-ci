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
