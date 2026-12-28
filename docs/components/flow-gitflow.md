# flow-gitflow

## Rôle

Le pipeline Gitflow complet du client, en un seul include : il assemble les composants du catalogue selon le tableau 7.1 de la spec. C'est le flow par défaut. GitLab : composant `flow-gitflow` ; GitHub : workflow réutilisable `.github/workflows/gitflow.yml`.

| Événement | Jobs (GitLab) | Image Harbor | Déploiement |
|---|---|---|---|
| push `feature/*` | `domestik:branch-rules`, `domestik:lint`, `domestik:test`, `domestik:build` (contrôle, sans push) | — | — |
| MR (vers `develop`, `main`…) | `domestik:branch-rules`, `domestik:lint`, `domestik:test`, `domestik:build`, `domestik:push`, `domestik:scan` | `build-<id du pipeline>` (temporaire) | — |
| push `develop` | `domestik:branch-rules`, `domestik:test`, `domestik:build`, `domestik:push`, `domestik:scan`, `domestik:deploy-dev` | `dev-<sha court>` | dev |
| push `release/x.y.z`, `hotfix/x.y.z` | `domestik:branch-rules`, `domestik:test`, `domestik:build`, `domestik:push`, `domestik:scan`, `domestik:deploy-staging`, `domestik:changelog` | `x.y.z-rc.<n>` | staging, si l'env existe |
| merge sur `main` | `domestik:branch-rules`, `domestik:release-version`, `domestik:promote`, `domestik:release-tag`, `domestik:deploy-prod` | `x.y.z` (digest du dernier rc de la branche fusionnée) | prod, auto ou manuel |
| merge sur `main` de `domestik/ci-setup` ou `domestik/ci-flow` (opérateur) | les mêmes jobs, qui ne font rien : `domestik:release-version` publie `DOMESTIK_RELEASE=false` | — | — |
| toujours | `domestik / status` (dernier stage) | | |

Garanties :

