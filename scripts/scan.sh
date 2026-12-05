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
  *) die "block_on inconnu : $block_on (none ou critical)" ;;
esac
hex="${digest#sha256:}"
case "$digest:${#hex}" in
  sha256:*:64) ;;
  *) die "digest invalide : $digest" ;;
esac
case "$hex" in
  *[!0-9a-f]*) die "digest invalide : $digest" ;;
esac
need_env DOMESTIK_IMAGE DOMESTIK_REGISTRY DOMESTIK_REGISTRY_USER DOMESTIK_REGISTRY_PASSWORD
if ! command -v curl >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
  if command -v apk >/dev/null 2>&1; then
    log "installation de curl et jq (apk)"
    apk add --no-cache --quiet curl jq >&2
  fi
fi
need_cmd curl jq

# Échec de Harbor : avertissement en mode rapport, erreur en mode bloquant.
fail() {
  if [ "$block_on" = critical ]; then die "$*"; fi
  log "AVERTISSEMENT: $* (scan non bloquant, on continue)"
  exit 0
}

api="${DOMESTIK_HARBOR_API:-https://$DOMESTIK_REGISTRY/api/v2.0}"
path="${DOMESTIK_IMAGE#*/}"
project="${path%%/*}"
repo="${path#*/}"
if [ -z "$project" ] || [ "$repo" = "$path" ]; then
  die "DOMESTIK_IMAGE inattendu : $DOMESTIK_IMAGE (<registre>/<projet>/<dépôt>)"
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

log "scan Harbor de $DOMESTIK_IMAGE@$digest"
code="$(call POST "$artifact/scan")"
case "$code" in
  2??) ;;
  *) fail "Harbor a refusé le scan (HTTP $code) ; le robot a-t-il la permission scan ?" ;;
esac

timeout="${DOMESTIK_SCAN_TIMEOUT:-600}"
interval="${DOMESTIK_SCAN_INTERVAL:-5}"
start="$(date +%s)"
while :; do
  code="$(call GET "$artifact?with_scan_overview=true")"
  case "$code" in
    2??) ;;
    *) fail "lecture de l'état du scan impossible (HTTP $code)" ;;
  esac
  state="$(jq -r '[.scan_overview // {} | .[] | .scan_status][0] // "Pending"' "$work/body")"
  case "$state" in
    Success) break ;;
    Error | Stopped) fail "le scan Harbor a fini en état $state" ;;
  esac
  [ $(($(date +%s) - start)) -lt "$timeout" ] || fail "scan non terminé après ${timeout}s (état $state)"
  sleep "$interval"
done

code="$(call GET "$artifact/additions/vulnerabilities")"
case "$code" in
  2??) ;;
  *) fail "lecture du rapport impossible (HTTP $code)" ;;
esac
jq '[.[] | .vulnerabilities // [] | .[]]' "$work/body" >"$work/vulns.json"

log "vulnérabilités par gravité :"
jq -r 'group_by(.severity) | map("  \(.[0].severity) : \(length)") | .[]' "$work/vulns.json" >&2
[ "$(jq length "$work/vulns.json")" -gt 0 ] || log "  aucune"
jq -r '.[] | select(.severity == "Critical") | "  Critical \(.id) \(.package) \(.version) -> \(if (.fix_version // "") == "" then "pas de correctif" else .fix_version end)"' \
  "$work/vulns.json" >&2

fixable="$(jq '[.[] | select(.severity == "Critical" and (.fix_version // "") != "")] | length' "$work/vulns.json")"
if [ "$block_on" = critical ] && [ "$fixable" -gt 0 ]; then
  die "$fixable vulnérabilité(s) Critical corrigeable(s) : mettre à jour l'image de base ou les dépendances"
fi
log "scan terminé ($fixable Critical corrigeable(s), block_on=$block_on)"
