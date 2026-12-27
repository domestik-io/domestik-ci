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
  [ "$(cat out)" = "$(printf 'digest=%s\ntag=1.0.0' "$RC_DIGEST")" ]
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

# rc N : image candidate 1.0.0-rc.N du commit candidat, de digest propre (label n=N).
rc() {
  crane mutate --label "org.opencontainers.image.revision=$CANDIDATE" --label "n=$1" \
    -t "$DOMESTIK_IMAGE:1.0.0-rc.$1" "$DOMESTIK_IMAGE:base" >/dev/null 2>&1
}

@test "promote picks the highest rc of the release (numeric order)" {
  rc 2; rc 10; rc 9
  crane mutate --label "org.opencontainers.image.revision=$CANDIDATE" -t "$DOMESTIK_IMAGE:1.0.1-rc.50" "$DOMESTIK_IMAGE:base" >/dev/null 2>&1
  want=$(crane digest "$DOMESTIK_IMAGE:1.0.0-rc.10")
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=rc run_script promote
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  [ "$(crane digest "$DOMESTIK_IMAGE:1.0.0")" = "$want" ]
  contains "$stderr" "candidate: 1.0.0-rc.10"
}

@test "promote fails when the release has no rc" {
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=rc INPUT_RELEASE_TAG=2.0.0 run_script promote
  [ "$status" -eq 1 ]
  contains "$stderr" "no 2.0.0-rc.<n> image"
}

# dev_deployed DIGEST : repo de config (dépôt nu local) dont envs/dev/image.yaml désigne l'image
# DIGEST de DOMESTIK_IMAGE (dernier déploiement en dev) ; exporte DOMESTIK_CONFIG_REPO et le jeton.
dev_deployed() {
  local seed="$BATS_TEST_TMPDIR/config-seed"
  rm -rf "$seed" "$BATS_TEST_TMPDIR/config.git"
  git init -q "$seed"
  mkdir -p "$seed/envs/dev" "$seed/envs/prod"
  printf 'image:\n  repository: %s\n  tag: dev-x\n  digest: %s\n' "$DOMESTIK_IMAGE" "$1" >"$seed/envs/dev/image.yaml"
  printf 'resources: {}\n' >"$seed/envs/prod/values.domestik.yaml"
  git -C "$seed" add . && git -C "$seed" commit -qm init
  git clone -q --bare "$seed" "$BATS_TEST_TMPDIR/config.git"
  export DOMESTIK_CONFIG_REPO="file://$BATS_TEST_TMPDIR/config.git" DOMESTIK_CONFIG_TOKEN=c0nf1g
}

@test "promote takes the dev image of the commit before the release merge" {
  short=$(printf '%s' "$CANDIDATE" | cut -c1-8)
  crane tag "$DOMESTIK_IMAGE:1.0.0-rc.1" "dev-$short" >/dev/null 2>&1
  echo '## [1.0.0]' >>CHANGELOG.md && git commit -qam 'chore(release): 1.0.0'
  dev_deployed "$RC_DIGEST"
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=parent run_script promote
  [ "$status" -eq 0 ]
  [ "$output" = "$RC_DIGEST" ]
  contains "$stderr" "candidate: dev-$short"
}

@test "promote refuses candidate_tag and candidate_from together" {
  INPUT_CANDIDATE_FROM=rc run_script promote
  [ "$status" -eq 1 ]
  contains "$stderr" "candidate_tag or candidate_from"
}

@test "promote reads the release tag from DOMESTIK_VERSION" {
  INPUT_RELEASE_TAG= DOMESTIK_VERSION=1.0.0 run_script promote
  [ "$status" -eq 0 ]
  [ "$(crane digest "$DOMESTIK_IMAGE:1.0.0")" = "$RC_DIGEST" ]
}

