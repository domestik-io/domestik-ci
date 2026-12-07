#!/usr/bin/env bats
# Tests de scripts/push.sh contre un vrai registre local (crane registry serve).

load helpers/common

setup_file() {
  start_registry
}

teardown_file() {
  stop_registry
}

setup() {
  common_setup
  export DOMESTIK_REGISTRY="$REG" DOMESTIK_IMAGE="$REG/acme-shop/shop"
  export DOMESTIK_REGISTRY_USER=robot DOMESTIK_REGISTRY_PASSWORD=s3cr3t
  # Archive docker d'une petite image, comme kaniko --tar-path.
  printf 'hello %s\n' "$BATS_TEST_NUMBER" >"$BATS_TEST_TMPDIR/hello.txt"
  tar -C "$BATS_TEST_TMPDIR" -cf "$BATS_TEST_TMPDIR/layer.tar" hello.txt
  crane append -f "$BATS_TEST_TMPDIR/layer.tar" -t "$DOMESTIK_IMAGE:local" -o image.tar >/dev/null 2>&1
}

@test "push writes digest output" {
  export DOMESTIK_OUTPUT="$WORK/out"
  INPUT_TAG=dev-1234abcd run_script push
  [ "$status" -eq 0 ]
  digest=$(crane digest "$DOMESTIK_IMAGE:dev-1234abcd")
  [ "${digest#sha256:}" != "$digest" ]
  [ "$(cat out)" = "$(printf 'digest=%s\ntag=dev-1234abcd' "$digest")" ]
  [ "$output" = "$digest" ]
}

@test "push writes a dotenv for GitLab" {
  export DOMESTIK_OUTPUT="$WORK/push.env" DOMESTIK_OUTPUT_FORMAT=dotenv
  INPUT_TAG=1.0.0-rc.1 run_script push
  [ "$status" -eq 0 ]
  [ "$(cat push.env)" = "$(printf 'DOMESTIK_DIGEST=%s\nDOMESTIK_TAG=1.0.0-rc.1' "$(crane digest "$DOMESTIK_IMAGE:1.0.0-rc.1")")" ]
}

@test "push copies a buildpack image by digest without rebuild" {
  crane push image.tar "$DOMESTIK_IMAGE:build-42" >/dev/null 2>&1
  src=$(crane digest "$DOMESTIK_IMAGE:build-42")
  rm image.tar
  printf '%s@%s\n' "$DOMESTIK_IMAGE" "$src" >image.ref
  INPUT_TAG=dev-cafe0001 run_script push
  [ "$status" -eq 0 ]
  [ "$(crane digest "$DOMESTIK_IMAGE:dev-cafe0001")" = "$src" ]
}

@test "push fails without a build output" {
  rm image.tar
  INPUT_TAG=dev-1 run_script push
  [ "$status" -eq 1 ]
  contains "$stderr" "image.tar"
}

@test "push rejects an invalid tag" {
  INPUT_TAG='bad tag' run_script push
  [ "$status" -eq 1 ]
  contains "$stderr" "tag"
}

@test "push never prints the registry password" {
  INPUT_TAG=dev-2 run_script push
  [ "$status" -eq 0 ]
  excludes "$output$stderr" "s3cr3t"
}
