#!/usr/bin/env bats
# Tests de scripts/build.sh : kaniko si un Dockerfile existe, sinon buildpacks (CNB).
# kaniko (executor) et lifecycle (creator) sont des stubs qui enregistrent leurs arguments.

load helpers/common

setup() {
  common_setup
  export DOMESTIK_IMAGE=harbor.example.com/acme-shop/shop
  export DOMESTIK_REGISTRY=harbor.example.com DOMESTIK_REGISTRY_USER='robot$acme-shop+push' DOMESTIK_REGISTRY_PASSWORD=s3cr3t
  # Hors de /tmp, que build.sh refuse : sur Linux, BATS_TEST_TMPDIR est sous /tmp.
  CNB_LAYERS_DIR="$BATS_TEST_DIRNAME/../.bats-layers/$BATS_SUITE_TEST_NUMBER"
  export CNB_LAYERS_DIR
  stub_script executor 'for a; do case "$a" in --tar-path=*) : >"${a#--tar-path=}";; esac; done'
  # creator écrit le rapport demandé (-report=…), comme lifecycle.
  stub_script creator 'for a; do case "$a" in -report=*) printf "[image]\n  tags = []\n  digest = \"sha256:%s\"\n" "$(printf "%064d" 7)" >"${a#-report=}";; esac; done'
}

teardown() {
  rm -rf "$CNB_LAYERS_DIR"
}

@test "build auto picks dockerfile when present" {
  touch Dockerfile
  run_script build
  [ "$status" -eq 0 ]
  called "^executor .*--no-push"
  called "^executor .*--tar-path=$WORK/image.tar"
  called "^executor .*--context=dir://$WORK( |$)"
  called "^executor .*--dockerfile=$WORK/Dockerfile( |$)"
  called "^executor .*--destination=$DOMESTIK_IMAGE:build( |$)"
  not_called '^creator'
  [ -f image.tar ]
  [ ! -e image.ref ]
}

@test "build auto picks buildpack without dockerfile" {
  touch package.json
  INPUT_BUILD_ID=42 run_script build
  [ "$status" -eq 0 ]
  called "^creator .*-app=$WORK( |$)"
  called "^creator .* $DOMESTIK_IMAGE:build-42$"
  not_called '^executor'
  [ "$(cat image.ref)" = "$DOMESTIK_IMAGE@sha256:$(printf '%064d' 7)" ]
  [ ! -e image.tar ]
}

@test "build buildpack never prints the registry password" {
  INPUT_BUILD_ID=42 run_script build
  [ "$status" -eq 0 ]
  excludes "$output$stderr$(cat "$CALLS")" "s3cr3t"
}

@test "build buildpack requires a build id" {
  run_script build
  [ "$status" -eq 1 ]
  contains "$stderr" "build_id"
}

@test "build honours context, dockerfile and strategy inputs" {
  mkdir -p app docker && touch docker/app.Dockerfile
  INPUT_CONTEXT=app INPUT_DOCKERFILE=docker/app.Dockerfile INPUT_STRATEGY=dockerfile run_script build
  [ "$status" -eq 0 ]
  called "^executor .*--context=dir://$WORK/app( |$)"
  called "^executor .*--dockerfile=$WORK/docker/app.Dockerfile( |$)"
}

@test "build strategy buildpack ignores an existing Dockerfile" {
  touch Dockerfile
  INPUT_STRATEGY=buildpack INPUT_BUILD_ID=7 run_script build
  [ "$status" -eq 0 ]
  called '^creator'
  not_called '^executor'
}

@test "build strategy dockerfile fails without a Dockerfile" {
  INPUT_STRATEGY=dockerfile run_script build
  [ "$status" -eq 1 ]
  contains "$stderr" "Dockerfile"
}

@test "build replaces a stale output of the other strategy" {
  touch Dockerfile image.ref
  run_script build
  [ "$status" -eq 0 ]
  [ ! -e image.ref ]
}

