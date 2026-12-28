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

# Commande du conteneur, en expression régulière : sh -c 'umask 0000 && exec sh "$0"' <script>.
RUN_SH='sh -c umask 0000 && exec sh "[$]0" /domestik-ci/scripts'

image_of() {
  sed -n 's/^\(DOMESTIK_[A-Z_]*_IMAGE\)=\(.*\)/\1 \2/p' "$ROOT/images.env" | awk -v k="$1" '$1 == k { print $2 }'
}

@test "gh-run runs the component script in its image with the workspace mounted" {
  run_gh() { run --separate-stderr $SH "$SCRIPTS/gh-run.sh" "$@"; }
  INPUT_TAG=dev-1 run_gh push
  [ "$status" -eq 0 ]
  called "^docker run --rm "
  called " -v $WORK:/workspace -w /workspace "
  called " -v $ROOT:/domestik-ci:ro "
  called " --entrypoint  $(image_of DOMESTIK_CRANE_IMAGE | sed 's/[.]/[.]/g') $RUN_SH/push.sh$"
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

@test "gh-run gives no registry credentials to lint and test" {
  export DOMESTIK_REGISTRY_PASSWORD=s3cr3t DOMESTIK_REGISTRY_USER=robot DOMESTIK_IMAGE=r/p/i INPUT_SCRIPT=true
  touch "$WORK/go.mod"
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" test
  [ "$status" -eq 0 ]
  called " -e INPUT_SCRIPT "
  not_called " -e DOMESTIK_(REGISTRY|IMAGE)"
}

@test "gh-run gives registry credentials to a buildpack build only" {
  export DOMESTIK_REGISTRY_PASSWORD=s3cr3t DOMESTIK_REGISTRY=r DOMESTIK_IMAGE=r/p/i
  touch "$WORK/Dockerfile"
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" build
  [ "$status" -eq 0 ]
  called " -e DOMESTIK_IMAGE "
  not_called " -e DOMESTIK_REGISTRY"
  rm "$WORK/Dockerfile"; : >"$CALLS"
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" build
  [ "$status" -eq 0 ]
  called " -e DOMESTIK_REGISTRY_PASSWORD "
}

@test "gh-run makes the workspace writable for the Paketo user" {
  mkdir "$WORK/src" && chmod 755 "$WORK/src" "$WORK"
  touch "$WORK/src/app.js" && chmod 644 "$WORK/src/app.js"
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" build
  [ "$status" -eq 0 ]
  [ "$(ls -ld "$WORK/src" | cut -c1-10)" = drwxrwxrwx ]
  [ "$(ls -l "$WORK/src/app.js" | cut -c1-10)" = -rw-rw-rw- ]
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
  called " $(image_of DOMESTIK_PYTHON_IMAGE) $RUN_SH/test.sh$"
  : >"$CALLS"
  INPUT_IMAGE=python:3.13-slim run --separate-stderr $SH "$SCRIPTS/gh-run.sh" test
  called " python:3.13-slim $RUN_SH/test.sh$"
}

@test "gh-run picks kaniko with a Dockerfile and Paketo without" {
  touch "$WORK/Dockerfile"
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" build
  [ "$status" -eq 0 ]
  called " $(image_of DOMESTIK_KANIKO_IMAGE) $RUN_SH/build.sh$"
  rm "$WORK/Dockerfile"; : >"$CALLS"
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" build
  [ "$status" -eq 0 ]
  called " $(image_of DOMESTIK_CNB_IMAGE) $RUN_SH/build.sh$"
}

@test "gh-run fails when the component fails" {
  stub docker 4
  INPUT_TAG=dev-1 run --separate-stderr $SH "$SCRIPTS/gh-run.sh" push
  [ "$status" -ne 0 ]
}

@test "gh-run runs promote and deploy in the alpine image with every DOMESTIK_* variable" {
  export INPUT_ENV=dev DOMESTIK_REGISTRY_PASSWORD=s3cr3t DOMESTIK_CONFIG_TOKEN=t0k3n DOMESTIK_CONFIG_REPO=https://git.example.com/a/b.git DOMESTIK_IMAGE=r/p/i
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" promote
  [ "$status" -eq 0 ]
  called " $(image_of DOMESTIK_ALPINE_IMAGE) $RUN_SH/promote.sh$"
  called " -e DOMESTIK_REGISTRY_PASSWORD "
  : >"$CALLS"
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" deploy
  [ "$status" -eq 0 ]
  called " $(image_of DOMESTIK_ALPINE_IMAGE) $RUN_SH/deploy.sh$"
  called " -e INPUT_ENV "
  called " -e DOMESTIK_CONFIG_TOKEN "
  called " -e DOMESTIK_CONFIG_REPO "
  excludes "$(cat "$CALLS")" t0k3n
}

@test "gh-run passes DOMESTIK_COMPONENT to the container for deploy and promote" {
  export DOMESTIK_COMPONENT=web
  for c in deploy promote; do
    : >"$CALLS"
    run --separate-stderr $SH "$SCRIPTS/gh-run.sh" "$c"
    [ "$status" -eq 0 ]
    called " -e DOMESTIK_COMPONENT "
  done
}

@test "gh-run copies the digest output of promote to GITHUB_OUTPUT" {
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" promote
  [ "$status" -eq 0 ]
  [ "$(cat "$GITHUB_OUTPUT")" = "digest=sha256:abc" ]
}

@test "gh-run rejects an unknown component" {
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" frobnicate
  [ "$status" -eq 1 ]
  contains "$stderr" "frobnicate"
}

@test "gh-run gives changelog and release-tag the release token only" {
  export DOMESTIK_RELEASE_TOKEN=r3l DOMESTIK_PLATFORM=github DOMESTIK_REGISTRY_PASSWORD=s3cr3t DOMESTIK_CONFIG_TOKEN=t0k3n INPUT_MODE=simple
  for c in changelog release-tag; do
    : >"$CALLS"
    run --separate-stderr $SH "$SCRIPTS/gh-run.sh" "$c"
    [ "$status" -eq 0 ]
    called " $(image_of DOMESTIK_ALPINE_IMAGE) $RUN_SH/$c.sh$"
    called " -e DOMESTIK_RELEASE_TOKEN "
    called " -e DOMESTIK_PLATFORM "
    called " -e INPUT_MODE "
    not_called " -e DOMESTIK_(REGISTRY|CONFIG)"
    excludes "$(cat "$CALLS")" r3l
  done
}

@test "gh-run gives branch-rules no variable but its inputs" {
  export DOMESTIK_RELEASE_TOKEN=r3l DOMESTIK_REGISTRY_PASSWORD=s3cr3t INPUT_FLOW=gitflow
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" branch-rules
  [ "$status" -eq 0 ]
  called " $(image_of DOMESTIK_ALPINE_IMAGE) $RUN_SH/branch-rules.sh$"
  called " -e INPUT_FLOW "
  not_called " -e DOMESTIK_(RELEASE|REGISTRY)"
}

# B02 (décision 5) : jammy-base par défaut, jammy-full (seul builder Paketo avec PHP) pour un
# projet PHP (composer.json dans le répertoire de build).
@test "gh-run picks the Paketo base builder without composer.json, the full builder with it" {
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" build
  [ "$status" -eq 0 ]
  called " $(image_of DOMESTIK_CNB_IMAGE) $RUN_SH/build.sh$"
  contains "$(image_of DOMESTIK_CNB_IMAGE)" builder-jammy-base
  : >"$CALLS"
  echo '{}' >"$WORK/composer.json"
  export DOMESTIK_REGISTRY_PASSWORD=s3cr3t
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" build
  [ "$status" -eq 0 ]
  called " $(image_of DOMESTIK_CNB_PHP_IMAGE) $RUN_SH/build.sh$"
  contains "$(image_of DOMESTIK_CNB_PHP_IMAGE)" builder-jammy-full
  called " -e DOMESTIK_REGISTRY_PASSWORD "
  rm "$WORK/composer.json"; : >"$CALLS"
  mkdir "$WORK/app" && echo '{}' >"$WORK/app/composer.json"
  INPUT_CONTEXT=app run --separate-stderr $SH "$SCRIPTS/gh-run.sh" build
  [ "$status" -eq 0 ]
  called " $(image_of DOMESTIK_CNB_PHP_IMAGE) $RUN_SH/build.sh$"
}

# B10 : les variables BP_* du job configurent les buildpacks, sur GitHub comme sur GitLab.
@test "gh-run passes BP_* to a buildpack build only" {
  export BP_NODE_VERSION=22 BP_PHP_SERVER=nginx
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" build
  [ "$status" -eq 0 ]
  called " -e BP_NODE_VERSION "
  called " -e BP_PHP_SERVER "
  excludes "$(cat "$CALLS")" "BP_NODE_VERSION=22"
  : >"$CALLS"
  touch "$WORK/Dockerfile"
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" build
  [ "$status" -eq 0 ]
  not_called " -e BP_"
  rm "$WORK/Dockerfile"; : >"$CALLS"
  touch "$WORK/go.mod"
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" test
  [ "$status" -eq 0 ]
  not_called " -e BP_"
}

# DOM-113 : path, côté hôte (choix de l'image), avant tout démarrage de conteneur.
run_gh() {
  run --separate-stderr $SH "$SCRIPTS/gh-run.sh" "$@"
}

@test "gh-run detects the stack in path" {
  touch "$WORK/go.mod"
  mkdir -p "$WORK/apps/web" && touch "$WORK/apps/web/package.json"
  local c
  for c in lint test; do
    : >"$CALLS"
    INPUT_PATH=apps/web run_gh "$c"
    [ "$status" -eq 0 ]
    called " $(image_of DOMESTIK_NODE_IMAGE) $RUN_SH/$c.sh$"
    called " -e INPUT_PATH "
  done
}

@test "gh-run refuses a path outside the repository before anything else" {
  touch "$WORK/go.mod"
  mkdir "$BATS_TEST_TMPDIR/work-evil" && touch "$BATS_TEST_TMPDIR/work-evil/go.mod"
  ln -s ../work-evil "$WORK/out"
  local c p
  for c in lint test build; do
    for p in ../work-evil out /etc; do
      INPUT_PATH="$p" INPUT_IMAGE=alpine run_gh "$c"
      [ "$status" -eq 1 ] || { echo "$c accepted: $p" >&2; return 1; }
      contains "$stderr" "input path must stay inside the repository"
    done
    INPUT_PATH=apps/web run_gh "$c"
    [ "$status" -eq 1 ]
    contains "$stderr" "path not found: apps/web"
  done
  not_called '^docker'
}

@test "gh-run picks the build image from path" {
  mkdir -p "$WORK/apps/web"
  touch "$WORK/Dockerfile"
  echo '{}' >"$WORK/composer.json"
  # Dockerfile et composer.json de la racine ignorés.
  INPUT_PATH=apps/web run_gh build
  [ "$status" -eq 0 ]
  called " $(image_of DOMESTIK_CNB_IMAGE) $RUN_SH/build.sh$"
  : >"$CALLS"
  echo '{}' >"$WORK/apps/web/composer.json"
  INPUT_PATH=apps/web run_gh build
  called " $(image_of DOMESTIK_CNB_PHP_IMAGE) $RUN_SH/build.sh$"
  : >"$CALLS"
  touch "$WORK/apps/web/Dockerfile"
  INPUT_PATH=apps/web run_gh build
  called " $(image_of DOMESTIK_KANIKO_IMAGE) $RUN_SH/build.sh$"
}

@test "gh-run fails like build when the buildpacks would build another directory than path" {
  mkdir -p "$WORK/apps/web"
  INPUT_PATH=apps/web INPUT_CONTEXT=. run_gh build
  [ "$status" -eq 1 ]
  contains "$stderr" "strategy: buildpack"
  not_called '^docker'
}

@test "gh-run refuses a context or dockerfile outside the repository" {
  touch "$BATS_TEST_TMPDIR/Dockerfile"
  INPUT_DOCKERFILE=../Dockerfile run_gh build
  [ "$status" -eq 1 ]
  contains "$stderr" "input dockerfile must stay inside the repository"
  INPUT_CONTEXT=.. run_gh build
  [ "$status" -eq 1 ]
  contains "$stderr" "input context must stay inside the repository"
  not_called '^docker'
}

# Un chemin absolu désigne le montage du conteneur (/workspace), pas l'hôte du runner.
@test "gh-run reads an absolute /workspace path as a path of the repository" {
  mkdir -p "$WORK/docker" && touch "$WORK/docker/app.Dockerfile"
  INPUT_DOCKERFILE=/workspace/docker/app.Dockerfile INPUT_CONTEXT=/workspace run_gh build
  [ "$status" -eq 0 ]
  called " $(image_of DOMESTIK_KANIKO_IMAGE) $RUN_SH/build.sh$"
}

@test "gh-run fails like build when a named Dockerfile is missing" {
  mkdir -p "$WORK/apps/web"
  INPUT_PATH=apps/web INPUT_DOCKERFILE=docker/typo run_gh build
  [ "$status" -eq 1 ]
  contains "$stderr" "Dockerfile not found: docker/typo"
  INPUT_STRATEGY=dockerfile INPUT_DOCKERFILE=docker/typo run_gh build
  [ "$status" -eq 1 ]
  contains "$stderr" "Dockerfile not found: docker/typo"
  not_called '^docker'
  # Sans path, l'action unitaire garde le repli de v1.4.0.
  INPUT_DOCKERFILE=docker/typo run_gh build
  [ "$status" -eq 0 ]
  called " $(image_of DOMESTIK_CNB_IMAGE) $RUN_SH/build.sh$"
}
