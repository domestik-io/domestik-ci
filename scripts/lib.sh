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
  printf '[domestik] error: %s\n' "$*" >&2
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
  _valid_name "$1" || die "invalid variable name: $1"
  eval "printf '%s' \"\${$1:-}\""
}

# need_env NOM… : échoue si une variable est absente ou vide (nomme la variable, jamais sa valeur).
need_env() {
  for _name in "$@"; do
    _valid_name "$_name" || die "invalid variable name: $_name"
    [ -n "$(_value "$_name")" ] || die "variable ${_name} is unset or empty"
  done
}

# need_cmd COMMANDE… : échoue si une commande n'est pas dans le PATH.
need_cmd() {
  for _cmd in "$@"; do
    command -v "$_cmd" >/dev/null 2>&1 || die "command ${_cmd} not found in PATH"
  done
}

# input NOM [DÉFAUT] : valeur de l'entrée NOM (variable INPUT_<NOM en majuscules>). Sans défaut,
# une entrée vide est une erreur.
input() {
  _var="INPUT_$(printf '%s' "$1" | tr '[:lower:]-' '[:upper:]_')"
  _val="$(_value "$_var")"
  if [ -z "$_val" ]; then
    [ "$#" -ge 2 ] || die "input $1 is required ($_var is empty)"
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
    die "stack not recognized: none of go.mod, composer.json, requirements.txt/pyproject.toml, package.json found (set the stack or script input)"
  fi
}

# setting NOM [DÉFAUT] : entrée path, context, dockerfile ou strategy. Sur GitLab, les entrées d'un
# flow arrivent en DOMESTIK_INPUT_<NOM> : les INPUT_<NOM> restent au client, qui les posait avant.
#   context, dockerfile, strategy : INPUT_<NOM> non vide, sinon DOMESTIK_INPUT_<NOM>, sinon DÉFAUT.
#   path, nom nouveau qu'un client peut employer pour autre chose : DOMESTIK_INPUT_PATH seul dès
#   qu'il est défini, même vide ; sinon (GitHub) INPUT_PATH.
setting() {
  _name="$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')"
  _set="$(_value "INPUT_$_name")"
  if [ "$1" = path ] && [ -n "${DOMESTIK_INPUT_PATH+set}" ]; then _set=; fi
  [ -n "$_set" ] || _set="$(_value "DOMESTIK_INPUT_$_name")"
  printf '%s\n' "${_set:-${2:-}}"
}

# resolve_stack : entrée stack (auto|node|python|php|go), auto résolu par detect_stack.
resolve_stack() {
  _stack="$(input stack auto)"
  case "$_stack" in
    auto) detect_stack ;;
    node | python | php | go) echo "$_stack" ;;
    *) die "unknown stack: $_stack (auto, node, python, php or go)" ;;
  esac
}

# --- Chemins donnés au dépôt du client (path, context, dockerfile). Le répertoire courant est la
# racine du dépôt. Un chemin peut commencer par « - » : devant cd et dirname, il est précédé de « ./ ».

