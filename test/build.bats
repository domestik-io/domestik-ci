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

# DOM-113 : path, context et dockerfile.
web_dockerfile() {
  mkdir -p apps/web && touch apps/web/Dockerfile
}

@test "build defaults context and dockerfile to path" {
  web_dockerfile
  touch Dockerfile
  INPUT_PATH=apps/web run_script build
  [ "$status" -eq 0 ]
  called "^executor .*--context=dir://$WORK/apps/web( |$)"
  called "^executor .*--dockerfile=$WORK/apps/web/Dockerfile( |$)"
}

@test "build takes context and dockerfile over path" {
  mkdir -p apps/web && touch Dockerfile
  INPUT_PATH=apps/web INPUT_CONTEXT=. INPUT_DOCKERFILE=Dockerfile run_script build
  [ "$status" -eq 0 ]
  called "^executor .*--context=dir://$WORK( |$)"
  called "^executor .*--dockerfile=$WORK/Dockerfile( |$)"
}

@test "build without a Dockerfile runs the buildpacks in path" {
  mkdir -p apps/web && touch Dockerfile
  INPUT_PATH=apps/web INPUT_BUILD_ID=1 run_script build
  [ "$status" -eq 0 ]
  called "^creator .*-app=$WORK/apps/web( |$)"
  not_called '^executor'
}

@test "build refuses an invalid or missing path" {
  touch Dockerfile
  local p
  for p in ../x /etc ./apps apps/ a/../b 'a b'; do
    INPUT_PATH="$p" run_script build
    [ "$status" -eq 1 ] || { echo "accepted: $p" >&2; return 1; }
    contains "$stderr" "input path must stay inside the repository"
  done
  INPUT_PATH=apps/web run_script build
  [ "$status" -eq 1 ]
  contains "$stderr" "path not found: apps/web"
  not_called '^(executor|creator)'
}

@test "build refuses a context or dockerfile outside the repository" {
  mkdir -p app "$BATS_TEST_TMPDIR/work-evil" && touch Dockerfile "$BATS_TEST_TMPDIR/work-evil/Dockerfile" "$BATS_TEST_TMPDIR/Dockerfile"
  local v
  for v in .. ../work-evil app/../.. app/.. "$BATS_TEST_TMPDIR/work-evil" /etc; do
    INPUT_CONTEXT="$v" INPUT_BUILD_ID=1 run_script build
    [ "$status" -eq 1 ] || { echo "context accepted: $v" >&2; return 1; }
    contains "$stderr" "input context must stay inside the repository"
  done
  for v in ../Dockerfile ../work-evil/Dockerfile app/../Dockerfile "$BATS_TEST_TMPDIR/work-evil/Dockerfile" /etc/nothing; do
    INPUT_DOCKERFILE="$v" INPUT_BUILD_ID=1 run_script build
    [ "$status" -eq 1 ] || { echo "dockerfile accepted: $v" >&2; return 1; }
    contains "$stderr" "input dockerfile must stay inside the repository"
  done
  not_called '^(executor|creator)'
}

@test "build keeps accepting the older forms of context and dockerfile inside the repository" {
  mkdir -p app && touch app/Dockerfile
  local c
  for c in ./app app/ "$WORK/app"; do
    INPUT_CONTEXT="$c" INPUT_DOCKERFILE=./app/Dockerfile run_script build
    [ "$status" -eq 0 ] || { echo "refused: $c $stderr" >&2; return 1; }
  done
}

@test "build refuses a context or dockerfile whose symlink leads outside the repository" {
  mkdir -p "$BATS_TEST_TMPDIR/work-evil" docker && touch "$BATS_TEST_TMPDIR/work-evil/Dockerfile" Dockerfile
  ln -s "$BATS_TEST_TMPDIR/work-evil" ctx
  ln -s ../../work-evil/Dockerfile docker/relative
  ln -s "$BATS_TEST_TMPDIR/work-evil/Dockerfile" docker/absolute
  ln -s absolute docker/chain
  ln -s "$BATS_TEST_TMPDIR/work-evil" dir
  local v
  INPUT_CONTEXT=ctx INPUT_BUILD_ID=1 run_script build
  [ "$status" -eq 1 ]
  contains "$stderr" "input context must stay inside the repository"
  for v in docker/relative docker/absolute docker/chain dir/Dockerfile; do
    INPUT_DOCKERFILE="$v" run_script build
    [ "$status" -eq 1 ] || { echo "accepted: $v" >&2; return 1; }
    contains "$stderr" "input dockerfile must stay inside the repository"
  done
  # Le Dockerfile par défaut, sous path, est contrôlé comme un autre.
  mkdir -p apps/web && ln -s ../../../work-evil/Dockerfile apps/web/Dockerfile
  INPUT_PATH=apps/web run_script build
  [ "$status" -eq 1 ]
  contains "$stderr" "input dockerfile must stay inside the repository"
  not_called '^(executor|creator)'
}

