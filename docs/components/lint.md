# lint

## Rôle

Lance le linter de la stack du dépôt, s'il est configuré ; sinon le job réussit sans rien faire (le message « aucun linter configuré » l'indique). Job `domestik:lint`, à côté des tests.

| Stack | Commande par défaut | Condition |
|---|---|---|
| `node` | `npm ci` (ou `npm install` sans `package-lock.json`), puis `npm run lint --if-present` | — |
| `python` | installation des dépendances, puis `python -m ruff check .` | `ruff` déclaré dans `requirements*.txt` ou `pyproject.toml` |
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
| `script` | string | vide | Commande qui remplace le lint par défaut, exécutée par `sh -e` à la racine du dépôt. |
| `image` | string | vide | Image du job ; vide pour l'image de la stack (tableau ci-dessus). |

## Sorties

Aucune. Le job échoue si la commande échoue.

## Variables et secrets

Aucun.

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
| Gitea / Forgejo | non vérifié | actions GitHub (Forgejo Actions) ; act_runner en mode hôte (label `:host`) avec Docker. Le mode conteneur par défaut d'act_runner n'est pas pris en charge |
