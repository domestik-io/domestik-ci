#!/usr/bin/env bats
# Tests de scripts/deploy.sh : le repo de config est un dépôt git nu local.
# Focus de revue n°4 : deux pipelines qui commitent image.yaml en même temps ne perdent aucun commit.

load helpers/common

DIGEST="sha256:$(printf '%064d' 1)"

setup_file() {
  start_registry
}

teardown_file() {
  stop_registry
}

setup() {
  common_setup
  command -v yq >/dev/null || skip "yq absent"
  git_identity
  REAL_GIT="$(command -v git)"
  export DOMESTIK_IMAGE="$REG/acme-shop/shop"
  export DOMESTIK_CONFIG_REPO="file://$BATS_TEST_TMPDIR/config.git" DOMESTIK_CONFIG_TOKEN=t0k3n
  # Repo de config initial, comme l'écrit l'opérateur : envs dev et prod, pas de staging.
  SEED="$BATS_TEST_TMPDIR/seed"
  git init -q "$SEED"
  mkdir -p "$SEED/envs/dev" "$SEED/envs/prod"
  printf '# Image déployée, écrite par la CI.\nimage:\n  repository: %s\n  tag: dev-00000000\n' "$DOMESTIK_IMAGE" >"$SEED/envs/dev/image.yaml"
  printf 'replicaCount: 2 # réglage du client\nenv:\n  - {name: A, value: "1"}\n' >"$SEED/envs/dev/values.override.yaml"
  printf 'resources: {}\n' >"$SEED/envs/prod/values.domestik.yaml"
  git -C "$SEED" add . && git -C "$SEED" commit -qm init
  git clone -q --bare "$SEED" "$BATS_TEST_TMPDIR/config.git"
  export INPUT_ENV=dev INPUT_TAG=dev-1234abcd INPUT_DIGEST="$DIGEST"
}

# make_image TAG [REVISION] : image du registre local, avec le label de révision s'il est donné ;
# affiche son digest.
make_image() {
  printf '%s\n' "$1" >"$BATS_TEST_TMPDIR/layer.txt"
  tar -C "$BATS_TEST_TMPDIR" -cf "$BATS_TEST_TMPDIR/layer.tar" layer.txt
  crane append -f "$BATS_TEST_TMPDIR/layer.tar" -t "$DOMESTIK_IMAGE:$1-base" >/dev/null 2>&1
  crane mutate --label "org.opencontainers.image.revision=${2:-none}" -t "$DOMESTIK_IMAGE:$1" "$DOMESTIK_IMAGE:$1-base" >/dev/null 2>&1
  if [ -z "${2:-}" ]; then crane mutate --label x=y -t "$DOMESTIK_IMAGE:$1" "$DOMESTIK_IMAGE:$1-base" >/dev/null 2>&1; fi
  crane digest "$DOMESTIK_IMAGE:$1"
}

# set_deployed DIGEST : image.yaml de dev du repo de config désigne cette image (commit d'un autre pipeline).
set_deployed() {
  git clone -q "$BATS_TEST_TMPDIR/config.git" "$BATS_TEST_TMPDIR/setdep"
  DR="$DOMESTIK_IMAGE" DG="$1" yq -i '.image.repository = strenv(DR) | .image.digest = strenv(DG) | .image.tag = "deployed"' "$BATS_TEST_TMPDIR/setdep/envs/dev/image.yaml"
  git -C "$BATS_TEST_TMPDIR/setdep" commit -qam 'chore(dev): deploy deployed'
  git -C "$BATS_TEST_TMPDIR/setdep" push -q origin HEAD
}

# Dépôt de l'application (répertoire courant) : OLD puis NEW, son descendant ; images étiquetées.
app_history() {
  git init -q .
  echo 1 >f && git add f && git commit -qm old && OLD=$(git rev-parse HEAD)
  echo 2 >f && git commit -qam new && NEW=$(git rev-parse HEAD)
  OLD_IMG=$(make_image old "$OLD")
  NEW_IMG=$(make_image new "$NEW")
}

