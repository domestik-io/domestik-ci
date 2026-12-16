# Aides communes des tests bats. Chaque test charge ce fichier avec : load helpers/common
#
# Les scripts tournent sous $DOMESTIK_TEST_SHELL (défaut : sh). La CI les passe aussi sous
# « busybox sh », le shell des images kaniko et crane (-debug).

bats_require_minimum_version 1.5.0

ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
SCRIPTS="$ROOT/scripts"
SH="${DOMESTIK_TEST_SHELL:-sh}"

# common_setup : répertoire de travail vierge, stubs en tête du PATH, aucune entrée ni
# variable DOMESTIK_* héritée de l'environnement du développeur, ni variable de la CI qui lance
# les tests (GITHUB_ACTIONS, GITLAB_CI, CI, GITHUB_*, CI_*, GH_TOKEN, GH_REPO, GL_TOKEN…) : les
# scripts en déduisent la plateforme et ses API. Les tests qui en ont besoin les posent eux-mêmes.
common_setup() {
  WORK="$BATS_TEST_TMPDIR/work"
  STUBS="$BATS_TEST_TMPDIR/stubs"
  CALLS="$BATS_TEST_TMPDIR/calls"
  mkdir -p "$WORK" "$STUBS"
  : >"$CALLS"
  export CALLS
  export PATH="$STUBS:$PATH"
  local v
  for v in $(env | grep -oE '^((INPUT|DOMESTIK|GITHUB|GITLAB|CI|RUNNER|ACTIONS|GITEA|FORGEJO)_[A-Za-z0-9_]*|CI|GITLAB_CI|GITHUB_ACTIONS|GH_TOKEN|GH_HOST|GH_REPO|GH_ENTERPRISE_TOKEN|GITHUB_TOKEN|GL_TOKEN)=' | tr -d =); do
    unset "$v"
  done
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

# fake_api : installe le faux curl (test/helpers/fake_curl.sh, API GitLab simulée) dans les stubs.
# Réponses posées avec api_response ; sans réponse, 404.
fake_api() {
  export FAKE_API="$BATS_TEST_TMPDIR/api"
  mkdir -p "$FAKE_API"
  cp "$BATS_TEST_DIRNAME/helpers/fake_curl.sh" "$STUBS/curl"
  chmod +x "$STUBS/curl"
}

# api_response MÉTHODE CHEMIN CODE [CORPS] : réponse du faux curl pour MÉTHODE sur CHEMIN (chemin
# de l'URL, sans la requête), par exemple : api_response GET /api/v4/projects/42/merge_requests 200 '[]'
api_response() {
  printf '%s\n%s\n' "$3" "${4:-{\}}" >"$FAKE_API/$1 $(printf '%s' "$2" | tr '/' '_')"
}

# client_repo : dépôt du client dans $WORK (branche main, un commit initial), avec un dépôt nu
# $ORIGIN comme origin. Exporte ORIGIN.
client_repo() {
  git_identity
  export ORIGIN="$BATS_TEST_TMPDIR/origin.git"
  git init -q --bare "$ORIGIN"
  git init -q .
  git remote add origin "$ORIGIN"
  echo 'app' >app.txt
  git add app.txt
  git commit -qm 'chore: initial commit'
  git push -q origin HEAD:refs/heads/main
}

# commit MESSAGE : commit vide avec ce message (le contenu n'importe pas au changelog).
commit() {
  git commit -q --allow-empty -m "$1"
}

# SECRET_VARS : variables secrètes posées par l'opérateur, que lint et test retirent avant toute
# commande du client.
SECRET_VARS="DOMESTIK_REGISTRY_USER DOMESTIK_REGISTRY_PASSWORD DOMESTIK_CONFIG_USER DOMESTIK_CONFIG_TOKEN DOMESTIK_RELEASE_TOKEN"

# export_secrets : exporte chaque variable de SECRET_VARS avec une valeur reconnaissable
# (secret-value-<NOM>), et DOMESTIK_REGISTRY (non secret) en témoin.
export_secrets() {
  local v
  for v in $SECRET_VARS; do export "$v=secret-value-$v"; done
  export DOMESTIK_REGISTRY=registry.example.com
}

# env_dump_stub NOM : commande factice qui enregistre l'appel et ajoute son environnement à
# $BATS_TEST_TMPDIR/env.dump.
env_dump_stub() {
  stub_script "$1" 'env >>"$ENV_DUMP"; exit 0'
  export ENV_DUMP="$BATS_TEST_TMPDIR/env.dump"
  : >"$ENV_DUMP"
}

# assert_no_secret : échoue si une valeur de SECRET_VARS figure dans $ENV_DUMP, ou si le dump est
# vide (la commande du client n'a pas tourné).
assert_no_secret() {
  [ -s "$ENV_DUMP" ] || { echo "env.dump vide : la commande du client n'a pas tourné" >&2; return 1; }
  local v leaked=
  for v in $SECRET_VARS; do
    if grep -qF "secret-value-$v" "$ENV_DUMP"; then leaked="$leaked $v"; fi
  done
  [ -z "$leaked" ] || { echo "secrets visibles par la commande du client :$leaked" >&2; return 1; }
}