@test "build follows symlinks that stay inside the repository" {
  mkdir -p real docker && touch real/Dockerfile
  ln -s real app
  ln -s ../real/Dockerfile docker/link
  ln -s link docker/chain
  INPUT_CONTEXT=app INPUT_DOCKERFILE=docker/chain run_script build
  [ "$status" -eq 0 ]
  called "^executor .*--context=dir://$WORK/real( |$)"
  called "^executor .*--dockerfile=$WORK/docker/chain( |$)"
}

@test "build accepts a path that starts with a dash" {
  mkdir -- -x - && touch -- -x/Dockerfile -/Dockerfile
  local p
  for p in -x -; do
    : >"$CALLS"
    OLDPWD=/ INPUT_PATH="$p" run_script build
    [ "$status" -eq 0 ]
    called "^executor .*--context=dir://$WORK/$p( |$)"
  done
}

@test "build auto refuses to build another directory than path with the buildpacks" {
  mkdir -p apps/web
  INPUT_PATH=apps/web INPUT_CONTEXT=. INPUT_BUILD_ID=1 run_script build
  [ "$status" -eq 1 ]
  contains "$stderr" "apps/web/Dockerfile"
  contains "$stderr" "dockerfile"
  contains "$stderr" "context"
  contains "$stderr" "strategy: buildpack"
  # Un Dockerfile nommé et absent : c'est ce message-là.
  INPUT_PATH=apps/web INPUT_CONTEXT=. INPUT_DOCKERFILE=missing INPUT_BUILD_ID=1 run_script build
  [ "$status" -eq 1 ]
  contains "$stderr" "Dockerfile not found: missing"
  not_called '^(executor|creator)'
}

@test "build auto ways out: strategy buildpack, no context, or a context that is path" {
  mkdir -p apps/web && ln -s apps/web link
  INPUT_PATH=apps/web INPUT_CONTEXT=. INPUT_STRATEGY=buildpack INPUT_BUILD_ID=1 run_script build
  [ "$status" -eq 0 ]
  called "^creator .*-app=$WORK( |$)"
  local c
  for c in "" apps/web/ ./apps/web link; do
    : >"$CALLS"
    INPUT_PATH=apps/web INPUT_CONTEXT="$c" INPUT_BUILD_ID=1 run_script build
    [ "$status" -eq 0 ] || { echo "refused: $c $stderr" >&2; return 1; }
    called "^creator .*-app=$WORK/apps/web( |$)"
  done
  # Sans path, context seul garde le comportement de v1.4.0.
  : >"$CALLS"
  INPUT_CONTEXT=apps/web INPUT_BUILD_ID=1 run_script build
  [ "$status" -eq 0 ]
  called "^creator .*-app=$WORK/apps/web( |$)"
}

@test "build writes image.tar and image.ref at the root of the repository" {
  web_dockerfile
  INPUT_PATH=apps/web INPUT_CONTEXT=apps/web run_script build
  [ "$status" -eq 0 ]
  [ -f "$WORK/image.tar" ]
  [ ! -e apps/web/image.tar ]
  INPUT_PATH=apps/web INPUT_CONTEXT=. INPUT_STRATEGY=buildpack INPUT_BUILD_ID=1 run_script build
  [ "$status" -eq 0 ]
  [ -f "$WORK/image.ref" ]
  [ ! -e apps/web/image.ref ]
}