# config_file CHEMIN : contenu de CHEMIN sur la branche par défaut du repo de config.
config_file() {
  git --git-dir="$BATS_TEST_TMPDIR/config.git" show "HEAD:$1"
}

commits() {
  git --git-dir="$BATS_TEST_TMPDIR/config.git" log --format=%s
}

@test "deploy writes repository tag and digest" {
  run_script deploy
  [ "$status" -eq 0 ]
  config_file envs/dev/image.yaml >"$BATS_TEST_TMPDIR/image.yaml"
  [ "$(yq .image.repository "$BATS_TEST_TMPDIR/image.yaml")" = "$DOMESTIK_IMAGE" ]
  [ "$(yq .image.tag "$BATS_TEST_TMPDIR/image.yaml")" = dev-1234abcd ]
  [ "$(yq .image.digest "$BATS_TEST_TMPDIR/image.yaml")" = "$DIGEST" ]
  # Le commentaire d'en-tête de l'opérateur est conservé.
  grep -q '^# Image déployée' "$BATS_TEST_TMPDIR/image.yaml"
  [ "$(commits | head -n 1)" = "chore(dev): deploy dev-1234abcd" ]
}

@test "deploy creates image.yaml when the env folder has none" {
  INPUT_ENV=prod INPUT_TAG=1.0.0 run_script deploy
  [ "$status" -eq 0 ]
  [ "$(config_file envs/prod/image.yaml | yq .image.tag)" = 1.0.0 ]
  [ "$(config_file envs/prod/image.yaml | yq .image.digest)" = "$DIGEST" ]
}

@test "deploy retries on non-fast-forward" {
  # Le premier push du script est précédé d'un commit concurrent (autre pipeline) sur la même branche.
  OTHER="$BATS_TEST_TMPDIR/other"
  "$REAL_GIT" clone -q "$BATS_TEST_TMPDIR/config.git" "$OTHER"
  stub_script git "case \" \$* \" in
  *' push '*) if [ ! -f '$BATS_TEST_TMPDIR/raced' ]; then
      touch '$BATS_TEST_TMPDIR/raced'
      printf 'prod\n' >>'$OTHER/envs/prod/values.domestik.yaml'
      '$REAL_GIT' -C '$OTHER' commit -qam 'chore(prod): concurrent' && '$REAL_GIT' -C '$OTHER' push -q origin HEAD
    fi ;;
esac
exec '$REAL_GIT' \"\$@\""
  run_script deploy
  [ "$status" -eq 0 ]
  [ -f "$BATS_TEST_TMPDIR/raced" ]
  commits >"$BATS_TEST_TMPDIR/log"
  grep -qx 'chore(prod): concurrent' "$BATS_TEST_TMPDIR/log"
  grep -qx 'chore(dev): deploy dev-1234abcd' "$BATS_TEST_TMPDIR/log"
  [ "$(config_file envs/dev/image.yaml | yq .image.tag)" = dev-1234abcd ]
  [ "$(grep -c 'push' "$CALLS")" -eq 2 ]
}

@test "deploy gives up after 10 rejected pushes" {
  stub_script git "case \" \$* \" in
  *' push '*) echo ' ! [rejected]        HEAD -> main (fetch first)' >&2; exit 1 ;;
esac
exec '$REAL_GIT' \"\$@\""
  DOMESTIK_DEPLOY_RETRY_DELAY=0 run_script deploy
  [ "$status" -eq 1 ]
  [ "$(grep -c 'push' "$CALLS")" -eq 10 ]
  contains "$stderr" "fetch first"
  [ "$(commits | head -n 1)" = init ]
}

@test "deploy does not retry a server-side refusal (hook, protected branch)" {
  stub_script git "case \" \$* \" in
  *' push '*) echo ' ! [remote rejected] main -> main (pre-receive hook declined)' >&2; exit 1 ;;
esac
exec '$REAL_GIT' \"\$@\""
  run_script deploy
  [ "$status" -eq 1 ]
  [ "$(grep -c 'push' "$CALLS")" -eq 1 ]
  contains "$stderr" "pre-receive hook declined"
}