# _physical CHEMIN : chemin réel (liens symboliques suivis, chaînes comprises) de CHEMIN, ou de sa
# plus longue partie existante. Échoue sur une boucle de liens.
_physical() {
  _p="$1"
  case "$_p" in
    /*) ;;
    *) _p="./$_p" ;;
  esac
  _hops=0
  while :; do
    while [ ! -e "$_p" ] && [ ! -L "$_p" ]; do _p="$(dirname "$_p")"; done
    if [ -d "$_p" ]; then
      (CDPATH='' cd -P -- "$_p" && pwd -P)
      return
    fi
    _dir="$(CDPATH='' cd -P -- "$(dirname "$_p")" && pwd -P)" || return 1
    if [ ! -L "$_p" ]; then
      printf '%s/%s\n' "$_dir" "${_p##*/}"
      return
    fi
    _hops=$((_hops + 1))
    [ "$_hops" -le 40 ] || return 1
    _target="$(readlink "$_p")" || return 1
    case "$_target" in
      /*) _p="$_target" ;;
      *) _p="$_dir/$_target" ;;
    esac
  done
}

# inside_repo CHEMIN : vrai si CHEMIN, liens suivis, reste dans le dépôt.
inside_repo() {
  _repo="$(pwd -P)"
  _real="$(_physical "$1")" || return 1
  case "$_real" in
    "$_repo" | "$_repo"/*) ;;
    *) return 1 ;;
  esac
}

# check_path CHEMIN : entrée path, avec les mêmes règles que le CEL de domestik-api : « . », ou des
# segments [A-Za-z0-9._-] séparés par « / », sans segment « . » ni « .. », 255 caractères au plus ;
# un dossier du dépôt, qu'aucun lien symbolique ne fait sortir.
check_path() {
  _bad="input path must stay inside the repository: $1"
  if [ "$1" != . ]; then
    case "$1" in
      '' | /* | */ | *//* | *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._/-]*)
        die "$_bad (relative path of letters, digits, '.', '_', '-' and '/')"
        ;;
    esac
    case "/$1/" in
      */./* | */../*) die "$_bad ('.' and '..' segments are not allowed)" ;;
    esac
    [ "${#1}" -le 255 ] || die "$_bad (255 characters at most)"
  fi
  [ -d "./$1" ] || die "path not found: $1"
  inside_repo "$1" || die "$_bad (a symbolic link leads outside)"
}

# enter_path : se place dans le dossier de l'entrée path (défaut « . », la racine).
enter_path() {
  _path="$(setting path .)"
  check_path "$_path"
  if [ "$_path" != . ]; then
    log "working directory: $_path"
    CDPATH='' cd -- "./$_path"
  fi
}

# _check_loose NOM CHEMIN : entrées context et dockerfile. Leurs formes publiées depuis 1.0 (./app,
# app/, chemin absolu) restent acceptées, sans segment « .. » et sans sortir du dépôt.
_check_loose() {
  case "/$2/" in
    */../*) die "input $1 must stay inside the repository: $2 ('..' segments are not allowed)" ;;
  esac
  inside_repo "$2" || die "input $1 must stay inside the repository: $2 leads outside"
}

# build_inputs [MONTAGE] : entrées du build, communes à build.sh et à gh-run.sh. Pose build_path,
# build_context, build_dockerfile et build_strategy (dockerfile ou buildpack, auto résolu). Un
# context vide vaut path, un dockerfile vide <path>/Dockerfile. MONTAGE : préfixe des chemins
# absolus écrits pour le conteneur (gh-run.sh vérifie sur l'hôte du runner).
build_inputs() {
  build_path="$(setting path .)"
  check_path "$build_path"
  build_context="$(setting context "$build_path")"
  _dockerfile=Dockerfile
  if [ "$build_path" != . ]; then _dockerfile="$build_path/Dockerfile"; fi
  build_dockerfile="$(setting dockerfile "$_dockerfile")"
  if [ -n "${1:-}" ]; then
    case "$build_context" in
      "$1") build_context=. ;;
      "$1"/*) build_context="${build_context#"$1"/}" ;;
    esac
    case "$build_dockerfile" in
      "$1"/*) build_dockerfile="${build_dockerfile#"$1"/}" ;;
    esac
  fi
  _check_loose context "$build_context"
  [ -d "$build_context" ] || die "build directory not found: $build_context"

  build_strategy="$(setting strategy auto)"
  case "$build_strategy" in
    auto | dockerfile) ;;
    buildpack) return 0 ;;
    *) die "unknown strategy: $build_strategy (auto, dockerfile or buildpack)" ;;
  esac
  _check_loose dockerfile "$build_dockerfile"
  if [ -f "$build_dockerfile" ]; then
    build_strategy=dockerfile
  elif [ "$build_strategy" = dockerfile ]; then
    die "dockerfile strategy, but Dockerfile not found: $build_dockerfile"
  # Un Dockerfile nommé et absent : erreur. Exception : INPUT_DOCKERFILE sans path, que les clients
  # du composant unitaire et de l'action posaient avant path, garde le repli sur les buildpacks.
  elif [ -n "$(setting dockerfile)" ] && { [ "$build_path" != . ] || [ -z "${INPUT_DOCKERFILE:-}" ]; }; then
    die "Dockerfile not found: $build_dockerfile (fix the path, or remove the dockerfile input to use the buildpacks)"
  elif [ "$build_path" != . ] && [ "$(_physical "$build_context")" != "$(_physical "$build_path")" ]; then
    die "no Dockerfile found at $build_dockerfile, and the buildpacks would build the context $build_context instead of the path $build_path: add a Dockerfile or point to it with the dockerfile input, remove the context input so that the buildpacks build the path, or set strategy: buildpack to build the context on purpose"
  else
    build_strategy=buildpack
  fi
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
    *) die "invalid tag: $1" ;;
  esac
  case "$1" in
    *[!A-Za-z0-9_.-]*) die "invalid tag: $1" ;;
  esac
  [ "${#1}" -le 128 ] || die "invalid tag (longer than 128 characters)"
}

# valid_digest DIGEST : échoue si DIGEST n'est pas de la forme sha256:<64 hexa>.
valid_digest() {
  _hex="${1#sha256:}"
  case "$1:${#_hex}" in
    sha256:*:64) ;;
    *) die "invalid digest: $1" ;;
  esac
  case "$_hex" in
    *[!0-9a-f]*) die "invalid digest: $1" ;;
  esac
}

# ensure_pkgs COMMANDE[:PAQUET]… : installe avec apk (image alpine des jobs) les commandes
# absentes ; PAQUET vaut COMMANDE s'il est omis (gh:github-cli). Ne fait rien hors alpine.
# need_cmd vérifie ensuite.
ensure_pkgs() {
  _missing=
  _cmds=
  for _spec in "$@"; do
    _cmd="${_spec%%:*}"
    _cmds="$_cmds $_cmd"
    command -v "$_cmd" >/dev/null 2>&1 || _missing="$_missing ${_spec#*:}"
  done
  if [ -n "$_missing" ] && command -v apk >/dev/null 2>&1; then
    log "installing$_missing (apk)"
    # shellcheck disable=SC2086 # liste de paquets, découpée exprès
    apk add --no-cache --quiet $_missing >&2
  fi
  # shellcheck disable=SC2086 # liste de commandes, découpée exprès
  need_cmd $_cmds
}

# drop_secrets : retire de l'environnement les secrets posés par l'opérateur
# (DOMESTIK_REGISTRY_USER, DOMESTIK_REGISTRY_PASSWORD, DOMESTIK_CONFIG_USER,
# DOMESTIK_CONFIG_TOKEN, DOMESTIK_RELEASE_TOKEN). lint et test l'appellent avant toute commande du
# client : installation des dépendances (postinstall npm, setup.py, scripts Composer), tests et
# entrée script exécutent du code tiers, qui ne doit lire aucun de ces jetons. Sur GitLab, toutes
# les variables CI/CD du projet sont dans l'environnement de chaque job.
drop_secrets() {
  unset DOMESTIK_REGISTRY_USER DOMESTIK_REGISTRY_PASSWORD DOMESTIK_CONFIG_USER \
    DOMESTIK_CONFIG_TOKEN DOMESTIK_RELEASE_TOKEN
}

# run_user_script : exécute l'entrée script (commande du client) dans un sh -e.
run_user_script() {
  log "custom command: $1"
  sh -ec "$1"
}

# trust_cwd : déclare le répertoire courant sûr pour git. Dans le conteneur d'un job GitHub, le
# dépôt appartient à l'utilisateur du runner, pas à root : sans cela git refuse toute commande
# (« dubious ownership »).
trust_cwd() {
  git config --global --add safe.directory "$(pwd)" 2>/dev/null || true
}

# ci_platform : plateforme du job, gitlab ou github. DOMESTIK_PLATFORM l'impose (les actions
# GitHub la posent : gh-run.sh ne transmet pas les variables GITHUB_* au conteneur) ; sinon
# GITLAB_CI ou GITHUB_ACTIONS.
ci_platform() {
  if [ -n "${DOMESTIK_PLATFORM:-}" ]; then
    case "$DOMESTIK_PLATFORM" in
      gitlab | github) echo "$DOMESTIK_PLATFORM" ;;
      *) die "unknown DOMESTIK_PLATFORM: $DOMESTIK_PLATFORM (gitlab or github)" ;;
    esac
  elif [ -n "${GITLAB_CI:-}" ]; then
    echo gitlab
  elif [ -n "${GITHUB_ACTIONS:-}" ]; then
    echo github
  else
    die "unknown CI platform: neither GITLAB_CI nor GITHUB_ACTIONS is set (set DOMESTIK_PLATFORM)"
  fi
}

# valid_component NOM : échoue si NOM n'est pas un nom de composant
# (^[a-z]([a-z0-9-]{0,18}[a-z0-9])?$). Il entre dans un chemin du repo de config.
valid_component() {
  case "$1" in
    [abcdefghijklmnopqrstuvwxyz]*) ;;
    *) die "invalid component: $1" ;;
  esac
  case "$1" in
    *[!abcdefghijklmnopqrstuvwxyz0123456789-]* | *-) die "invalid component: $1 (lowercase letters, digits and hyphens)" ;;
  esac
  [ "${#1}" -le 20 ] || die "invalid component: $1 (20 characters at most)"
}

# env_dir COMPONENT ENV : dossier de l'environnement dans le repo de config,
# components/<c>/envs/<e>, ou envs/<e> sans composant.
env_dir() {
  if [ -n "$1" ]; then
    printf 'components/%s/envs/%s\n' "$1" "$2"
  else
    printf 'envs/%s\n' "$2"
  fi
}

# check_component_dir REPO COMPONENT : échoue si le clone REPO du repo de config n'a pas le dossier
# du composant, ou si aucun composant n'est donné alors que le repo en a.
check_component_dir() {
  if [ -n "$2" ]; then
    [ -d "$1/components/$2" ] || die "component $2 not found in the config repo (components/$2/ missing)"
  elif [ -d "$1/components" ]; then
    die "the config repo has components/: set DOMESTIK_COMPONENT"
  fi
}

# valid_version VERSION : échoue si VERSION n'est pas de la forme x.y.z (entiers sans zéro initial).
valid_version() {
  case "$1" in
    *.*.*.*) die "invalid version: $1 (x.y.z expected)" ;;
    *.*.*) ;;
    *) die "invalid version: $1 (x.y.z expected)" ;;
  esac
  _r="${1#*.}"
  for _part in "${1%%.*}" "${_r%%.*}" "${_r#*.}"; do
    case "$_part" in
      '' | *[!0-9]* | 0?*) die "invalid version: $1 (x.y.z expected)" ;;
    esac
  done
}

# release_auth DIR : prépare les appels authentifiés avec DOMESTIK_RELEASE_TOKEN (secret).
#   GitLab : DIR/curl.cfg (0600), en-tête PRIVATE-TOKEN lu par curl -K ; le jeton n'est jamais
#            sur une ligne de commande ;
#   GitHub : GH_TOKEN exporté pour gh, GH_HOST si INPUT_SERVER_URL n'est pas github.com.
release_auth() {
  need_env DOMESTIK_RELEASE_TOKEN
  case "$(ci_platform)" in
    gitlab)
      need_env CI_API_V4_URL CI_PROJECT_ID
      mkdir -p "$1"
      (
        umask 077
        printf 'header = "PRIVATE-TOKEN: %s"\n' "$DOMESTIK_RELEASE_TOKEN" >"$1/curl.cfg"
      )
      ;;
    github)
      GH_TOKEN="$DOMESTIK_RELEASE_TOKEN"
      export GH_TOKEN
      _host="$(printf '%s' "${INPUT_SERVER_URL:-https://github.com}" | sed 's|^[a-z]*://||; s|[:/].*||')"
      if [ "$_host" != github.com ]; then
        GH_HOST="$_host"
        export GH_HOST
      fi
      ;;
  esac
}

# gitlab_api DIR MÉTHODE CHEMIN [FICHIER_JSON] : appel de l'API GitLab du projet
# ($CI_API_V4_URL/projects/$CI_PROJECT_ID/CHEMIN) avec DIR/curl.cfg (release_auth). Corps de la
# réponse dans DIR/body, code HTTP sur stdout (000 si curl échoue).
gitlab_api() {
  set -- "$1" "$2" "$CI_API_V4_URL/projects/$CI_PROJECT_ID/$3" "${4:-}"
  if [ -n "$4" ]; then
    curl -sS -K "$1/curl.cfg" -X "$2" -H 'Content-Type: application/json' --data "@$4" \
      -o "$1/body" -w '%{http_code}' "$3" || echo 000
  else
    curl -sS -K "$1/curl.cfg" -X "$2" -o "$1/body" -w '%{http_code}' "$3" || echo 000
  fi
}
