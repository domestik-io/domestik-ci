#!/usr/bin/env bash
# Bibliothèque commune des scripts de composants du catalogue Domestik.
# À sourcer en tête de chaque script :
#   # shellcheck source=scripts/lib.sh
#   . "$(dirname "$0")/lib.sh"
#
# Les scripts lisent leur configuration dans les variables DOMESTIK_* posées par l'opérateur
# (DOMESTIK_REGISTRY, DOMESTIK_IMAGE, DOMESTIK_REGISTRY_USER, DOMESTIK_REGISTRY_PASSWORD,
# DOMESTIK_CONFIG_REPO, DOMESTIK_CONFIG_TOKEN, DOMESTIK_RELEASE_TOKEN) et dans leurs entrées.
# Aucune fonction n'affiche la valeur d'une variable : certaines sont des secrets.

set -euo pipefail

# log MESSAGE… : une ligne préfixée sur stderr (stdout reste réservé aux sorties du composant).
log() {
  printf '[domestik] %s\n' "$*" >&2
}

# die MESSAGE… : message d'erreur sur stderr, puis sortie en code 1.
die() {
  printf '[domestik] ERREUR: %s\n' "$*" >&2
  exit 1
}

# need_env NOM… : échoue si une variable est absente ou vide (nomme la variable, jamais sa valeur).
need_env() {
  local name
  for name in "$@"; do
    [ -n "${!name:-}" ] || die "variable ${name} absente ou vide"
  done
}

# need_cmd COMMANDE… : échoue si une commande n'est pas dans le PATH.
need_cmd() {
  local cmd
  for cmd in "$@"; do
    command -v "$cmd" >/dev/null 2>&1 || die "commande ${cmd} introuvable dans le PATH"
  done
}
