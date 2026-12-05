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

# Assertions sûres partout. bash ignore set -e pour une commande niée par « ! », et bash 3.2
# (macOS) l'ignore aussi pour [[ ]] : ces formes ne font échouer un test que placées en dernier.
# Les tests n'utilisent donc ni « ! » en tête de ligne ni [[ ]] (vérifié par make bats-lint),
# mais ces fonctions, qui renvoient un code d'erreur et font échouer le test où qu'elles soient.

# not_called PATTERN : échoue si une ligne de $CALLS correspond à l'expression régulière étendue.
not_called() {
  if grep -Eq -- "$1" "$CALLS"; then
    printf 'appel inattendu (%s) :\n%s\n' "$1" "$(cat "$CALLS")" >&2
    return 1
  fi
}

# contains TEXTE MORCEAU : échoue si TEXTE ne contient pas MORCEAU (comparaison littérale).
contains() {
  case "$1" in
    *"$2"*) return 0 ;;
  esac
  printf 'attendu : « %s » dans :\n%s\n' "$2" "$1" >&2
  return 1
}

# excludes TEXTE MORCEAU : échoue si TEXTE contient MORCEAU (comparaison littérale).
excludes() {
  case "$1" in
    *"$2"*)
      printf 'inattendu : « %s » dans :\n%s\n' "$2" "$1" >&2
      return 1
      ;;
  esac
}

# start_registry : registre OCI en mémoire (crane registry serve) sur un port libre, pour les
# tests d'un fichier (setup_file). Exporte REG (hôte:port). stop_registry dans teardown_file.
start_registry() {
  command -v crane >/dev/null || skip "crane absent"
  local port
  port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
  crane registry serve --address "127.0.0.1:$port" >"$BATS_FILE_TMPDIR/registry.log" 2>&1 &
  echo $! >"$BATS_FILE_TMPDIR/registry.pid"
  for _ in $(seq 50); do curl -fsS "http://127.0.0.1:$port/v2/" >/dev/null 2>&1 && break; sleep 0.1; done
  export REG="127.0.0.1:$port"
}

stop_registry() {
  if [ -f "$BATS_FILE_TMPDIR/registry.pid" ]; then
    kill "$(cat "$BATS_FILE_TMPDIR/registry.pid")" 2>/dev/null || true
  fi
}

# git_identity : auteur et committer git des dépôts de test, sans dépendre de la config du poste.
git_identity() {
  export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
  export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig" GIT_CONFIG_NOSYSTEM=1
  printf '[init]\n\tdefaultBranch = main\n' >"$GIT_CONFIG_GLOBAL"
}
