#!/bin/sh
# shellcheck shell=sh
# Composant lint : lance le linter de la stack s'il est configuré, sinon ne fait rien.
#
# Entrées : stack (auto|node|python|php|go, défaut auto), script (remplace la commande par défaut),
# path (dossier du dépôt où tourner, défaut . ; la stack y est détectée, le lockfile y est cherché).
# Commandes par défaut :
#   node    npm ci (npm install sans package-lock.json), puis npm run lint --if-present
#   python  si ruff est déclaré (requirements*.txt ou pyproject.toml) : installation des
#           dépendances (requirements.txt ou pyproject.toml, puis requirements-dev.txt s'il
#           existe), puis python -m ruff check .
#   php     si composer.json définit un script lint : composer install, puis composer run-script lint
#   go      go vet ./...
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

# Aucun secret de déploiement pour le code du client et de ses dépendances.
drop_secrets

# Tout le composant, commande du client comprise, tourne dans path.
enter_path

script="$(input script "")"
if [ -n "$script" ]; then
  run_user_script "$script"
  exit 0
fi

none() {
  log "no linter configured for the $1 stack: $2 (nothing to do)"
  exit 0
}

stack="$(resolve_stack)"
log "linting the $stack stack"
case "$stack" in
  node)
    if [ -f package-lock.json ]; then npm ci; else npm install; fi
    npm run lint --if-present
    ;;
  python)
    # Fichiers de dépendances présents, dans "$@" ; sans fichier, grep lirait l'entrée standard.
    set --
    for f in requirements*.txt pyproject.toml; do
      if [ -f "$f" ]; then set -- "$@" "$f"; fi
    done
    if [ "$#" -eq 0 ] || ! grep -Eiqs '(^|[^a-z0-9_-])ruff([^a-z0-9_-]|$)' "$@"; then
      none python "ruff is declared in neither requirements*.txt nor pyproject.toml"
    fi
    if [ -f requirements.txt ]; then
      pip install -r requirements.txt
    elif [ -f pyproject.toml ]; then
      pip install .
    fi
    # Outils de développement (pytest, ruff) séparés des dépendances d'exécution.
    if [ -f requirements-dev.txt ]; then pip install -r requirements-dev.txt; fi
    python -m ruff check .
    ;;
  php)
    scripts_list="$(mktemp)"
    composer run-script --list >"$scripts_list" 2>/dev/null || true
    has_lint=no
    if grep -Eq '^[[:space:]]*lint([[:space:]]|$)' "$scripts_list"; then has_lint=yes; fi
    rm -f "$scripts_list"
    [ "$has_lint" = yes ] || none php "composer.json defines no lint script"
    composer install --no-interaction --no-progress
    composer run-script lint
    ;;
  go)
    go vet ./...
    ;;
esac
