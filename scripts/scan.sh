#!/bin/sh
# shellcheck shell=sh
# Composant scan : déclenche le scan Trivy de Harbor sur l'image poussée et affiche le rapport.
#
# Entrées : digest (sha256:…, défaut DOMESTIK_DIGEST, sortie GitLab du composant push),
#           block_on (none|critical, défaut none).
#   none      rapport seulement ; une erreur de Harbor est un avertissement, jamais un échec
#   critical  échoue s'il existe au moins une vulnérabilité Critical corrigeable (fix_version)
# Variables : DOMESTIK_IMAGE, DOMESTIK_REGISTRY, DOMESTIK_REGISTRY_USER, DOMESTIK_REGISTRY_PASSWORD ;
# DOMESTIK_SCAN_TIMEOUT (secondes, défaut 600), DOMESTIK_SCAN_INTERVAL (défaut 5),
# DOMESTIK_HARBOR_API (défaut https://$DOMESTIK_REGISTRY/api/v2.0).
# Outils : curl, jq (installés avec apk s'ils manquent, dans l'image alpine du job).
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

digest="$(input digest "${DOMESTIK_DIGEST:-}")"
block_on="$(input block_on none)"
case "$block_on" in
  none | critical) ;;
  *) die "unknown block_on: $block_on (none or critical)" ;;
esac
valid_digest "$digest"
need_env DOMESTIK_IMAGE DOMESTIK_REGISTRY DOMESTIK_REGISTRY_USER DOMESTIK_REGISTRY_PASSWORD
ensure_pkgs curl jq

# Échec de Harbor : avertissement en mode rapport, erreur en mode bloquant.
fail() {
  if [ "$block_on" = critical ]; then die "$*"; fi
  log "warning: $* (non-blocking scan, continuing)"
  exit 0
}

api="${DOMESTIK_HARBOR_API:-https://$DOMESTIK_REGISTRY/api/v2.0}"
path="${DOMESTIK_IMAGE#*/}"
project="${path%%/*}"
repo="${path#*/}"
if [ -z "$project" ] || [ "$repo" = "$path" ]; then
  die "unexpected DOMESTIK_IMAGE: $DOMESTIK_IMAGE (<registry>/<project>/<repository>)"
fi
# Harbor exige le nom de dépôt doublement encodé (/ -> %252F).
repo_enc="$(printf '%s' "$repo" | sed 's|/|%252F|g')"
artifact="$api/projects/$project/repositories/$repo_enc/artifacts/$digest"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
(
  umask 077
  printf 'machine %s login %s password %s\n' \
    "$(printf '%s' "$api" | sed 's|^[a-z]*://||; s|[:/].*||')" "$DOMESTIK_REGISTRY_USER" "$DOMESTIK_REGISTRY_PASSWORD" >"$work/netrc"
)

# call MÉTHODE URL : requête authentifiée ; corps dans $work/body, code HTTP sur stdout.
call() {
  curl -sS --netrc-file "$work/netrc" -X "$1" -H 'Accept: application/json' \
    -o "$work/body" -w '%{http_code}' "$2" || echo 000
}

log "Harbor scan of $DOMESTIK_IMAGE@$digest"
code="$(call POST "$artifact/scan")"
case "$code" in
  2??) ;;
  *) fail "Harbor refused the scan (HTTP $code); does the robot have the scan permission?" ;;
esac

timeout="${DOMESTIK_SCAN_TIMEOUT:-600}"
interval="${DOMESTIK_SCAN_INTERVAL:-5}"
start="$(date +%s)"
while :; do
  code="$(call GET "$artifact?with_scan_overview=true")"
  case "$code" in
    2??) ;;
    *) fail "cannot read the scan status (HTTP $code)" ;;
  esac
  state="$(jq -r '[.scan_overview // {} | .[] | .scan_status][0] // "Pending"' "$work/body")"
  case "$state" in
    Success) break ;;
    Error | Stopped) fail "the Harbor scan ended in state $state" ;;
  esac
  [ $(($(date +%s) - start)) -lt "$timeout" ] || fail "scan not finished after ${timeout}s (state $state)"
  sleep "$interval"
done

code="$(call GET "$artifact/additions/vulnerabilities")"
case "$code" in
  2??) ;;
  *) fail "cannot read the scan report (HTTP $code)" ;;
esac
jq '[.[] | .vulnerabilities // [] | .[]]' "$work/body" >"$work/vulns.json"

log "vulnerabilities by severity:"
jq -r 'group_by(.severity) | map("  \(.[0].severity) : \(length)") | .[]' "$work/vulns.json" >&2
[ "$(jq length "$work/vulns.json")" -gt 0 ] || log "  none"
jq -r '.[] | select(.severity == "Critical") | "  Critical \(.id) \(.package) \(.version) -> \(if (.fix_version // "") == "" then "no fix available" else .fix_version end)"' \
  "$work/vulns.json" >&2

fixable="$(jq '[.[] | select(.severity == "Critical" and (.fix_version // "") != "")] | length' "$work/vulns.json")"
if [ "$block_on" = critical ] && [ "$fixable" -gt 0 ]; then
  if [ "$fixable" -eq 1 ]; then noun=vulnerability; else noun=vulnerabilities; fi
  die "$fixable fixable Critical $noun: update the base image or the dependencies"
fi
log "scan finished ($fixable fixable Critical, block_on=$block_on)"
