# deploy

## Rôle

Déploie une image en commitant `envs/<env>/image.yaml` dans le repo de config : `image: {repository, tag, digest}`. ArgoCD fait le reste, en lisant `values.domestik.yaml`, puis `image.yaml`, puis `values.override.yaml`. Le commit est `chore(<env>): deploy <tag>`. Job `domestik:deploy`.

Dans un projet à plusieurs composants, le fichier est `components/<c>/envs/<env>/image.yaml`, `<c>` étant l'entrée `component` ou, à défaut, `DOMESTIK_COMPONENT`. Le job **échoue** si `components/<c>/` manque (`component <c> not found in the config repo`), ou si aucun composant n'est donné alors que le repo de config a un dossier `components/`. Sans composant ni `components/`, rien ne change.

Le composant **ne touche jamais un autre fichier** du repo de config (ni `values.domestik.yaml`, ni `values.override.yaml`). Les commentaires et l'ordre des clés d'un `image.yaml` existant sont conservés.

Sur GitLab, le job déclare `needs` sur `domestik:promote` et `domestik:push`, tous deux optionnels (ignorés s'ils sont absents du pipeline), sans stage de plus : quand promote est présent, deploy l'attend et ne s'exécute pas s'il échoue (code différent de l'image validée), et le digest de `DOMESTIK_DIGEST` est celui de ce job. Un client qui surcharge `needs` doit garder `domestik:promote` pour la prod. Sur GitHub, c'est à `needs:` du job de le garantir.

**Jamais de retour en arrière** : avant d'écrire, le composant lit la révision déjà déployée (label `org.opencontainers.image.revision` de l'image `image.repository@image.digest` de l'`image.yaml` en place) et la compare à la sienne (label de l'image à déployer, sinon le commit du pipeline). Si la sienne en est un **ancêtre strict** (`git merge-base --is-ancestor`), rien n'est écrit : le job réussit avec le message `deployed revision <x> is newer than <y>: nothing to deploy`. Même commit : le déploiement continue. Le contrôle est refait à chaque essai : un autre pipeline a pu déployer plus récent entre-temps. Si la révision est indéterminable (pas d'`image.yaml` ou de digest, pas de label, image illisible, commit absent de l'historique même après `git fetch --unshallow`), un avertissement est écrit et le déploiement a lieu. Le job a besoin de l'historique de l'application : `GIT_DEPTH: "0"` sur GitLab, `fetch-depth: 0` sur GitHub.

Cas sans commit, qui réussissent (code 0) :

- `DOMESTIK_RELEASE=false` (sortie de `release-tag` : merge sur `main` qui n'est pas une release) et pas d'entrée `tag` : rien à déployer ;
- le dossier `envs/<env>/` (ou `components/<c>/envs/<env>/`) n'existe pas dans le repo de config (pas d'environnement `staging`, par exemple) : un message l'explique ;
- `image.yaml` contient déjà ce tag et ce digest.

Si deux pipelines déploient en même temps (dev et prod, par exemple) et que le push est refusé parce que la branche a avancé (`rejected`, `non-fast-forward`, `fetch first`), le composant repart de la branche à jour, réécrit `image.yaml` et recommence, 10 essais au plus : aucun commit n'est perdu. Toute autre erreur de push échoue tout de suite avec sa cause, notamment un refus du serveur (`[remote rejected]` : hook, branche protégée, jeton en lecture seule). Sur GitLab, un `resource_group` par environnement (`domestik-deploy-<env>`) sérialise en plus les déploiements d'un même environnement. Son `process_mode` ne se règle pas dans `.gitlab-ci.yml` mais par l'API : `PUT /projects/:id/resource_groups/domestik-deploy-<env>` avec `process_mode=oldest_first` (les pipelines attendent dans l'ordre de leur création). L'opérateur Domestik le provisionne ; un projet hors Domestik doit le faire lui-même.

## Entrées

