# lint

## Rôle

Lance le linter de la stack du dépôt, s'il est configuré ; sinon le job réussit sans rien faire (le message « no linter configured » l'indique). Job `domestik:lint`, à côté des tests.

| Stack | Commande par défaut | Condition |
|---|---|---|
| `node` | `npm ci` (ou `npm install` sans `package-lock.json`), puis `npm run lint --if-present` | — |
| `python` | installation des dépendances (`requirements.txt` ou `pyproject.toml`, puis `requirements-dev.txt` s'il existe), puis `python -m ruff check .` | `ruff` déclaré dans `requirements*.txt` ou `pyproject.toml` |
| `php` | `composer install`, puis `composer run-script lint` | script `lint` défini dans `composer.json` |
| `go` | `go vet ./...` | — |

| Stack | Détectée par | Image (GitLab et GitHub) |
|---|---|---|
| `go` | `go.mod` | `golang:1.26` |
| `php` | `composer.json` | `composer:2` |
| `python` | `requirements.txt` ou `pyproject.toml` | `python:3.12` |
| `node` | `package.json` | `node:22` |

L'ordre de détection départage les dépôts mixtes : un projet Laravel (`composer.json` et `package.json`) est détecté `php`.

## Entrées

| Nom | Type | Défaut | Description |
|---|---|---|---|
| `stage` | string | `test` | GitLab seulement : stage du job `domestik:lint`. |
| `stack` | `auto` \| `node` \| `python` \| `php` \| `go` | `auto` | Stack du dépôt ; `auto` la détecte. |
| `script` | string | vide | Commande qui remplace le lint par défaut, exécutée par `sh -e` dans `path`. |
| `image` | string | vide | Image du job ; vide pour l'image de la stack (tableau ci-dessus). |
| `path` | string | `.` | Dossier du dépôt où tourne le composant : la stack y est détectée et toutes les commandes y sont lancées, `script` compris. |

`path` est un chemin relatif à la racine du dépôt (lettres, chiffres, `.`, `_`, `-` et `/`, sans segment `.` ni `..`, 255 caractères au plus). Un dossier absent, ou qu'un lien symbolique fait sortir du dépôt, fait échouer le job. Limite : le lockfile doit être dans `path` (il n'est pas cherché à la racine), et seul npm est géré (DOM-109). Sur GitLab, donner à `path` le dossier réel, pas un lien symbolique : `rules:exists` ne suit pas les liens.

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/lint@1
    inputs:
      path: apps/web
```

## Sorties

Aucune. Le job échoue si la commande échoue.

## Variables et secrets

Aucune lue. Le composant retire au contraire de son environnement, avant toute commande (installation des dépendances, linter, entrée `script`), les secrets posés par l'opérateur : `DOMESTIK_REGISTRY_USER`, `DOMESTIK_REGISTRY_PASSWORD`, `DOMESTIK_CONFIG_USER`, `DOMESTIK_CONFIG_TOKEN` et `DOMESTIK_RELEASE_TOKEN`. Ces commandes exécutent du code tiers (scripts `postinstall` de npm, `setup.py`, scripts Composer) qui ne doit lire aucun jeton de déploiement. Sur GitHub, l'action ne les transmet déjà pas au conteneur du job.

Sur GitLab, un job `domestik:lint` surchargé par son nom avec une clé `script:` remplace aussi ce retrait : passez plutôt par l'entrée `script`.

## Exemple GitLab

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/lint@1
```

## Exemple GitHub

```yaml github
name: ci
on: push
jobs:
  lint:
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@v5
      - uses: domestik-io/domestik-ci/actions/lint@v1
```

## Surcharger

Changer la commande ou l'image par les entrées :

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/lint@1
    inputs:
      script: npm run lint -- --max-warnings=0
      image: node:24
```

Sur GitLab, le job peut aussi être surchargé par son nom, `domestik:lint` : les clés redéfinies dans votre fichier remplacent celles du composant (ici, un service et un délai) :

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/lint@1
"domestik:lint":
  timeout: 20m
  services:
    - postgres:17
```

Pour le remplacer entièrement, retirez l'include et écrivez votre propre job. Voir [le guide de surcharge](../guide-surcharge.md).

## Compatibilité

| Plateforme | Support | Notes |
|---|---|---|
| GitLab Domestik | oui | runner Domestik, sous gVisor |
| GitLab du client | oui | `include: remote:` d'une version publiée ; runner du client avec exécuteur Docker ou Kubernetes |
| GitHub | oui | runner avec Docker, étape lancée sur l'hôte du runner (pas dans un job `container:`) ; runners hébergés par GitHub : oui |
| Gitea / Forgejo | non pris en charge | Domestik ne met en place la CI que sur GitLab et GitHub ; les actions ne sont pas vérifiées sur Forgejo Actions |