# label N COMMIT : image candidate 1.0.0-rc.N construite depuis COMMIT.
label() {
  crane mutate --label "org.opencontainers.image.revision=$2" --label "n=$1" \
    -t "$DOMESTIK_IMAGE:1.0.0-rc.$1" "$DOMESTIK_IMAGE:base" >/dev/null 2>&1
}

@test "promote skips rc images not built from the merged release branch" {
  main=$(git rev-parse --abbrev-ref HEAD)
  # rc.1 : branche release/1.0.0 (CANDIDATE) ; rc.2 : même numéro, construit depuis une autre
  # branche qui n'est pas fusionnée.
  git checkout -q -b other && echo 'other' >src/other.js && git add src && git commit -qm 'feat: other'
  label 2 "$(git rev-parse HEAD)"
  git checkout -q "$main" && git checkout -q -b release/1.0.0
  label 1 "$CANDIDATE"
  want=$(crane digest "$DOMESTIK_IMAGE:1.0.0-rc.1")
  git checkout -q "$main" && git commit -q --allow-empty -m 'chore: main before the release'
  git merge -q --no-ff -m "Merge branch 'release/1.0.0' into 'main'" release/1.0.0
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=rc run_script promote
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  contains "$stderr" "skipping 1.0.0-rc.2"
  contains "$stderr" "candidate: 1.0.0-rc.1"
}

@test "promote fails when no rc comes from the merged release branch" {
  git checkout -q -b other && echo 'other' >src/other.js && git add src && git commit -qm 'feat: other'
  label 1 "$(git rev-parse HEAD)"
  git checkout -q HEAD^ && git commit -q --allow-empty -m 'chore: release head'
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=rc run_script promote
  [ "$status" -eq 1 ]
  contains "$stderr" "no 1.0.0-rc.<n> image built from the merged release branch"
}

@test "promote takes the dev image the release merge request started from" {
  main=$(git rev-parse --abbrev-ref HEAD)
  short=$(printf '%s' "$CANDIDATE" | cut -c1-8)
  crane tag "$DOMESTIK_IMAGE:1.0.0-rc.1" "dev-$short" >/dev/null 2>&1
  git checkout -q -b domestik/release && echo '## [1.0.0]' >>CHANGELOG.md && git commit -qam 'chore(release): 1.0.0'
  git checkout -q "$main" && git merge -q --no-ff -m "Merge branch 'domestik/release' into 'main'" domestik/release
  dev_deployed "$RC_DIGEST"
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=parent run_script promote
  [ "$status" -eq 0 ]
  [ "$output" = "$RC_DIGEST" ]
  contains "$stderr" "candidate: dev-$short"
}

@test "promote refuses a release merge request older than main" {
  main=$(git rev-parse --abbrev-ref HEAD)
  git checkout -q -b domestik/release && echo '## [1.0.0]' >>CHANGELOG.md && git commit -qam 'chore(release): 1.0.0'
  # main avance (merge de travail, image dev construite et labellisée) avant le merge de la MR de
  # release : son image n'est pas celle que le changelog décrit.
  git checkout -q "$main" && echo 'v2' >src/app.js && git commit -qam 'feat: newer work'
  newer=$(git rev-parse HEAD)
  crane mutate --label "org.opencontainers.image.revision=$newer" -t "$DOMESTIK_IMAGE:dev-$(printf '%s' "$newer" | cut -c1-8)" "$DOMESTIK_IMAGE:base" >/dev/null 2>&1
  crane tag "$DOMESTIK_IMAGE:1.0.0-rc.1" "dev-$(printf '%s' "$CANDIDATE" | cut -c1-8)" >/dev/null 2>&1
  git merge -q --no-ff -m "Merge branch 'domestik/release' into 'main'" domestik/release
  dev_deployed "$RC_DIGEST"
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=parent run_script promote
  [ "$status" -eq 1 ]
  contains "$stderr" "candidate: dev-$(printf '%s' "$CANDIDATE" | cut -c1-8)"
  contains "$stderr" "code differs from the validated image"
  run crane digest "$DOMESTIK_IMAGE:1.0.0"
  [ "$status" -ne 0 ]
}

