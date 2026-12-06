# flow-simple

## Rôle

Le pipeline Simple complet du client, en un seul include : il assemble les composants du catalogue selon le tableau 7.1 de la spec. Une seule branche longue, `main` ; un changelog propre et une version calculée depuis le dernier tag (modèle release-please). GitLab : composant `flow-simple` ; GitHub : workflow réutilisable `.github/workflows/simple.yml`.

| Événement | Jobs (GitLab) | Image Harbor | Déploiement |
|---|---|---|---|
| push d'une branche (hors `main`) | `domestik:branch-rules`, `domestik:lint`, `domestik:test`, `domestik:build` (contrôle, sans push) | — | — |
| MR vers `main` | `domestik:branch-rules`, `domestik:lint`, `domestik:test`, `domestik:build`, `domestik:push`, `domestik:scan` | `build-<id du pipeline>` (temporaire) | — |
| merge de travail sur `main` | `domestik:branch-rules`, `domestik:test`, `domestik:build`, `domestik:push`, `domestik:scan`, `domestik:deploy-dev`, `domestik:changelog` | `dev-<sha court>` | dev |
| MR de release `domestik/release` → `main` | `domestik:branch-rules` (la MR ne change que `CHANGELOG.md`) | — | — |
| merge de la MR de release | `domestik:branch-rules`, `domestik:release-tag`, `domestik:promote`, `domestik:deploy-prod` | `x.y.z` (digest de la dernière image dev) | prod, auto ou manuel |
| toujours | `domestik / status` (dernier stage) | | |

Fonctionnement :

- À chaque merge de travail sur `main`, une fois `main` déployé en dev, [changelog](changelog.md) calcule la version suivante depuis le dernier tag `v*` (`feat` → mineure, `fix` → patch, `!`/`BREAKING CHANGE` → majeure, hors convention → patch, `0.1.0` sans tag) et ouvre ou met à jour l'unique MR `domestik/release` → `main`, qui ne modifie que `CHANGELOG.md`. Rien depuis le dernier tag : rien n'est ouvert.
- Le merge de cette MR est reconnu à son message de commit : il contient `domestik/release` (merge commit) ou `chore(release): ` (squash, fast-forward). [release-tag](release-tag.md) lit la version dans `CHANGELOG.md` et crée `vx.y.z`, [promote](promote.md) publie sous `x.y.z` l'image `dev-<sha court>` du commit précédent sur `main` (le dernier merge de travail, celle qui tourne en dev), après avoir vérifié que seul `CHANGELOG.md` diffère, puis `deploy` met la prod à jour.

Garanties :

- `push` et `promote` ne sont **jamais** dans le même pipeline ; les déploiements attendent `domestik:test` et `domestik:scan` (dev) ou `domestik:promote` (prod).
- Un déploiement à la fois par environnement ; `deploy` refuse une révision plus ancienne que celle en place.
- Pas de pipeline de tag ; sur GitLab, une branche dont la MR est ouverte n'a que le pipeline de MR, et la branche `domestik/release` n'a que le sien.

Les jobs GitLab portent les noms des composants unitaires (`domestik:test`…) : le client les surcharge par leur nom. Sur GitHub, les jobs s'appellent `branch-rules`, `lint`, `test`, `build` (build, push et scan), `deploy-dev`, `changelog`, `release` (release-tag et promote), `deploy-prod` ou `deploy-prod-manual`, `status`.

## Entrées

| Nom | Type | Défaut | Description |
|---|---|---|---|
| `stack` | string | `auto` | Stack du dépôt pour `lint` et `test` : `auto` (détection : `go.mod`, `composer.json`, `requirements.txt` ou `pyproject.toml`, `package.json`), `node`, `python`, `php` ou `go`. |
| `prod_approval` | string | `auto` | `manual` : GitLab, `domestik:deploy-prod` est un job manuel bloquant (`when: manual`) ; GitHub, le job `deploy-prod-manual` utilise l'environnement `production`, dont la règle d'approbation est posée par l'opérateur. |

## Sorties

Aucune : le pipeline produit les images dans Harbor, les commits de `envs/<env>/image.yaml` dans le repo de config, la MR de release (`CHANGELOG.md`) et le tag `vx.y.z`. Les sorties des jobs (`DOMESTIK_DIGEST`, `DOMESTIK_TAG`, `DOMESTIK_VERSION`) passent d'un job à l'autre.

## Variables et secrets

Posés par l'opérateur Domestik (variables CI du projet GitLab, variables et secrets du dépôt GitHub) :

| Variable | Secret | Usage |
|---|---|---|
| `DOMESTIK_REGISTRY` | non | registre Harbor |
| `DOMESTIK_IMAGE` | non | dépôt de l'image dans Harbor |
| `DOMESTIK_REGISTRY_USER` | oui | robot Harbor du projet (push, scan) |
| `DOMESTIK_REGISTRY_PASSWORD` | oui | mot de passe du robot |
| `DOMESTIK_CONFIG_REPO` | non | URL HTTPS du repo de config, sans identifiants |
| `DOMESTIK_CONFIG_TOKEN` | oui | jeton d'écriture sur le repo de config |
| `DOMESTIK_RELEASE_TOKEN` | oui | jeton qui pousse `domestik/release`, ouvre la MR de release et crée le tag (GitLab : project access token, scopes `api` et `write_repository`). Sur GitHub, sans lui `github.token` sert, mais la PR de release ne déclenche alors aucun run et n'a pas son check `domestik / status`. |

Sur GitHub, le fichier du client passe les secrets avec `secrets: inherit` et accorde `contents: write` et `pull-requests: write` (changelog, tag).

## Exemple GitLab

```yaml gitlab
# Fichier CI du projet : il vous appartient, Domestik ne le réécrit jamais.
# Documentation : https://github.com/domestik-io/domestik-ci/blob/main/docs/components/flow-simple.md
include:
  - component: $CI_SERVER_FQDN/domestik/ci/flow-simple@1
    inputs:
      stack: node
      prod_approval: manual
```

## Exemple GitHub

```yaml github
# Fichier CI du projet : il vous appartient, Domestik ne le réécrit jamais.
name: domestik
on:
  push:
    branches: ["**"]
  pull_request:
permissions:
  contents: write
  pull-requests: write
jobs:
  # Le nom du job donne le check requis : « domestik / status ».
  domestik:
    uses: domestik-io/domestik-ci/.github/workflows/simple.yml@v1
    with:
      stack: node
      prod_approval: auto
    secrets: inherit
```

## Surcharger

Sur GitLab, redéfinir un job du flow par son nom remplace les clés indiquées :

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/flow-simple@1
"domestik:test":
  script:
    - npm ci
    - npm run test:ci
```

Garder les `needs` des jobs de déploiement si vous les redéfinissez (`domestik:test`, `domestik:scan`, `domestik:push` ; `domestik:promote` pour la prod). Sur GitHub, un workflow réutilisable ne se surcharge pas job par job : ajoutez vos jobs à côté du job `domestik`, ou remplacez-le par les actions unitaires. Les trois cas sont dans [le guide de surcharge](../guide-surcharge.md).

## Compatibilité

| Plateforme | Support | Notes |
|---|---|---|
| GitLab Domestik | oui | `include: component:` du CI/CD Catalog |
| GitLab du client | oui | `include: remote:` du fichier publié d'une version (un seul fichier, sans include imbriqué) |
| GitHub | oui | runners avec Docker ; le dépôt `domestik-io/domestik-ci` doit être public |
| Gitea / Forgejo | non | la MR de release et le tag passent par `gh`, qui ne parle pas à Forgejo |