@test "deploy does not retry a push refused for another reason" {
  stub_script git "case \" \$* \" in
  *' push '*) echo 'remote: HTTP Basic: Access denied' >&2; exit 1 ;;
esac
exec '$REAL_GIT' \"\$@\""
  run_script deploy
  [ "$status" -eq 1 ]
  [ "$(grep -c 'push' "$CALLS")" -eq 1 ]
}

@test "deploy never touches other files" {
  before=$(config_file envs/dev/values.override.yaml | shasum)
  run_script deploy
  [ "$status" -eq 0 ]
  [ "$(config_file envs/dev/values.override.yaml | shasum)" = "$before" ]
  changed=$(git --git-dir="$BATS_TEST_TMPDIR/config.git" diff --name-only HEAD~1 HEAD)
  [ "$changed" = envs/dev/image.yaml ]
}

@test "deploy is a no-op when env folder is absent" {
  INPUT_ENV=staging run_script deploy
  [ "$status" -eq 0 ]
  contains "$stderr" 'staging'
  [ "$(commits | wc -l | tr -d ' ')" -eq 1 ]
}

@test "deploy is a no-op when the image is already deployed" {
  run_script deploy
  [ "$status" -eq 0 ]
  run_script deploy
  [ "$status" -eq 0 ]
  [ "$(commits | wc -l | tr -d ' ')" -eq 2 ]
}

@test "deploy uses DOMESTIK_DIGEST by default" {
  unset INPUT_DIGEST
  DOMESTIK_DIGEST="sha256:$(printf '%064d' 2)" run_script deploy
  [ "$status" -eq 0 ]
  [ "$(config_file envs/dev/image.yaml | yq .image.digest)" = "sha256:$(printf '%064d' 2)" ]
}

@test "deploy uses DOMESTIK_TAG as the default tag" {
  unset INPUT_TAG
  DOMESTIK_TAG=1.4.0 run_script deploy
  [ "$status" -eq 0 ]
  [ "$(config_file envs/dev/image.yaml | yq .image.tag)" = 1.4.0 ]
}

@test "deploy rejects an invalid env, tag or digest" {
  INPUT_ENV='../x' run_script deploy
  [ "$status" -eq 1 ]
  INPUT_TAG='bad tag' run_script deploy
  [ "$status" -eq 1 ]
  INPUT_DIGEST=sha256:abc run_script deploy
  [ "$status" -eq 1 ]
  [ "$(commits | wc -l | tr -d ' ')" -eq 1 ]
}

@test "deploy never prints the config token" {
  run_script deploy
  [ "$status" -eq 0 ]
  excludes "$output$stderr$(cat "$CALLS")" 't0k3n'
}

@test "deploy skips older revision" {
  app_history
  set_deployed "$NEW_IMG"
  INPUT_TAG=old INPUT_DIGEST="$OLD_IMG" run_script deploy
  [ "$status" -eq 0 ]
  contains "$stderr" "is newer than"
  contains "$stderr" "nothing to deploy"
  [ "$(config_file envs/dev/image.yaml | yq .image.digest)" = "$NEW_IMG" ]
  [ "$(commits | head -n 1)" = "chore(dev): deploy deployed" ]
}

@test "deploy deploys a newer revision" {
  app_history
  set_deployed "$OLD_IMG"
  INPUT_TAG=new INPUT_DIGEST="$NEW_IMG" run_script deploy
  [ "$status" -eq 0 ]
  [ "$(config_file envs/dev/image.yaml | yq .image.digest)" = "$NEW_IMG" ]
}

@test "deploy deploys the same revision" {
  app_history
  set_deployed "$NEW_IMG"
  INPUT_TAG=new2 INPUT_DIGEST="$(make_image new2 "$NEW")" run_script deploy
  [ "$status" -eq 0 ]
  [ "$(config_file envs/dev/image.yaml | yq .image.tag)" = new2 ]
}

