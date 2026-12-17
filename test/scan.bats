#!/usr/bin/env bats
# Tests de scripts/scan.sh contre un faux Harbor (test/helpers/fake_harbor.py).

load helpers/common

DIGEST="sha256:$(printf '%064d' 1)"

# start_harbor RAPPORT [ARGS…] : lance le faux Harbor avec ce rapport de vulnérabilités.
start_harbor() {
  local report="$1"; shift
  printf '%s\n' "$report" >"$BATS_TEST_TMPDIR/report.json"
  # Lancé dans un sous-shell : hors du contrôle de tâches de bats (pas de « Terminated » à l'arrêt).
  (python3 "$BATS_TEST_DIRNAME/helpers/fake_harbor.py" --port-file "$BATS_TEST_TMPDIR/port" \
    --log "$BATS_TEST_TMPDIR/harbor.log" --report "$BATS_TEST_TMPDIR/report.json" "$@" >/dev/null 2>&1 &
    echo $! >"$BATS_TEST_TMPDIR/harbor.pid")
  HARBOR_PID=$(cat "$BATS_TEST_TMPDIR/harbor.pid")
  for _ in $(seq 50); do [ -s "$BATS_TEST_TMPDIR/port" ] && break; sleep 0.1; done
  export DOMESTIK_HARBOR_API="http://127.0.0.1:$(cat "$BATS_TEST_TMPDIR/port")/api/v2.0"
}

setup() {
  common_setup
  export DOMESTIK_REGISTRY=harbor.example.com DOMESTIK_IMAGE=harbor.example.com/acme-shop/shop
  export DOMESTIK_REGISTRY_USER=robot DOMESTIK_REGISTRY_PASSWORD=s3cr3t DOMESTIK_SCAN_INTERVAL=0
  export INPUT_DIGEST="$DIGEST"
}

teardown() {
  [ -n "${HARBOR_PID:-}" ] && kill "$HARBOR_PID" 2>/dev/null || true
}

CRITICAL_FIXABLE='{"vulnerabilities":[{"id":"CVE-1","package":"openssl","version":"3.0.1","fix_version":"3.0.2","severity":"Critical"},{"id":"CVE-2","package":"zlib","version":"1.2","fix_version":"","severity":"High"}]}'
CRITICAL_UNFIXED='{"vulnerabilities":[{"id":"CVE-3","package":"glibc","version":"2.36","fix_version":"","severity":"Critical"}]}'
CLEAN='{"vulnerabilities":[]}'

@test "scan blocks on critical only when asked" {
  start_harbor "$CRITICAL_FIXABLE"
  run_script scan
  [ "$status" -eq 0 ]
  contains "$stderr" "CVE-1"
  : >"$BATS_TEST_TMPDIR/port"; kill "$HARBOR_PID"; start_harbor "$CRITICAL_FIXABLE"
  INPUT_BLOCK_ON=critical run_script scan
  [ "$status" -eq 1 ]
  contains "$stderr" "CVE-1"
  # M21 : singulier ou pluriel, pas « vulnerability(ies) ».
  contains "$stderr" "1 fixable Critical vulnerability:"
  excludes "$stderr" "(ies)"
}

@test "scan triggers the scan, waits for it, then reads the report" {
  start_harbor "$CLEAN"
  run_script scan
  [ "$status" -eq 0 ]
  log="$BATS_TEST_TMPDIR/harbor.log"
  grep -qx "POST /api/v2.0/projects/acme-shop/repositories/shop/artifacts/$DIGEST/scan" "$log"
  [ "$(grep -c 'with_scan_overview=true' "$log")" -ge 2 ]
  grep -qx "GET /api/v2.0/projects/acme-shop/repositories/shop/artifacts/$DIGEST/additions/vulnerabilities" "$log"
}

@test "scan does not block on a critical without fix" {
  start_harbor "$CRITICAL_UNFIXED"
  INPUT_BLOCK_ON=critical run_script scan
  [ "$status" -eq 0 ]
  contains "$stderr" "CVE-3"
}

@test "scan double-encodes a nested repository name" {
  export DOMESTIK_IMAGE=harbor.example.com/acme-shop/team/shop
  start_harbor "$CLEAN"
  run_script scan
  [ "$status" -eq 0 ]
  grep -q "/projects/acme-shop/repositories/team%252Fshop/artifacts/" "$BATS_TEST_TMPDIR/harbor.log"
}

@test "scan errors are warnings in report-only mode" {
  start_harbor "$CLEAN" --scan-status 403
  run_script scan
  [ "$status" -eq 0 ]
  contains "$stderr" "warning"
  contains "$stderr" "403"
}

@test "scan errors fail when blocking" {
  start_harbor "$CLEAN" --scan-status 403
  INPUT_BLOCK_ON=critical run_script scan
  [ "$status" -eq 1 ]
  contains "$stderr" "403"
}

@test "scan rejects an invalid digest or block_on" {
  INPUT_DIGEST=latest run_script scan
  [ "$status" -eq 1 ]
  INPUT_BLOCK_ON=high run_script scan
  [ "$status" -eq 1 ]
  contains "$stderr" "high"
}

@test "scan never prints the registry password" {
  start_harbor "$CRITICAL_FIXABLE"
  run_script scan
  [ "$status" -eq 0 ]
  excludes "$output$stderr" "s3cr3t"
}
