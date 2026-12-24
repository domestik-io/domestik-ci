# release-tag

## Rôle

Version de la release du commit sur `main`, et tag Git `vx.y.z` : le tag est toujours posé par la CI, jamais à la main. Job `domestik:release-tag`, qui publie la version pour `promote` et `deploy`. Avec `create: false`, il calcule la version et vérifie que le tag est libre sans le créer : les flows le lancent ainsi avant `promote` (job `domestik:release-version`), puis le relancent pour créer le tag après un `promote` réussi. Deux modes :

- **`gitflow`** : la version est celle de la branche fusionnée, `release/x.y.z` ou `hotfix/x.y.z`. Elle est lue par l'API (GitLab : `GET /projects/:id/repository/commits/:sha/merge_requests` ; GitHub : `gh api repos/:owner/:repo/commits/:sha/pulls`), à défaut dans le message du commit de merge par défaut (`Merge branch 'release/1.4.0' into 'main'`, `Merge pull request #12 from owner/release/1.4.0`). Aucune branche de release fusionnée (merge des branches de l'opérateur `domestik/ci-setup` ou `domestik/ci-flow`) : pas de release, le job réussit sans rien créer et publie `release=false` (`DOMESTIK_RELEASE=false`), que `promote` et `deploy` lisent pour ne rien faire. Si l'API n'a pas pu être lue et que le message ne dit rien, le job échoue : on ne saute pas une release faute de savoir.
- **`simple`** : la version est la première entrée `## [x.y.z]` de `CHANGELOG.md`, écrite par le composant [changelog](changelog.md) dans la MR de release.

Le tag est créé par l'API (GitLab `POST /projects/:id/repository/tags`, GitHub `POST /repos/:owner/:repo/git/refs`), sans `git push`. S'il existe déjà sur ce commit (pipeline relancé), le job réussit sans rien créer ; s'il existe sur un autre commit, il échoue : les versions sont immuables. Les flows ignorent les pipelines de tag : créer `vx.y.z` ne relance rien.

## Entrées

| Nom | Type | Défaut | Description |
|---|---|---|---|
| `stage` | string | `build` | GitLab seulement : stage du job `domestik:release-tag` (avant `promote`). |
| `mode` | string | obligatoire | `gitflow` ou `simple`, voir « Rôle ». |
| `create` | string | `true` | `true` : crée le tag ; `false` : calcule la version et échoue si le tag existe sur un autre commit, sans le créer. |
| `token` | string | `github.token` | GitHub seulement : jeton qui crée le tag (droit `contents: write`). |

## Sorties

| Sortie | GitLab | GitHub |
|---|---|---|
| version (`x.y.z`, absente sans release) | variable `DOMESTIK_VERSION` (artifact dotenv `release-tag.env`), lue par `promote` comme `release_tag` par défaut | `steps.<id>.outputs.version` |
| release (`true` ou `false`) | variable `DOMESTIK_RELEASE` ; `false` : `promote` et `deploy` sans entrée explicite ne font rien | `steps.<id>.outputs.release` |

La version est aussi écrite sur la sortie standard du script.

## Variables et secrets

| Variable | Secret | Usage |
|---|---|---|
| `DOMESTIK_RELEASE_TOKEN` | oui | GitLab : project access token (rôle Maintainer, scopes `api` et `write_repository`), variable masquée et protégée (branches protégées seulement), qui lit la MR et crée le tag : les tags `v*` sont protégés, création réservée aux Maintainers. Sur GitHub, les tags `v*` sont protégés par un ruleset quand l'offre le permet, sinon non protégés (écart documenté). GitHub : entrée `token` (`github.token` par défaut), pas de secret. |

Le jeton passe par un fichier de configuration de `curl` en `0600` (GitLab) ou par `GH_TOKEN` (GitHub), jamais sur une ligne de commande. Variables GitLab utilisées : `CI_API_V4_URL`, `CI_PROJECT_ID`, `CI_COMMIT_SHA`.

**Portée (GitLab)** : l'opérateur pose `DOMESTIK_RELEASE_TOKEN` dans le seul environnement `domestik-release`. `domestik:release-tag` déclare `environment: {name: domestik-release, action: access}` : il reçoit la variable sans créer de déploiement. `lint` et `test` ne reçoivent aucun de ces secrets.

## Exemple GitLab

```yaml gitlab
stages: [build, deploy]
include:
  - component: $CI_SERVER_FQDN/domestik/ci/release-tag@1
    inputs:
      mode: gitflow
  - component: $CI_SERVER_FQDN/domestik/ci/promote@1
    inputs:
      candidate_from: rc
"domestik:release-tag":
  rules:
    - if: $CI_COMMIT_BRANCH == "main"
"domestik:promote":
  needs: ["domestik:release-tag"]
  rules:
    - if: $CI_COMMIT_BRANCH == "main"
```

Ici le tag est créé avant `promote` ; les flows séparent calcul et création (`create: false` dans un premier job, le tag après `promote`), voir [flow-gitflow](flow-gitflow.md).

## Exemple GitHub

```yaml github
name: release
on:
  push:
    branches: [main]
permissions:
  contents: write
  pull-requests: read
jobs:
  release:
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@v5
        with:
          fetch-depth: 0
      - id: release-version
        uses: domestik-io/domestik-ci/actions/release-tag@v1
        with:
          mode: gitflow
          create: "false"
      - if: steps.release-version.outputs.release == 'true'
        uses: domestik-io/domestik-ci/actions/release-tag@v1
        with:
          mode: gitflow
```

## Surcharger

La règle de version ne se configure pas : c'est le contrat des flows (nom de branche en Gitflow, `CHANGELOG.md` en Simple). Pour taguer autrement, remplacer le job `domestik:release-tag` par ses propres commandes en gardant la sortie `DOMESTIK_VERSION` (dotenv) que lisent `promote` et `deploy` :

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/release-tag@1
    inputs:
      mode: simple
"domestik:release-tag":
  rules:
    - if: $CI_COMMIT_BRANCH == "main"
      when: manual
```

Voir [le guide de surcharge](../guide-surcharge.md).

## Compatibilité

| Plateforme | Support | Notes |
|---|---|---|
| GitLab Domestik | oui | runner Domestik |
| GitLab du client | oui | `include: remote:` d'une version publiée |
| GitHub | oui | runner avec Docker, étape sur l'hôte ; `gh` installé dans l'image du job |
| Gitea / Forgejo | non pris en charge | Domestik ne met en place la CI que sur GitLab et GitHub ; les actions ne sont pas vérifiées sur Forgejo Actions |