# GitLab : les entrées du flow arrivent en DOMESTIK_INPUT_*, les variables du client en INPUT_*.
@test "build takes the flow inputs from DOMESTIK_INPUT_*" {
  web_dockerfile
  touch Dockerfile
  DOMESTIK_INPUT_PATH=apps/web DOMESTIK_INPUT_CONTEXT=. DOMESTIK_INPUT_DOCKERFILE=Dockerfile DOMESTIK_INPUT_STRATEGY=auto run_script build
  [ "$status" -eq 0 ]
  called "^executor .*--context=dir://$WORK( |$)"
  called "^executor .*--dockerfile=$WORK/Dockerfile( |$)"
  DOMESTIK_INPUT_STRATEGY=buildpack DOMESTIK_INPUT_PATH=apps/web INPUT_BUILD_ID=1 run_script build
  [ "$status" -eq 0 ]
  called "^creator .*-app=$WORK/apps/web( |$)"
}

@test "build lets a client INPUT_ variable win over the flow input" {
  mkdir -p app front && touch app/Dockerfile.prod
  INPUT_CONTEXT=app INPUT_DOCKERFILE=app/Dockerfile.prod INPUT_STRATEGY=dockerfile \
    DOMESTIK_INPUT_CONTEXT=front DOMESTIK_INPUT_DOCKERFILE=front/none DOMESTIK_INPUT_STRATEGY=buildpack run_script build
  [ "$status" -eq 0 ]
  called "^executor .*--context=dir://$WORK/app( |$)"
  called "^executor .*--dockerfile=$WORK/app/Dockerfile.prod( |$)"
  not_called '^creator'
  # Une variable du client vide laisse la main à l'entrée du flow.
  : >"$CALLS"
  touch front/Dockerfile
  INPUT_CONTEXT='' DOMESTIK_INPUT_CONTEXT=front DOMESTIK_INPUT_DOCKERFILE=front/Dockerfile run_script build
  [ "$status" -eq 0 ]
  called "^executor .*--context=dir://$WORK/front( |$)"
}

@test "build ignores INPUT_PATH when DOMESTIK_INPUT_PATH is set, even empty" {
  touch Dockerfile
  local v
  for v in "" .; do
    : >"$CALLS"
    INPUT_PATH=../elsewhere DOMESTIK_INPUT_PATH="$v" run_script build
    [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
    called "^executor .*--context=dir://$WORK( |$)"
  done
}

# Un Dockerfile nommé et absent (faute de frappe) ne doit pas donner une autre image en silence.
@test "build fails when a named Dockerfile is missing" {
  touch Dockerfile
  mkdir -p apps/web && touch apps/web/Dockerfile
  # Entrée d'un flow GitLab, sans path puis avec.
  DOMESTIK_INPUT_DOCKERFILE=docker/typo INPUT_BUILD_ID=1 run_script build
  [ "$status" -eq 1 ]
  contains "$stderr" "Dockerfile not found: docker/typo"
  contains "$stderr" "remove the dockerfile input to use the buildpacks"
  DOMESTIK_INPUT_PATH=apps/web DOMESTIK_INPUT_DOCKERFILE=docker/typo INPUT_BUILD_ID=1 run_script build
  [ "$status" -eq 1 ]
  contains "$stderr" "Dockerfile not found: docker/typo"
  # Composant unitaire ou action avec path.
  INPUT_PATH=apps/web INPUT_DOCKERFILE=docker/typo INPUT_BUILD_ID=1 run_script build
  [ "$status" -eq 1 ]
  contains "$stderr" "Dockerfile not found: docker/typo"
  not_called '^(executor|creator)'
}

@test "build keeps the buildpack fallback of v1.4.0 for INPUT_DOCKERFILE alone, or nothing" {
  INPUT_DOCKERFILE=docker/typo INPUT_BUILD_ID=1 run_script build
  [ "$status" -eq 0 ]
  called '^creator'
  : >"$CALLS"
  DOMESTIK_INPUT_PATH= DOMESTIK_INPUT_DOCKERFILE= DOMESTIK_INPUT_STRATEGY=auto INPUT_BUILD_ID=1 run_script build
  [ "$status" -eq 0 ]
  called '^creator'
  : >"$CALLS"
  # La stratégie buildpack ne lit pas le Dockerfile.
  DOMESTIK_INPUT_DOCKERFILE=docker/typo DOMESTIK_INPUT_STRATEGY=buildpack INPUT_BUILD_ID=1 run_script build
  [ "$status" -eq 0 ]
  called '^creator'
}
