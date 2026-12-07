#!/bin/sh
# shellcheck shell=sh
# Composant release-tag : version de la release du commit sur main, et tag Git vx.y.z.
#
# Entrées :
#   mode        gitflow|simple, obligatoire
#     gitflow   version = branche source de la MR/PR fusionnée (release/x.y.z ou hotfix/x.y.z),
#               lue par l'API (GitLab : commits/:sha/merge_requests ; GitHub : commits/:sha/pulls),
#               à défaut dans le message du commit de merge (« Merge branch 'release/1.4.0' … »,
#               « Merge pull request #12 from owner/release/1.4.0 »). Aucune branche de release
#               fusionnée (merge des branches d'opérateur domestik/ci-setup, domestik/ci-flow) :
#               pas de release, code 0, sortie release=false sans version ; si l'API n'a pas pu être
#               lue, échec (impossible de savoir)
#     simple    version = première entrée « ## [x.y.z] » de CHANGELOG.md (écrite par changelog)
#   sha         commit à taguer (GitLab $CI_COMMIT_SHA, GitHub github.sha), obligatoire
#   create      true (défaut) : crée le tag ; false : calcule et contrôle seulement (job
#               domestik:release-version des flows, avant promote ; le tag est créé après)
#   repository  GitHub seulement : owner/repo (github.repository)
# Tag déjà présent sur ce commit (pipeline relancé) : succès sans rien créer ; sur un autre
# commit : échec (les versions sont immuables).
# Sorties : version (x.y.z) sur stdout et dans $DOMESTIK_OUTPUT (GitLab : DOMESTIK_VERSION) ;
# release (true ou false, GitLab : DOMESTIK_RELEASE ; promote et deploy ne font rien avec false).
# Variables : DOMESTIK_RELEASE_TOKEN (secret : jeton qui crée le tag). GitLab : CI_API_V4_URL,
# CI_PROJECT_ID.
# Outils : git ; curl et jq (GitLab) ou gh (GitHub), installés avec apk s'ils manquent.
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

mode="$(input mode)"
sha="$(input sha)"
create="$(input create true)"
case "$mode" in
  gitflow | simple) ;;
  *) die "unknown mode: $mode (gitflow or simple)" ;;
esac
case "$create" in
  true | false) ;;
  *) die "invalid create: $create (true or false)" ;;
esac
case "$sha" in
  *[!0-9a-f]* | '') die "invalid sha: $sha" ;;
esac
[ "${#sha}" -eq 40 ] || [ "${#sha}" -eq 64 ] || die "invalid sha: $sha (full commit SHA expected)"
platform="$(ci_platform)"
if [ "$platform" = gitlab ]; then ensure_pkgs git curl jq; else ensure_pkgs git gh:github-cli; fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
trust_cwd
release_auth "$work"
repository=
if [ "$platform" = github ]; then repository="$(input repository)"; fi

# version_of_branch NOM : x.y.z si NOM est release/x.y.z ou hotfix/x.y.z, rien sinon.
version_of_branch() {
  case "$1" in
    release/* | hotfix/*) (valid_version "${1#*/}") 2>/dev/null && printf '%s\n' "${1#*/}" ;;
  esac
  return 0
}

version=
if [ "$mode" = simple ]; then
  [ -f CHANGELOG.md ] || die "CHANGELOG.md not found: the release merge request must add it (changelog component)"
  version="$(sed -n 's/^## \[\([^]]*\)\].*/\1/p' CHANGELOG.md | head -n 1)"
  [ -n "$version" ] || die "no ## [x.y.z] entry in CHANGELOG.md: cannot tell which version to release"
  (valid_version "$version") || die "first CHANGELOG.md entry is not a version: ## [$version]"
else
  # Branche source de la MR/PR fusionnée, par l'API.
  branches=
  api=ok
  if [ "$platform" = gitlab ]; then
    code="$(gitlab_api "$work" GET "repository/commits/$sha/merge_requests")"
    case "$code" in
      2??) branches="$(jq -r '.[] | select(.target_branch == "main" or .target_branch == null) | .source_branch // empty' "$work/body" 2>/dev/null || true)" ;;
      *)
        api=failed
        log "warning: cannot read the merge requests of $sha (HTTP $code): falling back to the merge commit message"
        ;;
    esac
  elif ! branches="$(gh api "repos/$repository/commits/$sha/pulls" --jq '.[].head.ref' 2>"$work/err")"; then
    api=failed
    log "warning: cannot read the pull requests of $sha ($(head -c 200 "$work/err")): falling back to the merge commit message"
  fi
  for b in $branches; do
    version="$(version_of_branch "$b")"
    if [ -n "$version" ]; then
      log "merged branch: $b"
      break
    fi
  done
  if [ -z "$version" ]; then
    msg="$(git log -1 --format=%B "$sha" 2>/dev/null || true)"
    version="$(printf '%s\n' "$msg" | grep -oE '(release|hotfix)/[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 | sed 's#^[a-z]*/##' || true)"
    if [ -n "$version" ]; then log "version read from the merge commit message"; fi
  fi
  if [ -z "$version" ]; then
    [ "$api" = ok ] || die "no release/x.y.z or hotfix/x.y.z branch found for commit $sha, and its merge requests could not be read: cannot tell whether it is a release"
    log "no release/x.y.z or hotfix/x.y.z branch merged by commit $sha: no release in this pipeline (nothing to tag, promote or deploy)"
    output release false
    exit 0
  fi
  (valid_version "$version") || die "invalid version in the merged branch name: $version"
fi
tag="v$version"
log "version $version, tag $tag on $sha"

# Tag existant : accepté s'il désigne ce commit (pipeline relancé), refusé sinon.
existing=
if [ "$platform" = gitlab ]; then
  code="$(gitlab_api "$work" GET "repository/tags/$tag")"
  case "$code" in
    200) existing="$(jq -r '.commit.id // empty' "$work/body")" ;;
    404) ;;
    *) die "cannot read tag $tag (HTTP $code): $(head -c 300 "$work/body")" ;;
  esac
else
  if existing="$(gh api "repos/$repository/git/ref/tags/$tag" --jq '.object.sha' 2>"$work/err")"; then
    :
  else
    case "$(cat "$work/err")" in
      *404* | *"Not Found"*) existing= ;;
      *) die "cannot read tag $tag: $(head -c 300 "$work/err")" ;;
    esac
  fi
fi
if [ -n "$existing" ]; then
  [ "$existing" = "$sha" ] || die "tag $tag already exists on another commit ($existing): versions are immutable"
  log "tag $tag already exists on $sha"
elif [ "$create" = false ]; then
  log "tag $tag is free: it is created once the image is promoted"
else
  if [ "$platform" = gitlab ]; then
    jq -nc --arg t "$tag" --arg r "$sha" '{tag_name: $t, ref: $r}' >"$work/tag.json"
    code="$(gitlab_api "$work" POST repository/tags "$work/tag.json")"
    case "$code" in
      2??) ;;
      *) die "cannot create tag $tag (HTTP $code): $(head -c 300 "$work/body")" ;;
    esac
  else
    gh api -X POST "repos/$repository/git/refs" -f "ref=refs/tags/$tag" -f "sha=$sha" >/dev/null 2>"$work/err" \
      || die "cannot create tag $tag: $(head -c 300 "$work/err")"
  fi
  log "tag $tag created on $sha"
fi
output version "$version"
output release true
printf '%s\n' "$version"