@test "build rejects an unknown strategy" {
  INPUT_STRATEGY=docker run_script build
  [ "$status" -eq 1 ]
  contains "$stderr" "docker"
}

@test "build accepts an absolute dockerfile path" {
  mkdir -p docker && touch docker/app.Dockerfile
  INPUT_DOCKERFILE="$WORK/docker/app.Dockerfile" INPUT_STRATEGY=dockerfile run_script build
  [ "$status" -eq 0 ]
  called "^executor .*--dockerfile=$WORK/docker/app.Dockerfile( |$)"
}

@test "build kaniko labels the image with the commit revision" {
  touch Dockerfile
  INPUT_REVISION=0123456789abcdef0123456789abcdef01234567 run_script build
  [ "$status" -eq 0 ]
  called "^executor .*--label=org.opencontainers.image.revision=0123456789abcdef0123456789abcdef01234567( |$)"
}

@test "build buildpack passes the revision to Paketo through the platform env" {
  stub_script creator 'for a; do case "$a" in
    -platform=*) printf "BP_OCI_REVISION=%s\n" "$(cat "${a#-platform=}/env/BP_OCI_REVISION")" >>"$CALLS";;
    -report=*) printf "[image]\n  digest = \"sha256:%s\"\n" "$(printf "%064d" 7)" >"${a#-report=}";;
  esac; done'
  INPUT_BUILD_ID=42 INPUT_REVISION=cafe0123 run_script build
  [ "$status" -eq 0 ]
  called "^BP_OCI_REVISION=cafe0123$"
}

@test "build buildpack passes the BP_ variables of the job to Paketo" {
  stub_script creator 'for a; do case "$a" in
    -platform=*) for f in "${a#-platform=}"/env/*; do printf "%s=%s\n" "${f##*/}" "$(cat "$f")" >>"$CALLS"; done;;
    -report=*) printf "[image]\n  digest = \"sha256:%s\"\n" "$(printf "%064d" 7)" >"${a#-report=}";;
  esac; done'
  BP_NODE_VERSION=22 BP_PHP_SERVER=nginx NOT_BP=x INPUT_BUILD_ID=42 run_script build
  [ "$status" -eq 0 ]
  called "^BP_NODE_VERSION=22$"
  called "^BP_PHP_SERVER=nginx$"
  not_called "^NOT_BP="
}

@test "build buildpack serves public/ for a PHP project, unless BP_PHP_WEB_DIR is set" {
  stub_script creator 'for a; do case "$a" in
    -platform=*) for f in "${a#-platform=}"/env/*; do printf "%s=%s\n" "${f##*/}" "$(cat "$f")" >>"$CALLS"; done;;
    -report=*) printf "[image]\n  digest = \"sha256:%s\"\n" "$(printf "%064d" 7)" >"${a#-report=}";;
  esac; done'
  echo '{}' >composer.json
  mkdir public && echo '<?php' >public/index.php
  INPUT_BUILD_ID=42 run_script build
  [ "$status" -eq 0 ]
  called "^BP_PHP_WEB_DIR=public$"
  : >"$CALLS"
  BP_PHP_WEB_DIR=web INPUT_BUILD_ID=42 run_script build
  [ "$status" -eq 0 ]
  called "^BP_PHP_WEB_DIR=web$"
  not_called "^BP_PHP_WEB_DIR=public$"
}

@test "build buildpack leaves the web directory alone without composer.json" {
  stub_script creator 'for a; do case "$a" in
    -platform=*) for f in "${a#-platform=}"/env/*; do printf "%s=%s\n" "${f##*/}" "$(cat "$f")" >>"$CALLS"; done;;
    -report=*) printf "[image]\n  digest = \"sha256:%s\"\n" "$(printf "%064d" 7)" >"${a#-report=}";;
  esac; done'
  mkdir public && echo '<?php' >public/index.php
  INPUT_BUILD_ID=42 run_script build
  [ "$status" -eq 0 ]
  not_called "^BP_PHP_WEB_DIR="
}

