#!/usr/bin/env bats
# Tests de scripts/promote.sh : vrai registre local (crane registry serve) et vrai dépôt git.
# Focus de revue n°2 : un merge sur main qui change du code par rapport à l'image candidate
# ne doit produire ni image x.y.z, ni déploiement.

load helpers/common

setup_file() {
  start_registry
}

teardown_file() {
  stop_registry
}

setup() {
  common_setup
  git_identity
  export DOMESTIK_REGISTRY="$REG" DOMESTIK_IMAGE="$REG/acme-shop/shop-$BATS_TEST_NUMBER"
  export DOMESTIK_REGISTRY_USER=robot DOMESTIK_REGISTRY_PASSWORD=s3cr3t
  # Dépôt du client : le commit candidat, construit et validé (rc).
  git init -q .
  mkdir src && echo 'v1' >src/app.js && echo '# Changelog' >CHANGELOG.md
  git add . && git commit -qm 'feat: app'
  CANDIDATE=$(git rev-parse HEAD)
  # Image candidate 1.0.0-rc.1, avec le label de révision posé par build.
  printf 'hello\n' >"$BATS_TEST_TMPDIR/hello.txt"
  tar -C "$BATS_TEST_TMPDIR" -cf "$BATS_TEST_TMPDIR/layer.tar" hello.txt
  crane append -f "$BATS_TEST_TMPDIR/layer.tar" -t "$DOMESTIK_IMAGE:base" >/dev/null 2>&1
  crane mutate --label "org.opencontainers.image.revision=$CANDIDATE" -t "$DOMESTIK_IMAGE:1.0.0-rc.1" "$DOMESTIK_IMAGE:base" >/dev/null 2>&1
  RC_DIGEST=$(crane digest "$DOMESTIK_IMAGE:1.0.0-rc.1")
  export INPUT_CANDIDATE_TAG=1.0.0-rc.1 INPUT_RELEASE_TAG=1.0.0
}

@test "promote copies by digest without rebuild" {
  export DOMESTIK_OUTPUT="$WORK/out"
  run_script promote
  [ "$status" -eq 0 ]
  [ "$(crane digest "$DOMESTIK_IMAGE:1.0.0")" = "$RC_DIGEST" ]
  [ "$(crane digest "$DOMESTIK_IMAGE:1.0.0-rc.1")" = "$RC_DIGEST" ]
  [ "$output" = "$RC_DIGEST" ]
  [ "$(cat out)" = "digest=$RC_DIGEST" ]
}

@test "promote rejects code diff" {
  echo 'v2' >src/app.js && git commit -qam 'fix: changed at merge'
  run_script promote
  [ "$status" -ne 0 ]
  contains "$stderr" "code differs from the validated image"
  contains "$stderr" 'src/app.js'
  run crane digest "$DOMESTIK_IMAGE:1.0.0"
  [ "$status" -ne 0 ]
}

@test "promote allows changelog-only diff" {
  echo '## [1.0.0]' >>CHANGELOG.md && git commit -qam 'chore: release 1.0.0'
  run_script promote
  [ "$status" -eq 0 ]
  [ "$(crane digest "$DOMESTIK_IMAGE:1.0.0")" = "$RC_DIGEST" ]
}

@test "promote fails when candidate_commit contradicts the image label" {
  echo 'v2' >src/app.js && git commit -qam 'feat: v2'
  INPUT_CANDIDATE_COMMIT=$(git rev-parse HEAD) run_script promote
  [ "$status" -ne 0 ]
  contains "$stderr" "contradicts the org.opencontainers.image.revision label"
  contains "$stderr" "$CANDIDATE"
  run crane digest "$DOMESTIK_IMAGE:1.0.0"
  [ "$status" -ne 0 ]
}

@test "promote accepts candidate_commit equal to the image label, short or full" {
  INPUT_CANDIDATE_COMMIT=$CANDIDATE run_script promote
  [ "$status" -eq 0 ]
  crane delete "$DOMESTIK_IMAGE:1.0.0" >/dev/null 2>&1 || true
  INPUT_RELEASE_TAG=1.0.1 INPUT_CANDIDATE_COMMIT=$(printf '%s' "$CANDIDATE" | cut -c1-8) run_script promote
  [ "$status" -eq 0 ]
}

@test "promote uses candidate_commit when the image has no label" {
  crane mutate --label foo=bar -t "$DOMESTIK_IMAGE:1.0.0-rc.2" "$DOMESTIK_IMAGE:base" >/dev/null 2>&1
  INPUT_CANDIDATE_TAG=1.0.0-rc.2 INPUT_CANDIDATE_COMMIT=$CANDIDATE run_script promote
  [ "$status" -eq 0 ]
  echo 'v2' >src/app.js && git commit -qam 'feat: v2'
  INPUT_RELEASE_TAG=1.0.2 INPUT_CANDIDATE_TAG=1.0.0-rc.2 INPUT_CANDIDATE_COMMIT=$CANDIDATE run_script promote
  [ "$status" -ne 0 ]
  contains "$stderr" "code differs from the validated image"
}

@test "promote fails when the candidate image has no revision label" {
  crane mutate --label foo=bar -t "$DOMESTIK_IMAGE:1.0.0-rc.2" "$DOMESTIK_IMAGE:base" >/dev/null 2>&1
  INPUT_CANDIDATE_TAG=1.0.0-rc.2 run_script promote
  [ "$status" -eq 1 ]
  contains "$stderr" 'org.opencontainers.image.revision'
}

@test "promote fails when the candidate image does not exist" {
  INPUT_CANDIDATE_TAG=9.9.9-rc.1 run_script promote
  [ "$status" -eq 1 ]
  contains "$stderr" '9.9.9-rc.1'
}

@test "promote is idempotent when the release tag already has the same digest" {
  crane tag "$DOMESTIK_IMAGE:1.0.0-rc.1" 1.0.0 >/dev/null 2>&1
  run_script promote
  [ "$status" -eq 0 ]
  [ "$output" = "$RC_DIGEST" ]
}

@test "promote refuses a release tag that points to another image" {
  crane append -f "$BATS_TEST_TMPDIR/layer.tar" -t "$DOMESTIK_IMAGE:1.0.0" >/dev/null 2>&1
  crane mutate --label x=y -t "$DOMESTIK_IMAGE:1.0.0" "$DOMESTIK_IMAGE:1.0.0" >/dev/null 2>&1
  other=$(crane digest "$DOMESTIK_IMAGE:1.0.0")
  run_script promote
  [ "$status" -eq 1 ]
  [ "$(crane digest "$DOMESTIK_IMAGE:1.0.0")" = "$other" ]
}

@test "promote rejects invalid tags" {
  INPUT_RELEASE_TAG='1.0.0;x' run_script promote
  [ "$status" -eq 1 ]
  contains "$stderr" 'tag'
}

@test "promote never prints the registry password" {
  run_script promote
  [ "$status" -eq 0 ]
  excludes "$output$stderr" 's3cr3t'
}