@test "promote does nothing when the pipeline has no release" {
  export DOMESTIK_OUTPUT="$WORK/out" DOMESTIK_OUTPUT_FORMAT=dotenv
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=rc INPUT_RELEASE_TAG= DOMESTIK_RELEASE=false run_script promote
  [ "$status" -eq 0 ]
  contains "$stderr" "nothing to promote"
  [ -z "$output" ]
  # Le dotenv existe toujours, valeurs vides.
  [ "$(cat out)" = "$(printf 'DOMESTIK_DIGEST=\nDOMESTIK_TAG=')" ]
}

# release_branch : branche release/1.0.0 depuis CANDIDATE, deux commits de code (rc.1 sur le
# premier, rc.2 sur le second) ; rc.3 construit depuis une autre branche. Exporte R2.
release_branch() {
  main=$(git rev-parse --abbrev-ref HEAD)
  git checkout -q -b other && echo 'other' >src/other.js && git add src && git commit -qm 'feat: other'
  label 3 "$(git rev-parse HEAD)"
  git checkout -q "$main" && git checkout -q -b release/1.0.0
  echo 'v1.1' >src/app.js && git commit -qam 'fix: stabilisation 1'
  label 1 "$(git rev-parse HEAD)"
  echo 'v1.2' >src/app.js && git commit -qam 'fix: stabilisation 2'
  R2=$(git rev-parse HEAD)
  label 2 "$R2"
  echo '## [1.0.0]' >>CHANGELOG.md && git commit -qam 'chore(release): 1.0.0'
  git checkout -q "$main"
}

@test "promote finds the rc of a squash-merged release branch by its code" {
  release_branch
  want=$(crane digest "$DOMESTIK_IMAGE:1.0.0-rc.2")
  git merge -q --squash release/1.0.0 && git commit -qm 'Release 1.0.0 (#4)'
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=rc run_script promote
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  contains "$stderr" "skipping 1.0.0-rc.3"
  contains "$stderr" "candidate: 1.0.0-rc.2"
}

@test "promote finds the rc of a rebase-merged release branch by its code" {
  release_branch
  want=$(crane digest "$DOMESTIK_IMAGE:1.0.0-rc.2")
  git commit -q --allow-empty -m 'chore: main moved (rebase rewrites the release commits)'
  git cherry-pick "$(git rev-parse release/1.0.0~2)" "$(git rev-parse release/1.0.0~1)" "$(git rev-parse release/1.0.0)" >/dev/null
  [ -z "$(git rev-parse --verify -q 'HEAD^2' || true)" ]
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=rc run_script promote
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  contains "$stderr" "candidate: 1.0.0-rc.2"
}

@test "promote refuses a squash merge whose code matches no rc" {
  release_branch
  git merge -q --squash release/1.0.0 && echo 'v9' >src/app.js && git add -A && git commit -qm 'Release 1.0.0, edited'
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=rc run_script promote
  [ "$status" -eq 1 ]
  contains "$stderr" "no 1.0.0-rc.<n> image built from the merged release branch"
}

@test "promote takes the rc of a merge-committed release branch by ancestry" {
  release_branch
  want=$(crane digest "$DOMESTIK_IMAGE:1.0.0-rc.2")
  git merge -q --no-ff -m "Merge branch 'release/1.0.0' into 'main'" release/1.0.0
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=rc run_script promote
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
}