@test "build buildpack keeps the layers out of /tmp, masked at run time" {
  INPUT_BUILD_ID=42 run_script build
  [ "$status" -eq 0 ]
  called "^creator .*-layers=$CNB_LAYERS_DIR( |$)"
  CNB_LAYERS_DIR=/tmp/layers INPUT_BUILD_ID=42 run_script build
  [ "$status" -eq 1 ]
  contains "$stderr" '/tmp'
  not_called '^creator .*-layers=/tmp/layers'
}

@test "build without revision warns that promote cannot check the code" {
  touch Dockerfile
  run_script build
  [ "$status" -eq 0 ]
  not_called "--label="
  contains "$stderr" 'promote'
}

@test "build rejects an invalid revision" {
  touch Dockerfile
  INPUT_REVISION='abc;rm' run_script build
  [ "$status" -eq 1 ]
  contains "$stderr" 'revision'
}

# Paketo ne lance un script npm que s'il est nommé dans BP_NODE_RUN_SCRIPTS : sans lui, `next
# build` (gabarit nextjs) ne tourne pas au build buildpacks.
platform_env_creator() {
  stub_script creator 'for a; do case "$a" in
    -platform=*) for f in "${a#-platform=}"/env/*; do [ -f "$f" ] && printf "%s=%s\n" "${f##*/}" "$(cat "$f")" >>"$CALLS"; done;;
    -report=*) printf "[image]\n  digest = \"sha256:%s\"\n" "$(printf "%064d" 7)" >"${a#-report=}";;
  esac; done'
}

@test "build buildpack runs the build script of package.json, unless BP_NODE_RUN_SCRIPTS is set" {
  platform_env_creator
  printf '{\n  "name": "web",\n  "scripts": {\n    "dev": "next dev",\n    "build": "next build"\n  }\n}\n' >package.json
  INPUT_BUILD_ID=42 run_script build
  [ "$status" -eq 0 ]
  called "^BP_NODE_RUN_SCRIPTS=build$"
  contains "$stderr" "BP_NODE_RUN_SCRIPTS"
  : >"$CALLS"
  BP_NODE_RUN_SCRIPTS=compile INPUT_BUILD_ID=42 run_script build
  [ "$status" -eq 0 ]
  called "^BP_NODE_RUN_SCRIPTS=compile$"
  not_called "^BP_NODE_RUN_SCRIPTS=build$"
}

@test "build buildpack runs no npm script without a build script, nor for a PHP project" {
  platform_env_creator
  printf '{"name": "api", "scripts": {"start": "node index.js"}, "dependencies": {"buildx": "1"}}\n' >package.json
  INPUT_BUILD_ID=42 run_script build
  [ "$status" -eq 0 ]
  not_called "^BP_NODE_RUN_SCRIPTS="
  printf '{"scripts": {"build": "vite build"}}\n' >package.json
  echo '{}' >composer.json
  INPUT_BUILD_ID=42 run_script build
  [ "$status" -eq 0 ]
  not_called "^BP_NODE_RUN_SCRIPTS="
}

# Lecture de package.json sans jq (absent des builders Paketo) : accolades et guillemets dans les
# valeurs, build ailleurs qu'en scripts.
@test "build buildpack finds the build script among scripts with braces, quotes and nesting" {
  platform_env_creator
  printf '{\n  "name": "web",\n  "config": {"build": "not a script"},\n  "scripts": {\n    "lint": "eslint \\"{src,test}/**\\" --ext .ts",\n    "x": "echo \\\\\\"}\\"",\n    "build": "next build"\n  }\n}\n' >package.json
  INPUT_BUILD_ID=42 run_script build
  [ "$status" -eq 0 ]
  called "^BP_NODE_RUN_SCRIPTS=build$"
  : >"$CALLS"
  printf '{"config": {"scripts": {"build": "x"}}, "scripts": {"lint": "a {b} c"}, "build": "y"}\n' >package.json
  INPUT_BUILD_ID=42 run_script build
  [ "$status" -eq 0 ]
  not_called "^BP_NODE_RUN_SCRIPTS="
}
