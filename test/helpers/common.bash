# Aides communes des tests bats. Chaque test charge ce fichier avec : load helpers/common
#
# Les scripts tournent sous $DOMESTIK_TEST_SHELL (défaut : sh). La CI les passe aussi sous
# « busybox sh », le shell des images kaniko et crane (-debug).

bats_require_minimum_version 1.5.0

ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
SCRIPTS="$ROOT/scripts"
SH="${DOMESTIK_TEST_SHELL:-sh}"

# common_setup : répertoire de travail vierge, stubs en tête du PATH, aucune entrée ni
# variable DOMESTIK_* héritée de l'environnement du développeur.
common_setup() {
  WORK="$BATS_TEST_TMPDIR/work"
  STUBS="$BATS_TEST_TMPDIR/stubs"
  CALLS="$BATS_TEST_TMPDIR/calls"
  mkdir -p "$WORK" "$STUBS"
  : >"$CALLS"
  export CALLS
  export PATH="$STUBS:$PATH"
  local v
  for v in $(env | grep -oE '^(INPUT|DOMESTIK)_[A-Z0-9_]*=' | tr -d =); do unset "$v"; done
  cd "$WORK"
}

# stub NOM [CODE] : commande factice qui enregistre « NOM args… » dans $CALLS et sort en CODE.
stub() {
  local name="$1" code="${2:-0}"
  printf '#!/bin/sh\nprintf "%%s\\n" "%s${*:+ $*}" >>"$CALLS"\nexit %s\n' "$name" "$code" >"$STUBS/$name"
  chmod +x "$STUBS/$name"
}

# stub_script NOM CORPS : commande factice dont le corps (sh) est fourni ; elle enregistre aussi l'appel.
stub_script() {
  local name="$1" body="$2"
  printf '#!/bin/sh\nprintf "%%s\\n" "%s${*:+ $*}" >>"$CALLS"\n%s\n' "$name" "$body" >"$STUBS/$name"
  chmod +x "$STUBS/$name"
}

# run_script NOM : lance scripts/NOM.sh sous $SH, stdout et stderr séparés.
run_script() {
  run --separate-stderr $SH "$SCRIPTS/$1.sh"
}

# called PATTERN : vrai si une ligne de $CALLS correspond à l'expression régulière étendue.
called() {
  grep -Eq -- "$1" "$CALLS"
}