@test "promote fetches an rc revision missing from the clone (squash, branch deleted)" {
  release_branch
  want=$(crane digest "$DOMESTIK_IMAGE:1.0.0-rc.2")
  git merge -q --squash release/1.0.0 && git commit -qm 'Release 1.0.0 (#4)'
  main=$(git rev-parse --abbrev-ref HEAD)
  # Forge : la branche de release est supprimée après le merge, mais la forge garde la tête de la
  # MR (refs/merge-requests/4/head), qu'un clone ne récupère pas.
  forge="$BATS_TEST_TMPDIR/forge.git"
  git init -q --bare "$forge"
  git -C "$forge" config uploadpack.allowReachableSHA1InWant true
  git push -q "$forge" "$main:refs/heads/main" "release/1.0.0:refs/merge-requests/4/head"
  cd "$BATS_TEST_TMPDIR" && git clone -q "file://$forge" clone && cd clone
  run git cat-file -e "$R2^{commit}"
  [ "$status" -ne 0 ]
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=rc run_script promote
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  contains "$stderr" "not in the clone, fetching it"
  contains "$stderr" "candidate: 1.0.0-rc.2"
}

@test "promote skips an rc whose missing revision cannot be fetched" {
  release_branch
  git merge -q --squash release/1.0.0 && git commit -qm 'Release 1.0.0 (#4)'
  main=$(git rev-parse --abbrev-ref HEAD)
  forge="$BATS_TEST_TMPDIR/forge.git"
  git init -q --bare "$forge"
  git push -q "$forge" "$main:refs/heads/main"
  cd "$BATS_TEST_TMPDIR" && git clone -q "file://$forge" clone && cd clone
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=rc run_script promote
  [ "$status" -eq 1 ]
  contains "$stderr" "cannot fetch"
  contains "$stderr" "no 1.0.0-rc.<n> image built from the merged release branch"
}

# B07 (contrat C3) : en mode parent, l'image candidate doit être celle que dev fait tourner
# (envs/dev/image.yaml du repo de config, même digest). Un squash promeut sinon la tête de main,
# dont l'image a pu échouer au scan ou ne pas encore être déployée.
@test "promote parent refuses an image not deployed in dev" {
  short=$(printf '%s' "$CANDIDATE" | cut -c1-8)
  crane tag "$DOMESTIK_IMAGE:1.0.0-rc.1" "dev-$short" >/dev/null 2>&1
  echo '## [1.0.0]' >>CHANGELOG.md && git commit -qam 'chore(release): 1.0.0'
  dev_deployed "sha256:$(printf '%064d' 7)"
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=parent run_script promote
  [ "$status" -eq 1 ]
  contains "$stderr" "envs/dev/image.yaml"
  contains "$stderr" "deployed in dev"
  excludes "$stderr$output" c0nf1g
  run crane digest "$DOMESTIK_IMAGE:1.0.0"
  [ "$status" -ne 0 ]
}

@test "promote parent refuses when dev has no deployed image" {
  short=$(printf '%s' "$CANDIDATE" | cut -c1-8)
  crane tag "$DOMESTIK_IMAGE:1.0.0-rc.1" "dev-$short" >/dev/null 2>&1
  echo '## [1.0.0]' >>CHANGELOG.md && git commit -qam 'chore(release): 1.0.0'
  dev_deployed ""
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=parent run_script promote
  [ "$status" -eq 1 ]
  contains "$stderr" "deployed in dev"
  run crane digest "$DOMESTIK_IMAGE:1.0.0"
  [ "$status" -ne 0 ]
}

@test "promote rc does not need the config repo" {
  unset DOMESTIK_CONFIG_REPO DOMESTIK_CONFIG_TOKEN
  run_script promote
  [ "$status" -eq 0 ]
}

# B12/M10 : un fichier supprimé, renommé en CHANGELOG.md, ne doit pas passer pour un simple
# changement du changelog ; CHANGELOG_md n'est pas CHANGELOG.md.
@test "promote rejects a deletion paired with a new CHANGELOG.md" {
  git rm -q CHANGELOG.md && seq 1 200 | sed 's/^/line /' >NOTES.md
  git add -A && git commit -qm 'docs: notes'
  label 2 "$(git rev-parse HEAD)"
  git mv NOTES.md CHANGELOG.md && echo '## [1.0.0]' >>CHANGELOG.md
  git add -A && git commit -qm 'chore(release): 1.0.0'
  INPUT_CANDIDATE_TAG=1.0.0-rc.2 run_script promote
  [ "$status" -eq 1 ]
  contains "$stderr" "NOTES.md"
  run crane digest "$DOMESTIK_IMAGE:1.0.0"
  [ "$status" -ne 0 ]
}