@test "deploy warns and deploys when the deployed image has no revision label" {
  app_history
  set_deployed "$(make_image nolabel)"
  INPUT_TAG=old INPUT_DIGEST="$OLD_IMG" run_script deploy
  [ "$status" -eq 0 ]
  contains "$stderr" "warning"
  [ "$(config_file envs/dev/image.yaml | yq .image.digest)" = "$OLD_IMG" ]
}

@test "deploy warns and deploys when the deployed revision is unknown to the history" {
  app_history
  set_deployed "$(make_image foreign aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa)"
  INPUT_TAG=old INPUT_DIGEST="$OLD_IMG" run_script deploy
  [ "$status" -eq 0 ]
  contains "$stderr" "not in the application history"
  [ "$(config_file envs/dev/image.yaml | yq .image.digest)" = "$OLD_IMG" ]
}

@test "deploy falls back to the pipeline commit when the image has no label" {
  app_history
  set_deployed "$NEW_IMG"
  INPUT_TAG=nolabel INPUT_DIGEST="$(make_image nolabel)" INPUT_REVISION="$OLD" run_script deploy
  [ "$status" -eq 0 ]
  contains "$stderr" "nothing to deploy"
}

@test "deploy redoes the revision check on retry" {
  app_history
  # Pendant le premier push, un autre pipeline déploie une révision plus récente.
  OTHER="$BATS_TEST_TMPDIR/other"
  "$REAL_GIT" clone -q "$BATS_TEST_TMPDIR/config.git" "$OTHER"
  stub_script git "case \" \$* \" in
  *' push '*) if [ ! -f '$BATS_TEST_TMPDIR/raced' ]; then
      touch '$BATS_TEST_TMPDIR/raced'
      DR='$DOMESTIK_IMAGE' DG='$NEW_IMG' yq -i '.image.repository = strenv(DR) | .image.digest = strenv(DG)' '$OTHER/envs/dev/image.yaml'
      '$REAL_GIT' -C '$OTHER' commit -qam 'chore(dev): deploy newer' && '$REAL_GIT' -C '$OTHER' push -q origin HEAD
    fi ;;
esac
exec '$REAL_GIT' \"\$@\""
  INPUT_TAG=old INPUT_DIGEST="$OLD_IMG" DOMESTIK_DEPLOY_RETRY_DELAY=0 run_script deploy
  [ "$status" -eq 0 ]
  [ -f "$BATS_TEST_TMPDIR/raced" ]
  contains "$stderr" "nothing to deploy"
  [ "$(config_file envs/dev/image.yaml | yq .image.digest)" = "$NEW_IMG" ]
  [ "$(grep -c ' push ' "$CALLS")" -eq 1 ]
}

@test "deploy trusts the application directory for git (GitHub container, foreign owner)" {
  app_history
  : >"$GIT_CONFIG_GLOBAL"
  INPUT_TAG=old INPUT_DIGEST="$OLD_IMG" run_script deploy
  [ "$status" -eq 0 ]
  contains "$(git config --global --get-all safe.directory)" "$WORK"
}

@test "deploy warns and deploys when the deployed image.yaml has no digest" {
  app_history
  INPUT_TAG=old INPUT_DIGEST="$OLD_IMG" run_script deploy
  [ "$status" -eq 0 ]
  contains "$stderr" "no deployed image"
  [ "$(config_file envs/dev/image.yaml | yq .image.digest)" = "$OLD_IMG" ]
}

@test "deploy warns and deploys when the deployed repository is invalid" {
  app_history
  set_deployed "$NEW_IMG"
  git -C "$BATS_TEST_TMPDIR/setdep" pull -q
  R='--help' yq -i '.image.repository = strenv(R)' "$BATS_TEST_TMPDIR/setdep/envs/dev/image.yaml"
  git -C "$BATS_TEST_TMPDIR/setdep" commit -qam 'chore(dev): bad repository'
  git -C "$BATS_TEST_TMPDIR/setdep" push -q origin HEAD
  INPUT_TAG=old INPUT_DIGEST="$OLD_IMG" run_script deploy
  [ "$status" -eq 0 ]
  contains "$stderr" "invalid image.repository"
  [ "$(config_file envs/dev/image.yaml | yq .image.digest)" = "$OLD_IMG" ]
}