- `push` et `promote` ne sont **jamais** dans le même pipeline : le digest publié (`DOMESTIK_DIGEST`) est sans ambiguïté.
- `domestik:push` attend `domestik:test` (et `domestik:lint` dans une MR) : rien n'est publié dans Harbor avant les tests. Les déploiements dev et staging attendent `domestik:test` et `domestik:scan` (`needs` explicites), la prod attend `domestik:promote`, qui échoue si le code de `main` diffère de celui du rc (hors `CHANGELOG.md`).
- Release en trois temps : `domestik:release-version` lit la version dans la branche fusionnée et vérifie que `vx.y.z` est libre, `domestik:promote` publie l'image, puis `domestik:release-tag` crée le tag : un `promote` en échec ne laisse pas de tag orphelin.
- Un merge sur `main` qui n'est pas une release (branches de l'opérateur `domestik/ci-setup` et `domestik/ci-flow`, acceptées par `branch-rules` vers `main` seulement) ne tague, ne promeut et ne déploie rien (code 0, message dans le job). Si l'API ne peut pas dire quelle branche a été fusionnée, `domestik:release-version` échoue plutôt que de sauter une release.
- Le job staging tourne toujours sur `release/*` et `hotfix/*` : sans dossier `envs/staging/` dans le repo de config, `deploy` ne fait rien. Ajouter un env staging plus tard ne demande aucun changement du fichier CI. Le rc est construit et poussé dans tous les cas.
- `<n>` du rc : `CI_PIPELINE_IID` (GitLab), `github.run_number` (GitHub), croissant mais pas contigu par branche ; `promote` prend le plus grand `x.y.z-rc.<n>` du registre **construit depuis la branche fusionnée** : avec un merge commit, son label de révision est un ancêtre de la tête de la branche (`HEAD^2`) ; après un squash ou un rebase, son code est celui de `HEAD` hors `CHANGELOG.md`. Un rc du même numéro venu d'une autre branche est ignoré.
- `domestik:changelog` ne tourne qu'après tous les jobs qui valident le commit (test, push, scan, `deploy-staging` ; sur GitHub `test`, `build` et `deploy-staging`) : il pose lui-même le check `domestik / status` du commit de changelog sur GitHub, un rc en échec ne doit jamais le recevoir.
- Pas de prod sans tag : `domestik:deploy-prod` attend `domestik:promote` et `domestik:release-tag`.
- **Méthode de merge recommandée : merge commit** (réglage du projet posé à la mise en place, T10). Avec un squash, la version vient de l'API (MR/PR fusionnée) ; si l'API ne relie pas le commit à sa MR et que le message ne cite pas `release/x.y.z`, le merge passe pour un merge hors release (rien n'est tagué ni déployé, message dans `domestik:release-version`) : relancer la release à la main.
- Avec `prod_approval: manual` sur GitLab, un merge sur `main` hors release (branches `domestik/ci-*`) affiche quand même le job manuel `domestik:deploy-prod` : il ne ferait rien, inutile de le lancer (le pipeline reste « bloqué »).
- Sur GitLab, les jobs de déploiement déclarent un `environment:` : `domestik:deploy-dev` → `dev`, `domestik:deploy-staging` → `staging`, `domestik:deploy-prod` → `production`. `production` est l'environnement que l'opérateur Domestik protège (GitLab Premium) quand la prod est en approbation manuelle : sans ce nom, la protection n'aurait aucun effet. Sur GitHub, `deploy-prod-manual` utilise le même environnement `production`.
- Un déploiement à la fois par environnement (`resource_group` `domestik-deploy-<env>` sur GitLab, `concurrency` sur GitHub) ; `deploy` refuse une révision plus ancienne que celle en place.
- Pas de pipeline de tag (les tags `vx.y.z` sont créés par `release-tag`). Sur GitLab, une branche `feature/*` dont la MR est ouverte n'a que le pipeline de MR. La MR de retour vers `develop` après une release est ouverte par l'opérateur Domestik, pas par la CI.

**Prod manuelle sur GitHub** (`prod_approval: manual`) : le job `release` publie la version (image `x.y.z`, tag `vx.y.z`) mais ne déploie rien ; il l'annonce par une annotation (`::notice`) du run. Pour déployer, lancez le workflow sur `main` (onglet Actions, « Run workflow », ou `gh workflow run domestik.yml --ref main`) : le job `deploy-prod-manual` déploie la version du plus grand tag `v<x.y.z>` atteignable depuis `main` (image `x.y.z` du registre, même digest que la promotion), rien d'autre ne tourne. Lancé sur une autre branche, ou en `prod_approval: auto`, le déclenchement ne déploie rien. L'opérateur ajoute le déclencheur `workflow_dispatch:` au fichier du client dans ce mode. Quand l'offre GitHub permet des relecteurs obligatoires, l'environnement `production` ajoute en plus leur validation ; sinon (dépôt privé sur GitHub Free), le déclenchement manuel est le seul arrêt avant la prod.

Les jobs GitLab portent les noms des composants unitaires (`domestik:test`, `domestik:build`…) : le client les surcharge par leur nom. Sur GitHub, les jobs du workflow réutilisable s'appellent `branch-rules`, `lint`, `test`, `build` (build, push et scan, l'image reste sur le runner ; après `test` et `lint`), `deploy-dev`, `deploy-staging`, `changelog`, `release` (étapes `release-version`, `promote`, `release-tag`), `deploy-prod` ou `deploy-prod-manual`, `status`. Le workflow appelle les actions du catalogue en `@v1` : le tag flottant de la version majeure, déplacé à chaque release du catalogue.

## Entrées

