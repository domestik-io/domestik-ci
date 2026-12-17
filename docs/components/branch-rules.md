# branch-rules

## Rôle

Vérifie le nom de la branche et la cible d'une MR/PR selon le flow, et publie le job de statut unique `domestik / status`. Jobs `domestik:branch-rules` (premier stage, `.pre`) et `domestik / status` (dernier stage, `.post`).

Règles du flow **Gitflow** :

| Cas | Accepté |
|---|---|
| nom de branche | `main`, `develop`, `feature/<nom>`, `release/x.y.z`, `hotfix/x.y.z`, `domestik/ci-setup`, `domestik/ci-flow` |
| MR vers `main` | depuis `release/x.y.z` ou `hotfix/x.y.z`, et depuis les branches de l'opérateur Domestik `domestik/ci-setup` (mise en place) et `domestik/ci-flow` (changement de flow) : leur merge n'est pas une release, rien n'est tagué ni déployé |
| MR vers `develop` | depuis `feature/*`, `release/*`, `hotfix/*` ou `main` (retour après une release) |
| MR vers `release/*` ou `hotfix/*` | depuis `feature/*` (correctifs de stabilisation) |

Toute autre branche ou MR fait échouer le job, avec la règle en clair (par exemple `merge request feature/login -> main refused: only release/x.y.z and hotfix/x.y.z branches (and the operator branches domestik/ci-setup, domestik/ci-flow) merge into main`). Le flow **Simple** n'impose aucun nom : le job réussit toujours.

Sur GitHub, `domestik / status` est le **seul check requis** déclaré dans les protections de branches. Sur GitLab, aucun check nommé n'est requis : la protection est le réglage du projet « le pipeline doit réussir », et tout job en échec bloque le merge. Le job `domestik / status` existe sur les deux plateformes, avec le même nom. Sur GitLab, il est au stage `.post` : il ne s'exécute que si tous les jobs précédents ont réussi, et le pipeline échoue sinon. Sur GitHub, les workflows de flow ont un job `status` (`if: always()`, `needs` sur tous les jobs) qui échoue si l'un d'eux a échoué ou a été annulé ; appelé depuis le job `domestik` du fichier du client, son check s'appelle `domestik / status`.

## Entrées

| Nom | Type | Défaut | Description |
|---|---|---|---|
| `stage` | string | `.pre` | GitLab seulement : stage du job `domestik:branch-rules`. |
| `flow` | string | `gitflow` | `gitflow` (noms et cibles vérifiés) ou `simple` (aucune règle). |
| `branch` | string | GitHub : `github.head_ref \|\| github.ref_name` | GitHub seulement : branche poussée, ou source de la PR. GitLab : `$CI_COMMIT_BRANCH` ou `$CI_MERGE_REQUEST_SOURCE_BRANCH_NAME`. |
| `target` | string | GitHub : `github.base_ref` | GitHub seulement : cible de la PR, vide pour un push. GitLab : `$CI_MERGE_REQUEST_TARGET_BRANCH_NAME`. |

## Sorties

Aucune. Le job échoue si la règle n'est pas respectée.

## Variables et secrets

Aucun.

## Exemple GitLab

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/branch-rules@1
    inputs:
      flow: gitflow
  - component: $CI_SERVER_FQDN/domestik/ci/test@1
```

## Exemple GitHub

```yaml github
name: ci
on:
  push:
  pull_request:
jobs:
  branch-rules:
    runs-on: ubuntu-24.04
    steps:
      - uses: domestik-io/domestik-ci/actions/branch-rules@v1
        with:
          flow: gitflow
```

## Surcharger

Autoriser en plus des branches `bugfix/*` : remplacer le job par sa propre règle, en gardant `domestik / status`, qui reste le check requis sur GitHub (sur GitLab, le pipeline doit réussir).

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/branch-rules@1
"domestik:branch-rules":
  rules:
    - if: $CI_COMMIT_BRANCH =~ /^bugfix\//
      when: never
    - when: on_success
```

Ne pas retirer `domestik / status` : sans lui, les protections de branches attendent un check qui n'arrive jamais. Voir [le guide de surcharge](../guide-surcharge.md).

## Compatibilité

| Plateforme | Support | Notes |
|---|---|---|
| GitLab Domestik | oui | runner Domestik |
| GitLab du client | oui | `include: remote:` d'une version publiée |
| GitHub | oui | runner avec Docker, étape sur l'hôte |
| Gitea / Forgejo | non pris en charge | Domestik ne met en place la CI que sur GitLab et GitHub ; les actions ne sont pas vérifiées sur Forgejo Actions |