@test "deploy warns and deploys when the deployed digest is not a scalar digest" {
  app_history
  set_deployed "$NEW_IMG"
  git -C "$BATS_TEST_TMPDIR/setdep" pull -q
  yq -i '.image.digest = ["x"]' "$BATS_TEST_TMPDIR/setdep/envs/dev/image.yaml"
  git -C "$BATS_TEST_TMPDIR/setdep" commit -qam 'chore(dev): list digest'
  git -C "$BATS_TEST_TMPDIR/setdep" push -q origin HEAD
  INPUT_TAG=old INPUT_DIGEST="$OLD_IMG" run_script deploy
  [ "$status" -eq 0 ]
  contains "$stderr" "no deployed image"
  [ "$(config_file envs/dev/image.yaml | yq .image.digest)" = "$OLD_IMG" ]
}

@test "deploy does nothing when the pipeline has no release" {
  INPUT_ENV=prod INPUT_TAG= INPUT_DIGEST= DOMESTIK_RELEASE=false run_script deploy
  [ "$status" -eq 0 ]
  contains "$stderr" "nothing to deploy"
  [ "$(git -C "$BATS_TEST_TMPDIR/config.git" rev-list --count HEAD)" -eq 1 ]
}

# M18 : sans identifiants de registre, la lecture anonyme des labels est normale (registre public
# ou image publique) : un message d'information, pas un avertissement.
@test "deploy reads image labels anonymously without a warning" {
  run_script deploy
  [ "$status" -eq 0 ]
  contains "$stderr" "reading image labels anonymously"
  excludes "$stderr" "warning: no registry credentials"
}

# Repli workflow_dispatch de GitHub (prod_approval manual) : deploy-prod-manual déploie la version
# du plus grand tag v<x.y.z> atteignable depuis HEAD, image x.y.z du registre.
# release_history : dépôt de l'application avec v1.0.0 puis v1.1.0 sur main, et v9.0.0 sur une
# branche non fusionnée ; images 1.0.0 et 1.1.0 dans le registre.
release_history() {
  git init -q .
  echo 1 >f && git add f && git commit -qm 'feat: one' && git tag v1.0.0
  V100_IMG=$(make_image 1.0.0 "$(git rev-parse HEAD)")
  echo 2 >f && git commit -qam 'feat: two' && git tag v1.1.0
  V110_IMG=$(make_image 1.1.0 "$(git rev-parse HEAD)")
  git tag not-a-version
  git checkout -q -b other && echo 9 >f && git commit -qam 'feat: other' && git tag v9.0.0
  git checkout -q - && echo 3 >g && git add g && git commit -qm 'docs: after the release'
  unset INPUT_TAG INPUT_DIGEST
  export INPUT_ENV=prod
}

@test "deploy version_from latest-tag deploys the highest release tag reachable from HEAD" {
  release_history
  INPUT_VERSION_FROM=latest-tag run_script deploy
  [ "$status" -eq 0 ]
  contains "$stderr" "v1.1.0"
  [ "$(config_file envs/prod/image.yaml | yq .image.tag)" = 1.1.0 ]
  [ "$(config_file envs/prod/image.yaml | yq .image.digest)" = "$V110_IMG" ]
  [ "$(commits | head -n 1)" = "chore(prod): deploy 1.1.0" ]
}

@test "deploy version_from latest-tag fails without a release tag" {
  git init -q . && echo 1 >f && git add f && git commit -qm 'feat: one'
  unset INPUT_TAG INPUT_DIGEST
  INPUT_ENV=prod INPUT_VERSION_FROM=latest-tag run_script deploy
  [ "$status" -eq 1 ]
  contains "$stderr" "no release tag"
  [ "$(commits | wc -l | tr -d ' ')" -eq 1 ]
}