| Nom | Type | Défaut | Description |
|---|---|---|---|
| `stage` | string | `deploy` | GitLab seulement : stage du job `domestik:deploy`. |
| `env` | string | obligatoire | Environnement : dossier `envs/<env>/` du repo de config (minuscules, chiffres, tirets). |
| `component` | string | `DOMESTIK_COMPONENT`, sinon vide | Composant du projet : le fichier écrit est sous `components/<c>/` (minuscules, chiffres, tirets, 20 caractères au plus, commence par une lettre). |
| `tag` | string | GitLab : `dev-$CI_COMMIT_SHORT_SHA` ; GitHub : obligatoire sans `version_from` | Tag de l'image déployée. Vide : `DOMESTIK_TAG`, publié avec `DOMESTIK_DIGEST` par `push` ou `promote` (c'est ce que font les composants de flow). |
| `digest` | string | GitLab : `DOMESTIK_DIGEST` de `push` ou `promote` ; GitHub : obligatoire sans `version_from` | Digest (`sha256:…`) de l'image déployée. |
| `version_from` | `latest-tag` \| vide | vide | Action GitHub seulement. `latest-tag` : au lieu de `tag` et `digest` (à laisser vides), déploie la version du plus grand tag git `v<x.y.z>` atteignable depuis le commit, image `<x.y.z>` du registre (tag de release immuable dans Harbor), digest lu dans le registre. Échoue sans tag `v<x.y.z>` ou sans l'image. C'est le job `deploy-prod-manual` des flows GitHub (`prod_approval: manual`, lancé par `workflow_dispatch`). |

## Sorties

Aucune.

## Variables et secrets

