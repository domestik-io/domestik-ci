#!/usr/bin/env bats
# Tests de scripts/gh-run.sh : lance un composant dans son image de job (docker run) sur un
# runner GitHub ou Forgejo. docker est un stub qui enregistre ses arguments.

load helpers/common

setup() {
  common_setup
  export GITHUB_WORKSPACE="$WORK" GITHUB_OUTPUT="$BATS_TEST_TMPDIR/github_output"
  : >"$GITHUB_OUTPUT"
  # Le stub docker simule le composant : il écrit une sortie si DOMESTIK_OUTPUT est passé.
  stub_script docker 'for a; do case "$a" in DOMESTIK_OUTPUT=*) f="${a#DOMESTIK_OUTPUT=}"; printf "digest=sha256:abc\n" >"'"$WORK"'/${f#/workspace/}";; esac; done'
}

image_of() {
  sed -n 's/^\(DOMESTIK_[A-Z]*_IMAGE\)=\(.*\)/\1 \2/p' "$ROOT/images.env" | awk -v k="$1" '$1 == k { print $2 }'
}

@test "gh-run runs the component script in its image with the workspace mounted" {
  run_gh() { run --separate-stderr $SH "$SCRIPTS/gh-run.sh" "$@"; }
  INPUT_TAG=dev-1 run_gh push
  [ "$status" -eq 0 ]
  called "^docker run --rm "
  called " -v $WORK:/workspace -w /workspace "
  called " -v $ROOT:/domestik-ci:ro "
  called " --entrypoint  $(image_of DOMESTIK_CRANE_IMAGE | sed 's/[.]/[.]/g') sh /domestik-ci/scripts/push.sh$"
}

@test "gh-run passes INPUT_* and DOMESTIK_* by name, never by value" {
  export INPUT_TAG=dev-1 DOMESTIK_REGISTRY_PASSWORD=s3cr3t DOMESTIK_IMAGE=r/p/i
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" push
  [ "$status" -eq 0 ]
  called " -e INPUT_TAG "
  called " -e DOMESTIK_REGISTRY_PASSWORD "
  called " -e DOMESTIK_IMAGE "
  excludes "$(cat "$CALLS")" s3cr3t
}

@test "gh-run copies the component outputs to GITHUB_OUTPUT" {
  INPUT_TAG=dev-1 run --separate-stderr $SH "$SCRIPTS/gh-run.sh" push
  [ "$status" -eq 0 ]
  [ "$(cat "$GITHUB_OUTPUT")" = "digest=sha256:abc" ]
  [ -z "$(ls -A "$WORK")" ]
}

@test "gh-run picks the stack image for test, or the image input" {
  touch "$WORK/requirements.txt"
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" test
  [ "$status" -eq 0 ]
  called " $(image_of DOMESTIK_PYTHON_IMAGE) sh /domestik-ci/scripts/test.sh$"
  : >"$CALLS"
  INPUT_IMAGE=python:3.13-slim run --separate-stderr $SH "$SCRIPTS/gh-run.sh" test
  called " python:3.13-slim sh /domestik-ci/scripts/test.sh$"
}

@test "gh-run picks kaniko with a Dockerfile and Paketo without" {
  touch "$WORK/Dockerfile"
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" build
  [ "$status" -eq 0 ]
  called " $(image_of DOMESTIK_KANIKO_IMAGE) sh /domestik-ci/scripts/build.sh$"
  rm "$WORK/Dockerfile"; : >"$CALLS"
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" build
  [ "$status" -eq 0 ]
  called " $(image_of DOMESTIK_CNB_IMAGE) sh /domestik-ci/scripts/build.sh$"
}

@test "gh-run fails when the component fails" {
  stub docker 4
  INPUT_TAG=dev-1 run --separate-stderr $SH "$SCRIPTS/gh-run.sh" push
  [ "$status" -ne 0 ]
}

@test "gh-run rejects an unknown component" {
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" deploy
  [ "$status" -eq 1 ]
  contains "$stderr" "deploy"
}