@test "deploy version_from latest-tag fails when the release image is missing" {
  release_history
  git tag v1.2.0
  INPUT_VERSION_FROM=latest-tag run_script deploy
  [ "$status" -eq 1 ]
  contains "$stderr" "1.2.0"
  [ "$(commits | wc -l | tr -d ' ')" -eq 1 ]
}

@test "deploy version_from rejects an explicit tag or digest, and unknown values" {
  release_history
  INPUT_VERSION_FROM=latest-tag INPUT_TAG=1.0.0 run_script deploy
  [ "$status" -eq 1 ]
  INPUT_VERSION_FROM=latest-tag INPUT_DIGEST="$V100_IMG" run_script deploy
  [ "$status" -eq 1 ]
  INPUT_VERSION_FROM=newest run_script deploy
  [ "$status" -eq 1 ]
  contains "$stderr" "unknown version_from"
  [ "$(commits | wc -l | tr -d ' ')" -eq 1 ]
}

# seed_components NOM… : ajoute au repo de config un dossier components/<c>/envs/dev par composant.
seed_components() {
  local c
  git clone -q "$BATS_TEST_TMPDIR/config.git" "$BATS_TEST_TMPDIR/comp"
  for c in "$@"; do
    mkdir -p "$BATS_TEST_TMPDIR/comp/components/$c/envs/dev"
    printf 'image: {}\n' >"$BATS_TEST_TMPDIR/comp/components/$c/envs/dev/image.yaml"
  done
  git -C "$BATS_TEST_TMPDIR/comp" add components
  git -C "$BATS_TEST_TMPDIR/comp" commit -qm components
  git -C "$BATS_TEST_TMPDIR/comp" push -q origin HEAD
}

# last_changed : fichiers du dernier commit du repo de config.
last_changed() {
  git --git-dir="$BATS_TEST_TMPDIR/config.git" diff --name-only HEAD~1 HEAD
}

@test "deploy writes components/<c>/envs/<env>/image.yaml when the component is set" {
  seed_components app
  DOMESTIK_COMPONENT=app run_script deploy
  [ "$status" -eq 0 ]
  [ "$(last_changed)" = components/app/envs/dev/image.yaml ]
  [ "$(config_file components/app/envs/dev/image.yaml | yq .image.tag)" = dev-1234abcd ]
}

@test "deploy component input wins over DOMESTIK_COMPONENT" {
  seed_components api web
  INPUT_COMPONENT=api DOMESTIK_COMPONENT=web run_script deploy
  [ "$status" -eq 0 ]
  [ "$(last_changed)" = components/api/envs/dev/image.yaml ]
}

@test "deploy fails when the component folder is missing" {
  seed_components app
  DOMESTIK_COMPONENT=cms run_script deploy
  [ "$status" -eq 1 ]
  contains "$stderr" "component cms not found in the config repo (components/cms/ missing)"
  [ "$(commits | head -n 1)" = components ]
}

@test "deploy fails without a component on a config repo that has components/" {
  seed_components app
  run_script deploy
  [ "$status" -eq 1 ]
  contains "$stderr" "the config repo has components/: set DOMESTIK_COMPONENT"
  [ "$(commits | head -n 1)" = components ]
}

@test "deploy is a no-op when the env folder of the component is absent" {
  seed_components app
  INPUT_ENV=staging DOMESTIK_COMPONENT=app run_script deploy
  [ "$status" -eq 0 ]
  contains "$stderr" "no staging environment in the config repo (components/app/envs/staging/ missing): nothing to deploy"
  [ "$(commits | head -n 1)" = components ]
}

@test "deploy rejects an invalid component" {
  stub_script git "exec '$REAL_GIT' \"\$@\""
  for c in '../x' Web web- abcdefghijklmnopqrstu; do
    DOMESTIK_COMPONENT="$c" run_script deploy
    [ "$status" -eq 1 ]
    contains "$stderr" "invalid component"
  done
  excludes "$(cat "$CALLS" 2>/dev/null || true)" clone
}