| Variable | Secret | Usage |
|---|---|---|
| `DOMESTIK_IMAGE` | non | dépôt de l'image, écrit dans `image.repository` |
| `DOMESTIK_REGISTRY` | non | registre Harbor, pour lire les labels des images (optionnel) |
| `DOMESTIK_REGISTRY_USER` | oui | robot Harbor, droit de lecture (optionnel : sans identifiants, lecture anonyme ; obligatoire avec `version_from` si le dépôt d'image est privé) |
| `DOMESTIK_REGISTRY_PASSWORD` | oui | mot de passe du robot (optionnel, voir ci-dessus) |
| `DOMESTIK_CONFIG_REPO` | non | URL HTTPS du repo de config, **sans identifiants** : `https://forge.example.com/acme/shop-config.git` |
| `DOMESTIK_COMPONENT` | non | composant du dépôt, valeur par défaut de l'entrée `component`. Posé par l'opérateur dans un projet à composants. Sur GitHub, à transmettre au job (`${{ vars.DOMESTIK_COMPONENT }}`), ce que font les flows |
| `DOMESTIK_CONFIG_TOKEN` | oui | jeton avec le droit d'écrire dans le repo de config. Posé par l'opérateur : project access token du repo de config (GitLab, scope `write_repository`) |
| `DOMESTIK_CONFIG_USER` | non | nom d'utilisateur associé au jeton : l'opérateur y met le nom du bot du project access token. Défaut `x-access-token` (exigé par GitHub). Avec un deploy token GitLab, c'est le nom du deploy token, obligatoire : le défaut est refusé. Sur GitHub, à transmettre au job comme le jeton (`${{ vars.DOMESTIK_CONFIG_USER }}`), ce que font les flows |
| `DOMESTIK_DEPLOY_RETRY_DELAY` | non | base du délai entre deux essais, en secondes (défaut 2, multiplié par le numéro de l'essai) |

Sur GitLab, l'opérateur pose `DOMESTIK_CONFIG_TOKEN` et `DOMESTIK_CONFIG_USER` en variables **masquées et protégées** : seuls les pipelines des branches protégées (`main`, `develop`, `release/*`, `hotfix/*`) les reçoivent, et ce sont les seuls où tournent les jobs de déploiement des flows. Un pipeline de branche non protégée ou de MR n'a pas de jeton : un job deploy y échoue (`variable DOMESTIK_CONFIG_TOKEN is unset or empty`).

Ne mettez jamais le jeton dans `DOMESTIK_CONFIG_REPO` : le composant fournit les identifiants à git par un credential helper qui lit `DOMESTIK_CONFIG_USER` et `DOMESTIK_CONFIG_TOKEN` au moment de l'appel. Le jeton n'apparaît ni dans l'URL, ni dans la ligne de commande, ni dans `.git/config`, ni dans le journal.

**Portée (GitLab)** : `DOMESTIK_CONFIG_USER` et `DOMESTIK_CONFIG_TOKEN` sont posées dans les environnements `dev`, `staging`, `production` et `prod` ; `DOMESTIK_REGISTRY_USER` et `DOMESTIK_REGISTRY_PASSWORD` dans les mêmes et dans `domestik-registry`. `domestik:deploy` déclare l'environnement nommé d'après l'entrée `env` (sans `action` : c'est un déploiement). Avec un autre nom d'environnement (`qa`…), le job ne reçoit aucune de ces variables : posez les vôtres dans cette portée, ou changez le nom de l'environnement du job. `lint` et `test` ne reçoivent aucun de ces secrets.

**Portée (GitHub)** : `DOMESTIK_CONFIG_TOKEN` est un secret des environnements `dev`, `staging` et `production` ; le job qui appelle `deploy` déclare `environment:`. Avec `env: prod`, c'est `environment: production` (pas `prod`). `DOMESTIK_REGISTRY_USER` et `DOMESTIK_REGISTRY_PASSWORD` sont des secrets de dépôt. Sur un dépôt privé en offre GitHub Free, sans environnements, le jeton reste un secret de dépôt.

## Exemple GitLab

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/build@1
  - component: $CI_SERVER_FQDN/domestik/ci/push@1
  - component: $CI_SERVER_FQDN/domestik/ci/deploy@1
    inputs:
      env: dev
      stage: deploy
"domestik:deploy":
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
```

## Exemple GitHub

```yaml github
name: ci
on:
  push:
    branches: [main]
jobs:
  deploy-dev:
    runs-on: ubuntu-24.04
    # DOMESTIK_CONFIG_TOKEN est un secret des environnements dev, staging et production : le job
    # déclare celui qu'il déploie (env: prod va avec environment: production, pas prod).
    environment: dev
    # Une action composite ne peut pas déclarer de concurrence : c'est au job de sérialiser les
    # déploiements d'un environnement, sans annuler celui qui est en cours.
    concurrency:
      group: domestik-deploy-dev
      cancel-in-progress: false
    env:
      DOMESTIK_REGISTRY: ${{ vars.DOMESTIK_REGISTRY }}
      DOMESTIK_IMAGE: ${{ vars.DOMESTIK_IMAGE }}
      DOMESTIK_REGISTRY_USER: ${{ secrets.DOMESTIK_REGISTRY_USER }}
      DOMESTIK_REGISTRY_PASSWORD: ${{ secrets.DOMESTIK_REGISTRY_PASSWORD }}
      DOMESTIK_CONFIG_REPO: ${{ vars.DOMESTIK_CONFIG_REPO }}
      DOMESTIK_COMPONENT: ${{ vars.DOMESTIK_COMPONENT }}
      DOMESTIK_CONFIG_USER: ${{ vars.DOMESTIK_CONFIG_USER }}
      DOMESTIK_CONFIG_TOKEN: ${{ secrets.DOMESTIK_CONFIG_TOKEN }}
    steps:
      # Historique complet : deploy compare les révisions (git merge-base --is-ancestor).
      - uses: actions/checkout@v5
        with:
          fetch-depth: 0
      # Tag dev-<sha court 8>, comme sur GitLab.
      - id: sha
        run: echo "short=${GITHUB_SHA::8}" >>"$GITHUB_OUTPUT"
      - uses: domestik-io/domestik-ci/actions/build@v1
      - id: push
        uses: domestik-io/domestik-ci/actions/push@v1
        with:
          tag: dev-${{ steps.sha.outputs.short }}
      - uses: domestik-io/domestik-ci/actions/deploy@v1
        with:
          env: dev
          tag: dev-${{ steps.sha.outputs.short }}
          digest: ${{ steps.push.outputs.digest }}
```

## Surcharger

Déployer un environnement `staging` seulement sur un tag de version :

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/deploy@1
    inputs:
      env: staging
      tag: $CI_COMMIT_TAG
"domestik:deploy":
  rules:
    - if: $CI_COMMIT_TAG
```

Le composant unitaire déclare l'environnement GitLab nommé d'après son entrée `env` : `env: prod` donne l'environnement `prod`. Pour rattacher le job à `production`, l'environnement que l'opérateur protège (GitLab Premium), surchargez-le :

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/deploy@1
    inputs:
      env: prod
"domestik:deploy":
  environment:
    name: production
```

Les composants de flow ([gitflow](flow-gitflow.md), [simple](flow-simple.md)) déclarent déjà `dev`, `staging` et `production`.

Voir [le guide de surcharge](../guide-surcharge.md).

## Compatibilité

| Plateforme | Support | Notes |
|---|---|---|
| GitLab Domestik | oui | runner Domestik, sous gVisor |
| GitLab du client | oui | `include: remote:` d'une version publiée ; runner du client avec exécuteur Docker ou Kubernetes |
| GitHub | oui | runner avec Docker, étape lancée sur l'hôte du runner (pas dans un job `container:`) ; runners hébergés par GitHub : oui |
| Gitea / Forgejo | non pris en charge | Domestik ne met en place la CI que sur GitLab et GitHub ; les actions ne sont pas vérifiées sur Forgejo Actions |