| Nom | Type | Défaut | Description |
|---|---|---|---|
| `stack` | string | `auto` | Stack du dépôt pour `lint` et `test` : `auto` (détection : `go.mod`, `composer.json`, `requirements.txt` ou `pyproject.toml`, `package.json`), `node`, `python`, `php` ou `go`. |
| `path` | string | vide | Dossier du dépôt où tournent `lint` et `test`, et où la stack est détectée ; vide pour la racine. |
| `context` | string | vide | Contexte du build, relatif à la racine du dépôt ; vide pour `path`. |
| `dockerfile` | string | vide | Chemin du Dockerfile, depuis la racine du dépôt ; vide pour `<path>/Dockerfile`. |
| `strategy` | `auto` \| `dockerfile` \| `buildpack` | `auto` | `auto` : kaniko si le Dockerfile existe, sinon buildpacks. |
| `prod_approval` | string | `auto` | `manual` : GitLab, `domestik:deploy-prod` est un job manuel bloquant (`when: manual`) ; GitHub, le merge de release tague et promeut **sans déployer**, et la prod se déploie en lançant le workflow sur `main` (`workflow_dispatch`, job `deploy-prod-manual`, voir « Prod manuelle sur GitHub »). |

### Code dans un sous-dossier

Sans ces quatre entrées, le pipeline est le même qu'avant. Avec le code dans `apps/web` et le Dockerfile à la racine :

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/flow-gitflow@1
    inputs:
      path: apps/web
      context: .
      dockerfile: Dockerfile
