#!/bin/sh
# shellcheck shell=sh
# Bibliothèque commune des scripts de composants du catalogue Domestik.
#
# sh POSIX : les scripts tournent aussi dans les images kaniko et crane (-debug), qui n'ont que
# le sh de busybox. À sourcer en tête de chaque script, sur cette ligne exacte (la génération des
# composants GitLab la remplace par le contenu de ce fichier) :
#   . "$(dirname "$0")/lib.sh"
#
# Entrées : variables INPUT_<NOM> (GitLab : variables du job ; GitHub : env de l'action).
# Configuration : variables DOMESTIK_* posées par l'opérateur (DOMESTIK_REGISTRY, DOMESTIK_IMAGE,
# DOMESTIK_REGISTRY_USER, DOMESTIK_REGISTRY_PASSWORD, DOMESTIK_CONFIG_REPO, DOMESTIK_CONFIG_TOKEN,
# DOMESTIK_RELEASE_TOKEN). Aucune fonction n'affiche la valeur d'une variable : certaines sont
# des secrets.
# Sorties : stdout est réservé à la valeur produite par le composant ; les messages vont sur stderr.

set -eu
# pipefail : busybox sh et bash l'ont, pas tous les sh (dash < 0.5.13). POSIX 2024 l'a ajouté ;
# Les versions de shellcheck antérieures à 0.11 le signalent encore.
# shellcheck disable=SC3040
if (set -o pipefail) 2>/dev/null; then set -o pipefail; fi

# log MESSAGE… : une ligne préfixée sur stderr.
log() {
  printf '[domestik] %s\n' "$*" >&2
}

# die MESSAGE… : message d'erreur sur stderr, puis sortie en code 1.
die() {
  printf '[domestik] ERREUR: %s\n' "$*" >&2
  exit 1
}

# _valid_name NOM : vrai si NOM est un nom de variable sûr ([A-Za-z_][A-Za-z0-9_]*).
_valid_name() {
  case "$1" in
    '' | [0-9]* | *[!A-Za-z0-9_]*) return 1 ;;
  esac
}

# _value NOM : affiche la valeur de la variable NOM (vide si absente).
_value() {
  _valid_name "$1" || die "nom de variable invalide : $1"
  eval "printf '%s' \"\${$1:-}\""
}

# need_env NOM… : échoue si une variable est absente ou vide (nomme la variable, jamais sa valeur).
need_env() {
  for _name in "$@"; do
    _valid_name "$_name" || die "nom de variable invalide : $_name"
    [ -n "$(_value "$_name")" ] || die "variable ${_name} absente ou vide"
  done
}

# need_cmd COMMANDE… : échoue si une commande n'est pas dans le PATH.
need_cmd() {
  for _cmd in "$@"; do
    command -v "$_cmd" >/dev/null 2>&1 || die "commande ${_cmd} introuvable dans le PATH"
  done
}

# input NOM [DÉFAUT] : valeur de l'entrée NOM (variable INPUT_<NOM en majuscules>). Sans défaut,
# une entrée vide est une erreur.
input() {
  _var="INPUT_$(printf '%s' "$1" | tr '[:lower:]-' '[:upper:]_')"
  _val="$(_value "$_var")"
  if [ -z "$_val" ]; then
    [ "$#" -ge 2 ] || die "entrée $1 obligatoire ($_var vide)"
    _val="$2"
  fi
  printf '%s\n' "$_val"
}

# output NOM VALEUR : publie une sortie du composant dans $DOMESTIK_OUTPUT, s'il est posé.
#   GitHub ($GITHUB_OUTPUT) : nom=valeur
#   GitLab (DOMESTIK_OUTPUT_FORMAT=dotenv, artifacts:reports:dotenv) : DOMESTIK_<NOM>=valeur
output() {
  [ -n "${DOMESTIK_OUTPUT:-}" ] || return 0
  if [ "${DOMESTIK_OUTPUT_FORMAT:-}" = dotenv ]; then
    printf 'DOMESTIK_%s=%s\n' "$(printf '%s' "$1" | tr '[:lower:]-' '[:upper:]_')" "$2" >>"$DOMESTIK_OUTPUT"
  else
    printf '%s=%s\n' "$1" "$2" >>"$DOMESTIK_OUTPUT"
  fi
}

