#!/usr/bin/env bats
# Tests de scripts/test.sh : commande de test par stack, remplaçable par l'entrée script.

load helpers/common

setup() {
  common_setup
  stub npm; stub pip; stub pytest; stub composer; stub go
  mkdir -p vendor/bin && printf '#!/bin/sh\nprintf "%%s\\n" "phpunit${*:+ $*}" >>"$CALLS"\n' >vendor/bin/phpunit && chmod +x vendor/bin/phpunit
}

@test "test uses stack default command" {
  touch package.json package-lock.json
  run_script test
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "$(printf 'npm ci\nnpm test')" ]
}

@test "test node without lockfile uses npm install" {
  touch package.json
  run_script test
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "$(printf 'npm install\nnpm test')" ]
}

@test "test python installs requirements then runs pytest" {
  touch requirements.txt
  run_script test
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "$(printf 'pip install -r requirements.txt\npytest')" ]
}

@test "test php runs composer install then phpunit" {
  touch composer.json
  run_script test
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "$(printf 'composer install --no-interaction --no-progress\nphpunit')" ]
}

@test "test go runs go test" {
  touch go.mod
  run_script test
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "go test ./..." ]
}

@test "test stack input wins over detection" {
  touch package.json
  INPUT_STACK=go run_script test
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "go test ./..." ]
}

@test "test script input overrides default" {
  touch package.json
  INPUT_SCRIPT='npm run test:unit -- --ci' run_script test
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "npm run test:unit -- --ci" ]
}

@test "test fails when the test command fails" {
  touch go.mod
  stub go 3
  run_script test
  [ "$status" -ne 0 ]
}

@test "test rejects an unknown stack" {
  INPUT_STACK=ruby run_script test
  [ "$status" -eq 1 ]
  contains "$stderr" "ruby"
}

# B01 : les scripts tiers (postinstall npm, setup.py, scripts Composer, tests du client) ne
# voient aucun secret de déploiement.
@test "test never passes the DOMESTIK_* secrets to the node install and tests" {
  touch package.json package-lock.json
  export_secrets
  env_dump_stub npm
  run_script test
  [ "$status" -eq 0 ]
  assert_no_secret
  contains "$(cat "$ENV_DUMP")" "DOMESTIK_REGISTRY=registry.example.com"
}

@test "test never passes the DOMESTIK_* secrets to pip and pytest" {
  touch requirements.txt
  export_secrets
  env_dump_stub pip
  stub_script pytest 'env >>"$ENV_DUMP"'
  run_script test
  [ "$status" -eq 0 ]
  assert_no_secret
}

@test "test never passes the DOMESTIK_* secrets to composer" {
  touch composer.json
  export_secrets
  env_dump_stub composer
  run_script test
  [ "$status" -eq 0 ]
  assert_no_secret
}

@test "test never passes the DOMESTIK_* secrets to the script input" {
  export_secrets
  env_dump_stub custom
  INPUT_SCRIPT='custom --ci' run_script test
  [ "$status" -eq 0 ]
  assert_no_secret
}

# Gabarit fastapi : dépendances d'exécution dans requirements.txt, outils de test (pytest, ruff)
# dans requirements-dev.txt.
@test "test python also installs requirements-dev.txt when present" {
  touch requirements.txt requirements-dev.txt
  run_script test
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "$(printf 'pip install -r requirements.txt\npip install -r requirements-dev.txt\npytest')" ]
}

@test "test python installs requirements-dev.txt alongside pyproject.toml" {
  touch pyproject.toml requirements-dev.txt
  run_script test
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "$(printf 'pip install .\npip install -r requirements-dev.txt\npytest')" ]
}

# DOM-113 : entrée path.
@test "test runs in path" {
  touch go.mod
  mkdir -p apps/web && touch apps/web/package.json
  stub_script npm 'pwd -P >>"$CALLS"'
  INPUT_PATH=apps/web run_script test
  [ "$status" -eq 0 ]
  called '^npm test$'
  called "^$(cd apps/web && pwd -P)$"
  not_called '^go '
}

@test "test runs the script input in path" {
  mkdir -p apps/web
  stub_script custom 'pwd -P >>"$CALLS"'
  INPUT_PATH=apps/web INPUT_SCRIPT=custom run_script test
  [ "$status" -eq 0 ]
  called "^$(cd apps/web && pwd -P)$"
}

@test "test fails when path is missing or outside the repository" {
  touch package.json
  INPUT_PATH=apps/web run_script test
  [ "$status" -eq 1 ]
  contains "$stderr" "path not found: apps/web"
  local p
  for p in ../x /etc; do
    INPUT_PATH="$p" run_script test
    [ "$status" -eq 1 ]
    contains "$stderr" "input path must stay inside the repository"
  done
  [ ! -s "$CALLS" ]
}

# GitLab : l'entrée du flow arrive en DOMESTIK_INPUT_PATH ; INPUT_PATH peut servir au client.
@test "test reads path from DOMESTIK_INPUT_PATH, and INPUT_PATH only without it" {
  mkdir -p apps/web && touch apps/web/package.json
  stub_script npm 'pwd -P >>"$CALLS"'
  INPUT_PATH=elsewhere DOMESTIK_INPUT_PATH=apps/web run_script test
  [ "$status" -eq 0 ]
  called "^$(cd apps/web && pwd -P)$"
  touch package.json
  local v
  for v in "" .; do
    : >"$CALLS"
    INPUT_PATH=elsewhere DOMESTIK_INPUT_PATH="$v" run_script test
    [ "$status" -eq 0 ]
    called "^npm test$"
    called "^$(pwd -P)$"
  done
}
