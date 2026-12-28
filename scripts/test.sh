#!/bin/sh
# shellcheck shell=sh
# Composant test : lance les tests de la stack du dépôt.
#
# Entrées : stack (auto|node|python|php|go, défaut auto), script (remplace la commande par défaut),
# path (dossier du dépôt où tourner, défaut . ; la stack y est détectée, le lockfile y est cherché).
# Commandes par défaut :
#   node    npm ci (npm install sans package-lock.json), puis npm test
#   python  pip install -r requirements.txt (pip install . avec seulement pyproject.toml), puis
#           pip install -r requirements-dev.txt s'il existe, puis pytest
#   php     composer install, puis vendor/bin/phpunit
#   go      go test ./...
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

stack="$(resolve_stack)"
log "testing the $stack stack"
case "$stack" in
  node)
    if [ -f package-lock.json ]; then npm ci; else npm install; fi
    npm test
    ;;
  python)
    if [ -f requirements.txt ]; then
      pip install -r requirements.txt
    elif [ -f pyproject.toml ]; then
      pip install .
    fi
    # Outils de développement (pytest, ruff) séparés des dépendances d'exécution.
    if [ -f requirements-dev.txt ]; then pip install -r requirements-dev.txt; fi
    pytest
    ;;
  php)
    composer install --no-interaction --no-progress
    vendor/bin/phpunit
    ;;
  go)
    go test ./...
    ;;
esac
