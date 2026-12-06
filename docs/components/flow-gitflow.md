# flow-gitflow

## Rôle

Le pipeline Gitflow complet du client, en un seul include : il assemble les composants du catalogue selon le tableau 7.1 de la spec. C'est le flow par défaut. GitLab : composant `flow-gitflow` ; GitHub : workflow réutilisable `.github/workflows/gitflow.yml`.

| Événement | Jobs (GitLab) | Image Harbor | Déploiement |
|---|---|---|---|
| push `feature/*` | `domestik:branch-rules`, `domestik:lint`, `domestik:test`, `domestik:build` (contrôle, sans push) | — | — |
| MR (vers `develop`, `main`…) | `domestik:branch-rules`, `domestik:lint`, `domestik:test`, `domestik:build`, `domestik:push`, `domestik:scan` | `build-<id du pipeline>` (temporaire) | — |
| push `develop` | `domestik:branch-rules`, `domestik:test`, `domestik:build`, `domestik:push`, `domestik:scan`, `domestik:deploy-dev` | `dev-<sha court>` | dev |
| push `release/x.y.z`, `hotfix/x.y.z` | `domestik:branch-rules`, `domestik:test`, `domestik:build`, `domestik:push`, `domestik:scan`, `domestik:deploy-staging`, `domestik:changelog` | `x.y.z-rc.<n>` | staging, si l'env existe |
| merge sur `main` | `domestik:branch-rules`, `domestik:release-tag`, `domestik:promote`, `domestik:deploy-prod` | `x.y.z` (digest du dernier rc) | prod, auto ou manuel |
| toujours | `domestik / status` (dernier stage) | | |

Garanties :

- `push` et `promote` ne sont **jamais** dans le même pipeline : le digest publié (`DOMESTIK_DIGEST`) est sans ambiguïté.
- Les déploiements dev et staging attendent `domestik:test` et `domestik:scan` (`needs` explicites), la prod attend `domestik:promote`, qui échoue si le code de `main` diffère de celui du dernier rc (hors `CHANGELOG.md`).
- Le job staging tourne toujours sur `release/*` et `hotfix/*` : sans dossier `envs/staging/` dans le repo de config, `deploy` ne fait rien. Ajouter un env staging plus tard ne demande aucun changement du fichier CI. Le rc est construit et poussé dans tous les cas.
- `<n>` du rc : `CI_PIPELINE_IID` (GitLab), `github.run_number` (GitHub), croissant mais pas contigu par branche ; `promote` prend le plus grand `x.y.z-rc.<n>` du registre.
- Un déploiement à la fois par environnement (`resource_group` `domestik-deploy-<env>` sur GitLab, `concurrency` sur GitHub) ; `deploy` refuse une révision plus ancienne que celle en place.
- Pas de pipeline de tag (les tags `vx.y.z` sont créés par `release-tag`). Sur GitLab, une branche `feature/*` dont la MR est ouverte n'a que le pipeline de MR. La MR de retour vers `develop` après une release est ouverte par l'opérateur Domestik, pas par la CI.

Les jobs GitLab portent les noms des composants unitaires (`domestik:test`, `domestik:build`…) : le client les surcharge par leur nom. Sur GitHub, les jobs du workflow réutilisable s'appellent `branch-rules`, `lint`, `test`, `build` (build, push et scan, l'image reste sur le runner), `deploy-dev`, `deploy-staging`, `changelog`, `release` (release-tag et promote), `deploy-prod` ou `deploy-prod-manual`, `status`.

## Entrées

| Nom | Type | Défaut | Description |
|---|---|---|---|
| `stack` | string | `auto` | Stack du dépôt pour `lint` et `test` : `auto` (détection : `go.mod`, `composer.json`, `requirements.txt` ou `pyproject.toml`, `package.json`), `node`, `python`, `php` ou `go`. |
| `prod_approval` | string | `auto` | `manual` : GitLab, `domestik:deploy-prod` est un job manuel bloquant (`when: manual`) ; GitHub, le job `deploy-prod-manual` utilise l'environnement `production`, dont la règle d'approbation est posée par l'opérateur. |

## Sorties

Aucune : le pipeline produit les images dans Harbor, les commits de `envs/<env>/image.yaml` dans le repo de config, le tag `vx.y.z` et `CHANGELOG.md` sur la branche de release. Les sorties des jobs (`DOMESTIK_DIGEST`, `DOMESTIK_TAG`, `DOMESTIK_VERSION`) passent d'un job à l'autre.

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
| `DOMESTIK_RELEASE_TOKEN` | oui | jeton qui pousse `CHANGELOG.md` sur la branche de release et crée le tag (GitLab : project access token, scopes `api` et `write_repository`). Sur GitHub, sans lui `github.token` sert, mais le commit du changelog ne déclenche alors aucun run : la PR de release perd son check. |

Sur GitHub, le fichier du client passe les secrets avec `secrets: inherit` et accorde `contents: write` et `pull-requests: write` (changelog, tag).

## Exemple GitLab

```yaml gitlab
# Fichier CI du projet : il vous appartient, Domestik ne le réécrit jamais.
# Documentation : https://github.com/domestik-io/domestik-ci/blob/main/docs/components/flow-gitflow.md
include:
  - component: $CI_SERVER_FQDN/domestik/ci/flow-gitflow@1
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
    branches: [main, develop, "feature/**", "release/**", "hotfix/**"]
  pull_request:
permissions:
  contents: write
  pull-requests: write
jobs:
  # Le nom du job donne le check requis : « domestik / status ».
  domestik:
    uses: domestik-io/domestik-ci/.github/workflows/gitflow.yml@v1
    with:
      stack: node
      prod_approval: auto
    secrets: inherit
```

## Surcharger

Sur GitLab, redéfinir un job du flow par son nom remplace les clés indiquées :

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/flow-gitflow@1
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
| Gitea / Forgejo | non vérifié | les workflows réutilisables distants et `gh` (changelog, release-tag) ne sont pas garantis sur Forgejo Actions |