```

Sur GitHub, les mêmes entrées se passent sous `with:` à l'appel du workflow `gitflow.yml`.

Limite : le lockfile doit être dans `path` (il n'est pas cherché à la racine), et seul npm est géré (DOM-109). En `strategy: auto`, si aucun Dockerfile n'est trouvé, que `path` est donné et que `context` désigne un autre dossier, le build échoue au lieu de construire autre chose que `path` : indiquer le Dockerfile avec `dockerfile`, retirer `context`, ou poser `strategy: buildpack`. Sur GitLab, écrire `dockerfile` sans `./` et non absolu : sinon l'image du job est choisie pour les buildpacks. Détails dans [build](build.md).

Un `dockerfile` donné et introuvable est une erreur. Sur GitLab, donner à `path` le dossier réel, pas un lien symbolique : `rules:exists` ne suit pas les liens. Sur GitLab, une variable `INPUT_CONTEXT`, `INPUT_DOCKERFILE` ou `INPUT_STRATEGY` déjà posée par le client l'emporte sur l'entrée du flow.

## Sorties

Aucune : le pipeline produit les images dans Harbor, les commits de `envs/<env>/image.yaml` dans le repo de config, le tag `vx.y.z` et `CHANGELOG.md` sur la branche de release. Les sorties des jobs (`DOMESTIK_DIGEST`, `DOMESTIK_TAG`, `DOMESTIK_VERSION`, `DOMESTIK_RELEASE`) passent d'un job à l'autre.

## Variables et secrets

Posés par l'opérateur Domestik (variables CI du projet GitLab, variables et secrets du dépôt GitHub) :

| Variable | Secret | Usage |
|---|---|---|
| `DOMESTIK_REGISTRY` | non | registre Harbor |
| `DOMESTIK_IMAGE` | non | dépôt de l'image dans Harbor |
| `DOMESTIK_REGISTRY_USER` | oui | robot Harbor du projet (push, scan) |
| `DOMESTIK_REGISTRY_PASSWORD` | oui | mot de passe du robot |
| `DOMESTIK_CONFIG_REPO` | non | URL HTTPS du repo de config, sans identifiants |
| `DOMESTIK_COMPONENT` | non | composant du dépôt, posé par l'opérateur : la CI écrit sous `components/<c>/` du repo de config ; vide pour un projet sans composants |
| `DOMESTIK_CONFIG_TOKEN` | oui | jeton d'écriture sur le repo de config ; sur GitLab, variable masquée et **protégée** (branches protégées seulement : celles des déploiements) ; sur GitHub, secret d'environnement (voir « Portée des secrets (GitHub) ») |
| `DOMESTIK_CONFIG_USER` | non | nom d'utilisateur du jeton du repo de config ; sur GitLab, variable protégée ; sur GitHub, variable Actions transmise aux jobs de déploiement |
| `DOMESTIK_RELEASE_TOKEN` | oui | GitLab seulement : project access token (rôle Maintainer, scopes `api` et `write_repository`), variable masquée et **protégée** : seuls les pipelines des branches protégées la reçoivent. Il pousse `CHANGELOG.md` sur la branche de release, lit la MR fusionnée et crée le tag ; son push déclenche le pipeline (nouveau rc). **`release/*` et `hotfix/*` doivent être des branches protégées** (l'opérateur les protège) : sur une branche non protégée, le jeton est vide et `domestik:changelog` échoue (`variable DOMESTIK_RELEASE_TOKEN is unset or empty`). |

Sur GitHub, aucun jeton de release : `github.token` pousse `CHANGELOG.md` et crée le tag. Son push ne déclenche aucun run (limite de GitHub) ; le job `changelog` pose donc lui-même le statut de commit `domestik / status` = success sur le commit du changelog, après avoir vérifié qu'il ne change que `CHANGELOG.md` : la PR `release/x.y.z` → `main` garde son check requis. Le fichier du client passe les trois secrets par leur nom (voir « Exemple GitHub » ; jamais tous les secrets du dépôt) et accorde `contents: write`, `pull-requests: write` et `statuses: write`. Réglages posés par l'opérateur : la règle de branche de `main` exige `domestik / status` **sans l'épingler à l'app GitHub Actions** (statut de commit posé par `github.token`), et les tags `v*` sont protégés sur GitLab (création réservée aux Maintainers : le jeton de release l'est) ; sur GitHub, par un ruleset de tags quand l'offre du compte le permet, sinon ils ne sont pas protégés (écart signalé dans le statut du Project, comme les autres replis de GitHub Free) : un collaborateur avec le droit d'écriture peut alors créer, déplacer ou supprimer un tag `v*`.

### Portée des secrets (GitLab)

L'opérateur ne pose pas les secrets en portée `*` mais dans des environnements, et chaque job qui en lit un déclare le sien. `action: access` donne les variables sans créer de déploiement. Les variables publiques (`DOMESTIK_REGISTRY`, `DOMESTIK_IMAGE`, `DOMESTIK_CONFIG_REPO`) restent en portée `*`.

| Secret | Environnements |
|---|---|
| `DOMESTIK_REGISTRY_USER`, `DOMESTIK_REGISTRY_PASSWORD` | `domestik-registry`, `dev`, `staging`, `production`, `prod` |
| `DOMESTIK_CONFIG_USER`, `DOMESTIK_CONFIG_TOKEN` | `dev`, `staging`, `production`, `prod` |
| `DOMESTIK_RELEASE_TOKEN` | `domestik-release` |

| Jobs | Environnement déclaré | Secrets reçus |
|---|---|---|
| `domestik:build`, `domestik:push`, `domestik:scan`, `domestik:promote` | `domestik-registry` (`access`) | `DOMESTIK_REGISTRY_*` |
| `domestik:changelog`, `domestik:release-version`, `domestik:release-tag` | `domestik-release` (`access`) | `DOMESTIK_RELEASE_TOKEN` |
| `domestik:deploy-dev`, `domestik:deploy-staging`, `domestik:deploy-prod` | `dev`, `staging`, `production` (déploiements) | `DOMESTIK_CONFIG_*`, `DOMESTIK_REGISTRY_*` |

`lint` et `test` ne reçoivent aucun de ces secrets.

**Limite** : une MR qui modifie `.gitlab-ci.yml` peut déclarer, dans un job de son choix, l'environnement `domestik-registry` ou tout environnement de déploiement qui porte les identifiants du registre (`dev`, `staging`, `production`, `prod`), et lire les identifiants Harbor du projet ; et `domestik:build`, qui construit le code de la branche, les reçoit quelle que soit la stratégie de build (Dockerfile ou buildpacks). La portée les retire des jobs de lint et de test, elle ne les protège pas contre qui peut modifier le code ou la CI.

### Portée des secrets (GitHub)

`DOMESTIK_CONFIG_TOKEN` est un secret d'environnement, posé dans `dev`, `staging` et `production`, chacun limité à ses branches de déploiement : `dev` à `develop` et `main`, `staging` à `release/*` et `hotfix/*`, `production` à `main`. Seuls les jobs qui le lisent déclarent un environnement : `deploy-dev` (`dev`), `deploy-staging` (`staging`), `deploy-prod` et `deploy-prod-manual` (`production`). Une règle de protection que vous posez sur un environnement (relecteurs, délai) s'applique à ces jobs. `DOMESTIK_REGISTRY_USER` et `DOMESTIK_REGISTRY_PASSWORD` restent des secrets de dépôt.

**Limites** :

- sur un dépôt privé en offre GitHub Free, les environnements ne sont pas disponibles : `DOMESTIK_CONFIG_TOKEN` reste un secret de dépôt, lisible par tout workflow du dépôt ;
- toute personne qui a l'accès en écriture peut pousser une branche `release/*` ou `hotfix/*` et atteindre `staging`, donc son jeton.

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
  statuses: write
jobs:
  # Le nom du job donne le check requis : « domestik / status ».
  domestik:
    uses: domestik-io/domestik-ci/.github/workflows/gitflow.yml@v1
    with:
      stack: node
      prod_approval: auto
    secrets:
      DOMESTIK_REGISTRY_USER: ${{ secrets.DOMESTIK_REGISTRY_USER }}
      DOMESTIK_REGISTRY_PASSWORD: ${{ secrets.DOMESTIK_REGISTRY_PASSWORD }}
      DOMESTIK_CONFIG_TOKEN: ${{ secrets.DOMESTIK_CONFIG_TOKEN }}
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

Garder les `needs` si vous redéfinissez un job : `domestik:push` attend `domestik:build`, `domestik:test` et `domestik:lint` (optionnel) ; les déploiements `domestik:test`, `domestik:scan`, `domestik:push` (dev, staging) ou `domestik:release-version`, `domestik:promote` et `domestik:release-tag` (prod) ; `domestik:release-tag` attend `domestik:promote` ; `domestik:changelog` attend le déploiement dev ou staging. Sur GitHub, un workflow réutilisable ne se surcharge pas job par job : ajoutez vos jobs à côté du job `domestik`, ou remplacez-le par les actions unitaires. Les trois cas sont dans [le guide de surcharge](../guide-surcharge.md).

Prod manuelle sur GitHub : le fichier du client déclare aussi `workflow_dispatch` (sans entrée) ; c'est ce que l'opérateur écrit avec `prod_approval: manual`.

```yaml github
# Fichier CI du projet : il vous appartient, Domestik ne le réécrit jamais.
name: domestik
on:
  push:
    branches: [main, develop, "feature/**", "release/**", "hotfix/**"]
  pull_request:
  workflow_dispatch:
permissions:
  contents: write
  pull-requests: write
  statuses: write
jobs:
  domestik:
    uses: domestik-io/domestik-ci/.github/workflows/gitflow.yml@v1
    with:
      stack: node
      prod_approval: manual
    secrets:
      DOMESTIK_REGISTRY_USER: ${{ secrets.DOMESTIK_REGISTRY_USER }}
      DOMESTIK_REGISTRY_PASSWORD: ${{ secrets.DOMESTIK_REGISTRY_PASSWORD }}
      DOMESTIK_CONFIG_TOKEN: ${{ secrets.DOMESTIK_CONFIG_TOKEN }}
```

## Compatibilité

| Plateforme | Support | Notes |
|---|---|---|
| GitLab Domestik | oui | `include: component:` du CI/CD Catalog |
| GitLab du client | oui | `include: remote:` du fichier publié d'une version (un seul fichier, sans include imbriqué) |
| GitHub | oui | runners avec Docker ; le dépôt `domestik-io/domestik-ci` doit être public |
| Gitea / Forgejo | non pris en charge | Domestik ne met en place la CI que sur GitLab et GitHub ; les actions ne sont pas vérifiées sur Forgejo Actions |