@test "promote rejects a file whose name only looks like CHANGELOG.md" {
  echo x >CHANGELOG_md && git add -A && git commit -qm 'chore(release): 1.0.0'
  run_script promote
  [ "$status" -eq 1 ]
  contains "$stderr" "CHANGELOG_md"
}

# Reprise d'une release à moitié faite (promote réussi, release-tag en échec) : x.y.z existe déjà
# avec le même digest, rien n'est publié ; dev a pu bouger entre-temps, le contrôle dev ne s'applique
# qu'à une publication.
@test "promote parent rerun after a successful promotion while dev moved" {
  short=$(printf '%s' "$CANDIDATE" | cut -c1-8)
  crane tag "$DOMESTIK_IMAGE:1.0.0-rc.1" "dev-$short" >/dev/null 2>&1
  echo '## [1.0.0]' >>CHANGELOG.md && git commit -qam 'chore(release): 1.0.0'
  dev_deployed "$RC_DIGEST"
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=parent run_script promote
  [ "$status" -eq 0 ]
  dev_deployed "sha256:$(printf '%064d' 8)"
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=parent run_script promote
  [ "$status" -eq 0 ]
  contains "$stderr" "already promoted"
  [ "$output" = "$RC_DIGEST" ]
}

# dev_component DIGEST COMPONENT : repo de config dont components/<c>/envs/dev/image.yaml désigne
# l'image DIGEST (envs/dev garde un autre digest).
dev_component() {
  dev_deployed "sha256:$(printf '%064d' 9)"
  local seed="$BATS_TEST_TMPDIR/config-seed"
  mkdir -p "$seed/components/$2/envs/dev"
  printf 'image:\n  digest: %s\n' "$1" >"$seed/components/$2/envs/dev/image.yaml"
  git -C "$seed" add . && git -C "$seed" commit -qm component
  git -C "$seed" push -q "$BATS_TEST_TMPDIR/config.git" HEAD
}

# parent_release : image dev du commit candidat, puis commit de release.
parent_release() {
  crane tag "$DOMESTIK_IMAGE:1.0.0-rc.1" "dev-$(printf '%s' "$CANDIDATE" | cut -c1-8)" >/dev/null 2>&1
  echo '## [1.0.0]' >>CHANGELOG.md && git commit -qam 'chore(release): 1.0.0'
}

@test "promote parent reads the dev image of the component" {
  parent_release
  dev_component "$RC_DIGEST" app
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=parent DOMESTIK_COMPONENT=app run_script promote
  [ "$status" -eq 0 ]
  [ "$output" = "$RC_DIGEST" ]
}

@test "promote parent component input wins over DOMESTIK_COMPONENT" {
  parent_release
  dev_component "$RC_DIGEST" api
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=parent INPUT_COMPONENT=api DOMESTIK_COMPONENT=web run_script promote
  [ "$status" -eq 0 ]
}

@test "promote parent fails on a missing component folder, or without one on a config repo with components/" {
  parent_release
  dev_component "$RC_DIGEST" app
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=parent DOMESTIK_COMPONENT=cms run_script promote
  [ "$status" -eq 1 ]
  contains "$stderr" "component cms not found in the config repo (components/cms/ missing)"
  INPUT_CANDIDATE_TAG= INPUT_CANDIDATE_FROM=parent run_script promote
  [ "$status" -eq 1 ]
  contains "$stderr" "the config repo has components/: set DOMESTIK_COMPONENT"
  run crane digest "$DOMESTIK_IMAGE:1.0.0"
  [ "$status" -ne 0 ]
}
