# Surcharger ou remplacer un composant

Le fichier CI de votre dépôt (`.gitlab-ci.yml` ou `.github/workflows/domestik.yml`) vous appartient. Domestik l'écrit une seule fois, à la création du projet, et ne le réécrit jamais. Toute évolution proposée par Domestik (changement de flow, nouvelle version majeure du catalogue) arrive sous forme de merge request, que vous acceptez ou non.

Ce fichier inclut des composants de ce catalogue. Vous pouvez à tout moment :

- **changer une entrée** d'un composant (commande de test, Dockerfile, blocage du scan…) ;
- **surcharger un job** : sur GitLab, les jobs du catalogue portent des noms stables (`domestik:test`, `domestik:build`…). Redéfinir un job du même nom dans votre fichier remplace les clés que vous indiquez ;
- **ajouter vos propres jobs** à côté de ceux du catalogue ;
- **retirer un composant**, ou retirer tous les includes et écrire votre CI vous-même.

Seule contrainte pour garder le déploiement automatique : produire une image dans Harbor, puis mettre à jour `envs/<env>/image.yaml` dans le dépôt de configuration (c'est ce que font les composants `push` et `deploy`). Pour merger : sur GitHub, le check `domestik / status` reste le seul check requis ; sur GitLab, le pipeline doit réussir (réglage du projet « pipeline must succeed ») : tout job en échec bloque le merge.

Chaque page de [composant](components/) a une section « Surcharger » avec un exemple. Les trois cas les plus courants suivent, pour un dépôt en flow Gitflow ([flow-gitflow](components/flow-gitflow.md)) ; ils valent aussi pour le flow Simple ([flow-simple](components/flow-simple.md)).

## 1. Surcharger `domestik:test`

GitLab : redéfinir le job par son nom. Seules les clés indiquées changent ; les règles du flow (sur quelles branches le job tourne) et l'image de la stack sont conservées.

```yaml
include:
  - component: $CI_SERVER_FQDN/domestik/ci/flow-gitflow@1
    inputs:
      stack: node

"domestik:test":
  services:
    - postgres:16
  variables:
    POSTGRES_PASSWORD: test
    DATABASE_URL: postgres://postgres:test@postgres:5432/postgres
  script:
    - npm ci
    - npm run test:ci
```

Remplacer `script` retire la commande du composant : votre script est seul responsable du résultat. Pour garder la commande par défaut et seulement préparer l'environnement, utilisez `before_script`.

GitHub : un workflow réutilisable ne se surcharge pas job par job. Pour changer la commande de test, quittez le workflow de flow pour les actions unitaires (cas 3) et passez `script` à l'action `test` :

```yaml
- uses: domestik-io/domestik-ci/actions/test@v1
  with:
    stack: node
    script: npm ci && npm run test:ci
```

## 2. Ajouter un job

Vos jobs s'ajoutent à côté de ceux du catalogue. GitLab : un job dans un stage existant (`build`, `test`, `deploy`). Pour qu'il bloque un déploiement, ajoutez-le aux `needs` du job de déploiement concerné (redéfinir `needs` remplace la liste : gardez celle du flow).

```yaml
include:
  - component: $CI_SERVER_FQDN/domestik/ci/flow-gitflow@1

e2e:
  stage: test
  image: mcr.microsoft.com/playwright:v1.56.0-noble
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
    - if: $CI_COMMIT_BRANCH == "develop"
  script:
    - npm ci
    - npx playwright test

"domestik:deploy-dev":
  needs:
    - job: "domestik:test"
    - job: "domestik:scan"
    - job: "domestik:push"
      artifacts: true
    - job: e2e
```

`domestik / status` (dernier stage) attend aussi votre job : s'il échoue, le pipeline échoue et la MR ne se merge pas.

**GitLab : un job ajouté qui lit un secret Domestik doit déclarer son environnement** : les secrets ne sont pas en portée `*`, un job sans `environment:` reçoit une variable vide ou absente. `DOMESTIK_REGISTRY_USER` et `DOMESTIK_REGISTRY_PASSWORD` : `domestik-registry` ; `DOMESTIK_CONFIG_USER` et `DOMESTIK_CONFIG_TOKEN` : `dev`, `staging`, `production` ou `prod` ; `DOMESTIK_RELEASE_TOKEN` : `domestik-release`. `action: access` donne les variables sans créer de déploiement. `lint` et `test` ne reçoivent aucun de ces secrets.

```yaml
include:
  - component: $CI_SERVER_FQDN/domestik/ci/flow-gitflow@1

sbom:
  stage: test
  image: alpine:3.22
  environment:
    name: domestik-registry
    action: access
  script:
    - test -n "$DOMESTIK_REGISTRY_USER"
```

GitHub : un job à côté du job `domestik`, dans le même fichier. Le check requis reste `domestik / status` ; pour qu'un job à vous bloque aussi le merge, ajoutez son nom aux checks requis de la branche.

**GitHub : un job ajouté qui lit `DOMESTIK_CONFIG_TOKEN` doit déclarer son environnement** (`environment: dev`, `staging` ou `production`) : c'est un secret d'environnement, limité aux branches de déploiement, et la variable est vide sans lui (sauf sur un dépôt privé en offre GitHub Free, où il reste un secret de dépôt). Les secrets du registre sont des secrets de dépôt : un job qui ne lit qu'eux n'a pas besoin d'environnement.

```yaml github
name: domestik
on:
  push:
    branches: [main, develop, "feature/**", "release/**", "hotfix/**"]
  pull_request:
permissions:
  contents: write
  pull-requests: write
  statuses: write
jobs:
  domestik:
    uses: domestik-io/domestik-ci/.github/workflows/gitflow.yml@v1
    secrets:
      DOMESTIK_REGISTRY_USER: ${{ secrets.DOMESTIK_REGISTRY_USER }}
      DOMESTIK_REGISTRY_PASSWORD: ${{ secrets.DOMESTIK_REGISTRY_PASSWORD }}
      DOMESTIK_CONFIG_TOKEN: ${{ secrets.DOMESTIK_CONFIG_TOKEN }}
  e2e:
    if: github.event_name == 'pull_request'
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@v5
      - run: npm ci && npx playwright test
```

## 3. Retirer le composant de flow et garder les composants unitaires

Le composant de flow n'est qu'un assemblage des composants unitaires. Pour un pipeline sur mesure, retirez-le et incluez les composants un par un, avec vos propres règles. Le contrat à tenir pour garder les déploiements et les releases : `push` après `test` (rien dans le registre avant les tests), `push` (ou `promote`) puis `deploy`, sur `main` la version calculée (`release-tag` avec `create: "false"`) avant `promote` et le tag créé après, `push` et `promote` jamais dans le même pipeline, et `domestik / status` (composant `branch-rules`) comme dernier job.

GitLab, flow Gitflow réduit à `develop` et `main` (pas de staging, pas de changelog) :

```yaml
include:
  - component: $CI_SERVER_FQDN/domestik/ci/branch-rules@1
  - component: $CI_SERVER_FQDN/domestik/ci/test@1
    inputs:
      stack: node
  - component: $CI_SERVER_FQDN/domestik/ci/build@1
  # push attend test : même stage (un job ne peut pas attendre un stage suivant).
  - component: $CI_SERVER_FQDN/domestik/ci/push@1
    inputs:
      stage: test
  - component: $CI_SERVER_FQDN/domestik/ci/scan@1
  - component: $CI_SERVER_FQDN/domestik/ci/deploy@1
    inputs:
      env: dev
  - component: $CI_SERVER_FQDN/domestik/ci/release-tag@1
    inputs:
      mode: gitflow
      create: "false"
  - component: $CI_SERVER_FQDN/domestik/ci/promote@1
    inputs:
      candidate_from: rc

"domestik:build":
  rules:
    - if: $CI_COMMIT_BRANCH == "develop"
"domestik:push":
  needs:
    - job: "domestik:build"
      artifacts: true
    - job: "domestik:test"
  rules:
    - if: $CI_COMMIT_BRANCH == "develop"
"domestik:scan":
  rules:
    - if: $CI_COMMIT_BRANCH == "develop"
"domestik:deploy":
  needs:
    - job: "domestik:test"
    - job: "domestik:scan"
    - job: "domestik:push"
      artifacts: true
  rules:
    - if: $CI_COMMIT_BRANCH == "develop"
"domestik:release-tag":
  rules:
    - if: $CI_COMMIT_BRANCH == "main"
"domestik:promote":
  needs: ["domestik:release-tag"]
  rules:
    - if: $CI_COMMIT_BRANCH == "main"
# Le tag vx.y.z, une fois l'image promue.
"domestik:tag":
  extends: "domestik:release-tag"
  stage: deploy
  variables:
    INPUT_CREATE: "true"
  needs: ["domestik:promote"]
```

Ici la prod n'est pas déployée : ajoutez un second job de déploiement (`extends: "domestik:deploy"`, `variables: {INPUT_ENV: prod, INPUT_TAG: ""}`, `environment: {name: production}` pour remplacer celui qu'il hérite (`dev`), `resource_group: domestik-deploy-prod` (sinon il partage le verrou de `dev`), `needs: ["domestik:promote"]`, règle sur `main`) quand vous en avez besoin.

GitHub : remplacez le job `domestik` par des jobs qui appellent les actions (`domestik-io/domestik-ci/actions/<composant>@v1`) ; chaque page de composant en donne un exemple complet. Un job qui lit le repo de config (`deploy`, ou `promote` avec `candidate_from: parent`) déclare `environment:` (`dev`, `staging` ou `production`) pour recevoir `DOMESTIK_CONFIG_TOKEN`. Gardez un job `status` en `if: always()` qui dépend de tous les autres et échoue si l'un a échoué, et déclarez-le comme check requis (ou nommez le job appelant de façon à garder `domestik / status`).