# detect_stack : stack du répertoire courant. L'ordre départage les dépôts mixtes (Laravel a un
# package.json pour ses assets) : go.mod, composer.json, requirements.txt/pyproject.toml,
# package.json.
detect_stack() {
  if [ -f go.mod ]; then
    echo go
  elif [ -f composer.json ]; then
    echo php
  elif [ -f requirements.txt ] || [ -f pyproject.toml ]; then
    echo python
  elif [ -f package.json ]; then
    echo node
  else
    die "stack non reconnue : ni go.mod, ni composer.json, ni requirements.txt/pyproject.toml, ni package.json (entrée stack ou script)"
  fi
}

# resolve_stack : entrée stack (auto|node|python|php|go), auto résolu par detect_stack.
resolve_stack() {
  _stack="$(input stack auto)"
  case "$_stack" in
    auto) detect_stack ;;
    node | python | php | go) echo "$_stack" ;;
    *) die "stack inconnue : $_stack (auto, node, python, php ou go)" ;;
  esac
}

# registry_auth DIR : écrit DIR/config.json (0600), identifiants de DOMESTIK_REGISTRY pour crane,
# kaniko et lifecycle. Le mot de passe ne passe que par des builtins (printf) et des pipes.
registry_auth() {
  need_env DOMESTIK_REGISTRY DOMESTIK_REGISTRY_USER DOMESTIK_REGISTRY_PASSWORD
  mkdir -p "$1"
  _auth="$(printf '%s:%s' "$DOMESTIK_REGISTRY_USER" "$DOMESTIK_REGISTRY_PASSWORD" | base64 | tr -d '\n')"
  (
    umask 077
    printf '{"auths":{"%s":{"auth":"%s"}}}\n' "$DOMESTIK_REGISTRY" "$_auth" >"$1/config.json"
  )
  _auth=
}

# valid_tag TAG : échoue si TAG n'est pas un tag d'image valide ([A-Za-z0-9_][A-Za-z0-9_.-]{0,127}).
valid_tag() {
  case "$1" in
    [A-Za-z0-9_]*) ;;
    *) die "tag invalide : $1" ;;
  esac
  case "$1" in
    *[!A-Za-z0-9_.-]*) die "tag invalide : $1" ;;
  esac
  [ "${#1}" -le 128 ] || die "tag invalide (plus de 128 caractères)"
}

# valid_digest DIGEST : échoue si DIGEST n'est pas de la forme sha256:<64 hexa>.
valid_digest() {
  _hex="${1#sha256:}"
  case "$1:${#_hex}" in
    sha256:*:64) ;;
    *) die "digest invalide : $1" ;;
  esac
  case "$_hex" in
    *[!0-9a-f]*) die "digest invalide : $1" ;;
  esac
}

# ensure_pkgs COMMANDE… : installe avec apk (image alpine des jobs) les commandes absentes, du
# même nom que leur paquet ; ne fait rien hors alpine. need_cmd vérifie ensuite.
ensure_pkgs() {
  _missing=
  for _cmd in "$@"; do
    command -v "$_cmd" >/dev/null 2>&1 || _missing="$_missing $_cmd"
  done
  if [ -n "$_missing" ] && command -v apk >/dev/null 2>&1; then
    log "installation de$_missing (apk)"
    # shellcheck disable=SC2086 # liste de paquets, découpée exprès
    apk add --no-cache --quiet $_missing >&2
  fi
  need_cmd "$@"
}

# run_user_script : exécute l'entrée script (commande du client) dans un sh -e.
run_user_script() {
  log "commande personnalisée : $1"
  sh -ec "$1"
}

# trust_cwd : déclare le répertoire courant sûr pour git. Dans le conteneur d'un job GitHub, le
# dépôt appartient à l'utilisateur du runner, pas à root : sans cela git refuse toute commande
# (« dubious ownership »).
trust_cwd() {
  git config --global --add safe.directory "$(pwd)" 2>/dev/null || true
}
