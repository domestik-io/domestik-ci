#!/usr/bin/env bats
# Tests de scripts/deploy.sh : le repo de config est un dépôt git nu local.
# Focus de revue n°4 : deux pipelines qui commitent image.yaml en même temps ne perdent aucun commit.

load helpers/common

DIGEST="sha256:$(printf '%064d' 1)"

setup() {
  common_setup
  command -v yq >/dev/null || skip "yq absent"
  git_identity
  REAL_GIT="$(command -v git)"
  export DOMESTIK_IMAGE=harbor.example.com/acme-shop/shop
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

@test "deploy gives up after 5 rejected pushes" {
  stub_script git "case \" \$* \" in
  *' push '*) echo ' ! [rejected]        HEAD -> main (fetch first)' >&2; exit 1 ;;
esac
exec '$REAL_GIT' \"\$@\""
  DOMESTIK_DEPLOY_RETRY_DELAY=0 run_script deploy
  [ "$status" -eq 1 ]
  [ "$(grep -c 'push' "$CALLS")" -eq 5 ]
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
