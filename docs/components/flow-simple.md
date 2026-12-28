# flow-simple

## Rôle

Le pipeline Simple complet du client, en un seul include : il assemble les composants du catalogue selon le tableau 7.1 de la spec. Une seule branche longue, `main` ; un changelog propre et une version calculée depuis le dernier tag (modèle release-please). GitLab : composant `flow-simple` ; GitHub : workflow réutilisable `.github/workflows/simple.yml`.

| Événement | Jobs (GitLab) | Image Harbor | Déploiement |
|---|---|---|---|
| push d'une branche (hors `main`) | `domestik:branch-rules`, `domestik:lint`, `domestik:test`, `domestik:build` (contrôle, sans push) | — | — |
| MR vers `main` | `domestik:branch-rules`, `domestik:lint`, `domestik:test`, `domestik:build`, `domestik:push`, `domestik:scan` | `build-<id du pipeline>` (temporaire) | — |
| merge de travail sur `main` | `domestik:branch-rules`, `domestik:test`, `domestik:build`, `domestik:push`, `domestik:scan`, `domestik:deploy-dev`, `domestik:changelog` | `dev-<sha court>` | dev |
| MR de release `domestik/release` → `main` | `domestik:branch-rules`, `domestik:release-check` (échoue si la MR change autre chose que `CHANGELOG.md`) | — | — |
| merge de la MR de release | `domestik:branch-rules`, `domestik:release-version`, `domestik:promote`, `domestik:release-tag`, `domestik:deploy-prod` | `x.y.z` (digest de l'image dev d'où la MR de release est partie) | prod, auto ou manuel |
| toujours | `domestik / status` (dernier stage) | | |

Fonctionnement :

- À chaque merge de travail sur `main`, une fois `main` déployé en dev, [changelog](changelog.md) calcule la version suivante depuis le dernier tag `v*` (`feat` → mineure, `fix` → patch, `!`/`BREAKING CHANGE` → majeure, hors convention → patch) et ouvre ou met à jour l'unique MR `domestik/release` → `main`, qui ne modifie que `CHANGELOG.md`. Rien depuis le dernier tag : rien n'est ouvert. **Dépôt sans tag `v*` : la première MR de release propose `0.1.0`**, quels que soient les commits (pas de saut direct en `1.0.0` : renommez la version dans la MR si vous voulez une autre première version).
- La MR de release a son propre pipeline : `domestik:release-check` (stage `test`) échoue si elle change autre chose que `CHANGELOG.md` (un commit ajouté à la main sur `domestik/release` publierait du code jamais déployé en dev). Sans ce job, GitLab ne créerait pas de pipeline (jobs `.pre`/`.post` seuls) et la MR n'aurait pas de check.
- **Méthode de merge recommandée : merge commit** (réglage du projet posé à la mise en place, T10). Après un squash, `promote` prend l'image du parent du commit (`HEAD^1`) : si `main` a avancé depuis l'ouverture de la MR de release (et que le pipeline du nouveau merge n'a pas encore rafraîchi la MR), c'est l'image du `main` le plus récent qui est candidate, avec un `CHANGELOG.md` qui ne liste pas ces derniers commits. Avec un merge commit, `promote` refuse ce cas. Dans tous les cas, `promote` ne publie que l'image **déployée en dev** (même digest que `envs/dev/image.yaml` du repo de config) : une image qui a échoué au scan ou dont le déploiement en dev n'a pas encore eu lieu est refusée, et la release se relance après le déploiement en dev.
- Le merge de cette MR est reconnu à son message de commit, ancré au début et sensible à la casse : il commence par `Merge branch 'domestik/release' ` (merge commit) ou par `chore(release): ` (squash, fast-forward, titre de la MR). Sur GitHub : `chore(release): ` (squash, rebase) ou `Merge pull request #<n> from <owner>/domestik/release` (merge commit) ; les fonctions `startsWith`/`contains` de GitHub ignorent la casse. **Ne modifiez pas ce message au merge** : sinon le merge passe pour un merge de travail, et [changelog](changelog.md) échoue en le signalant (`HEAD` ne change que `CHANGELOG.md` d'une version non taguée) au lieu de rouvrir la même MR.
- Au merge, [release-tag](release-tag.md) (`domestik:release-version`) lit la version dans `CHANGELOG.md` et vérifie que `vx.y.z` est libre ; [promote](promote.md) publie sous `x.y.z` l'image `dev-<sha court>` de la base de la branche `domestik/release` (`HEAD^2^1`, ou `HEAD^1` après un squash : le merge de travail d'où la MR est partie, celui qui tourne en dev), après avoir vérifié que seul `CHANGELOG.md` diffère — si `main` a avancé depuis, la release est refusée jusqu'à ce que la MR de release soit rafraîchie par le pipeline du nouveau merge ; ensuite seulement `domestik:release-tag` crée `vx.y.z`, et `deploy` met la prod à jour.

Garanties :

- `push` et `promote` ne sont **jamais** dans le même pipeline ; `domestik:push` attend `domestik:test` (et `domestik:lint` dans une MR) : rien n'est publié dans Harbor avant les tests ; les déploiements attendent `domestik:test` et `domestik:scan` (dev) ou `domestik:promote` et `domestik:release-tag` (prod : pas de prod sans tag) ; le tag `vx.y.z` n'est créé qu'après un `promote` réussi ; `domestik:changelog` attend `domestik:deploy-dev` (sur GitHub `test`, `build` et `deploy-dev`) avant de poser le statut de la PR de release.
- Sur GitLab, les jobs de déploiement déclarent un `environment:` : `domestik:deploy-dev` → `dev`, `domestik:deploy-prod` → `production`. `production` est l'environnement que l'opérateur Domestik protège (GitLab Premium) quand la prod est en approbation manuelle : sans ce nom, la protection n'aurait aucun effet. Sur GitHub, `deploy-prod-manual` utilise le même environnement `production`.
- Un déploiement à la fois par environnement ; `deploy` refuse une révision plus ancienne que celle en place.
- Pas de pipeline de tag ; sur GitLab, une branche dont la MR est ouverte n'a que le pipeline de MR, et la branche `domestik/release` n'a que le sien.

**Prod manuelle sur GitHub** (`prod_approval: manual`) : le job `release` publie la version (image `x.y.z`, tag `vx.y.z`) mais ne déploie rien ; il l'annonce par une annotation (`::notice`) du run. Pour déployer, lancez le workflow sur `main` (onglet Actions, « Run workflow », ou `gh workflow run domestik.yml --ref main`) : le job `deploy-prod-manual` déploie la version du plus grand tag `v<x.y.z>` atteignable depuis `main` (image `x.y.z` du registre, même digest que la promotion), rien d'autre ne tourne. Lancé sur une autre branche, ou en `prod_approval: auto`, le déclenchement ne déploie rien. L'opérateur ajoute le déclencheur `workflow_dispatch:` au fichier du client dans ce mode. Quand l'offre GitHub permet des relecteurs obligatoires, l'environnement `production` ajoute en plus leur validation ; sinon (dépôt privé sur GitHub Free), le déclenchement manuel est le seul arrêt avant la prod.

Les jobs GitLab portent les noms des composants unitaires (`domestik:test`…) : le client les surcharge par leur nom. Sur GitHub, les jobs s'appellent `branch-rules`, `lint`, `test`, `build` (build, push et scan, après `test` et `lint`), `release-check`, `deploy-dev`, `changelog`, `release` (étapes `release-version`, `promote`, `release-tag`), `deploy-prod` ou `deploy-prod-manual`, `status`. Le workflow appelle les actions du catalogue en `@v1` : le tag flottant de la version majeure, déplacé à chaque release du catalogue (vous recevez les correctifs de la v1 sans changer votre fichier).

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
  - component: $CI_SERVER_FQDN/domestik/ci/flow-simple@1
    inputs:
      path: apps/web
      context: .
      dockerfile: Dockerfile
```

Sur GitHub, les mêmes entrées se passent sous `with:` à l'appel du workflow `simple.yml`.

Limite : le lockfile doit être dans `path` (il n'est pas cherché à la racine), et seul npm est géré (DOM-109). En `strategy: auto`, si aucun Dockerfile n'est trouvé, que `path` est donné et que `context` désigne un autre dossier, le build échoue au lieu de construire autre chose que `path` : indiquer le Dockerfile avec `dockerfile`, retirer `context`, ou poser `strategy: buildpack`. Sur GitLab, écrire `dockerfile` sans `./` et non absolu : sinon l'image du job est choisie pour les buildpacks. Détails dans [build](build.md).

Un `dockerfile` donné et introuvable est une erreur. Sur GitLab, donner à `path` le dossier réel, pas un lien symbolique : `rules:exists` ne suit pas les liens. Sur GitLab, une variable `INPUT_CONTEXT`, `INPUT_DOCKERFILE` ou `INPUT_STRATEGY` déjà posée par le client l'emporte sur l'entrée du flow.

## Sorties

Aucune : le pipeline produit les images dans Harbor, les commits de `envs/<env>/image.yaml` dans le repo de config, la MR de release (`CHANGELOG.md`) et le tag `vx.y.z`. Les sorties des jobs (`DOMESTIK_DIGEST`, `DOMESTIK_TAG`, `DOMESTIK_VERSION`, `DOMESTIK_RELEASE`) passent d'un job à l'autre.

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
| `DOMESTIK_RELEASE_TOKEN` | oui | GitLab seulement : project access token (rôle Maintainer, scopes `api` et `write_repository`), variable masquée et **protégée** : seuls les pipelines des branches protégées la reçoivent (`main`, où tournent `changelog` et la release). Il pousse `domestik/release`, ouvre la MR de release et crée le tag ; ses pushs déclenchent le pipeline de la MR. |

Sur GitHub, aucun jeton de release : `github.token` pousse `domestik/release`, ouvre la PR et crée le tag. Ses pushs ne déclenchent aucun run (limite de GitHub) ; le job `changelog` pose donc lui-même le statut de commit `domestik / status` = success sur le commit de la PR, après avoir vérifié qu'il ne change que `CHANGELOG.md`. Le fichier du client passe les trois secrets par leur nom (voir « Exemple GitHub » ; jamais tous les secrets du dépôt) et accorde `contents: write`, `pull-requests: write` et `statuses: write`. Réglages du dépôt, posés par l'opérateur :

- **Settings → Actions → General → « Allow GitHub Actions to create and approve pull requests »** : sans lui, `changelog` ne peut pas ouvrir la PR de release ;
- la règle de branche de `main` exige le check `domestik / status` **sans l'épingler à l'app GitHub Actions** (source « any source ») : le statut de la PR de release est un statut de commit posé par `github.token`, pas un check run ;
- les tags `v*` sont protégés sur GitLab (création réservée aux Maintainers : le jeton de release l'est) ; sur GitHub, par un ruleset de tags quand l'offre du compte le permet, sinon ils ne sont pas protégés (écart signalé dans le statut du Project, comme les autres replis de GitHub Free) : un collaborateur avec le droit d'écriture peut alors créer, déplacer ou supprimer un tag `v*`.

### Portée des secrets (GitLab)

L'opérateur ne pose pas les secrets en portée `*` mais dans des environnements, et chaque job qui en lit un déclare le sien. `action: access` donne les variables sans créer de déploiement. Les variables publiques (`DOMESTIK_REGISTRY`, `DOMESTIK_IMAGE`, `DOMESTIK_CONFIG_REPO`) restent en portée `*`.

| Secret | Environnements |
|---|---|
| `DOMESTIK_REGISTRY_USER`, `DOMESTIK_REGISTRY_PASSWORD` | `domestik-registry`, `dev`, `staging`, `production`, `prod` |
| `DOMESTIK_CONFIG_USER`, `DOMESTIK_CONFIG_TOKEN` | `dev`, `staging`, `production`, `prod` |
| `DOMESTIK_RELEASE_TOKEN` | `domestik-release` |

| Jobs | Environnement déclaré | Secrets reçus |
|---|---|---|
| `domestik:build`, `domestik:push`, `domestik:scan` | `domestik-registry` (`access`) | `DOMESTIK_REGISTRY_*` |
| `domestik:promote` | `dev` (`access`) : il lit aussi le repo de config | `DOMESTIK_REGISTRY_*`, `DOMESTIK_CONFIG_*` |
| `domestik:changelog`, `domestik:release-version`, `domestik:release-tag` | `domestik-release` (`access`) | `DOMESTIK_RELEASE_TOKEN` |
| `domestik:deploy-dev`, `domestik:deploy-prod` | `dev`, `production` (déploiements) | `DOMESTIK_CONFIG_*`, `DOMESTIK_REGISTRY_*` |

`lint` et `test` ne reçoivent aucun de ces secrets. `domestik:release-check` n'en lit aucun et ne déclare pas d'environnement.

**Limite** : une MR qui modifie `.gitlab-ci.yml` peut déclarer, dans un job de son choix, l'environnement `domestik-registry` ou tout environnement de déploiement qui porte les identifiants du registre (`dev`, `staging`, `production`, `prod`), et lire les identifiants Harbor du projet ; et `domestik:build`, qui construit le code de la branche, les reçoit quelle que soit la stratégie de build (Dockerfile ou buildpacks). La portée les retire des jobs de lint et de test, elle ne les protège pas contre qui peut modifier le code ou la CI.

### Portée des secrets (GitHub)

`DOMESTIK_CONFIG_TOKEN` est un secret d'environnement, posé dans `dev` et `production`, limités à la branche de déploiement, `main`. Seuls les jobs qui le lisent déclarent un environnement : `deploy-dev` et `release` (`dev` : `promote` lit le repo de config), `deploy-prod` et `deploy-prod-manual` (`production`). Une règle de protection que vous posez sur un environnement (relecteurs, délai) s'applique à ces jobs. `DOMESTIK_REGISTRY_USER` et `DOMESTIK_REGISTRY_PASSWORD` restent des secrets de dépôt.

**Limite** : sur un dépôt privé en offre GitHub Free, les environnements ne sont pas disponibles : `DOMESTIK_CONFIG_TOKEN` reste un secret de dépôt, lisible par tout workflow du dépôt.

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
  statuses: write
jobs:
  # Le nom du job donne le check requis : « domestik / status ».
  domestik:
    uses: domestik-io/domestik-ci/.github/workflows/simple.yml@v1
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
  - component: $CI_SERVER_FQDN/domestik/ci/flow-simple@1
"domestik:test":
  script:
    - npm ci
    - npm run test:ci
```

Garder les `needs` si vous redéfinissez un job : `domestik:push` attend `domestik:build`, `domestik:test` et `domestik:lint` (optionnel) ; les déploiements `domestik:test`, `domestik:scan`, `domestik:push` (dev) ou `domestik:release-version`, `domestik:promote` et `domestik:release-tag` (prod) ; `domestik:release-tag` attend `domestik:promote` ; `domestik:changelog` attend le déploiement dev ou staging. Sur GitHub, un workflow réutilisable ne se surcharge pas job par job : ajoutez vos jobs à côté du job `domestik`, ou remplacez-le par les actions unitaires. Les trois cas sont dans [le guide de surcharge](../guide-surcharge.md).

Prod manuelle sur GitHub : le fichier du client déclare aussi `workflow_dispatch` (sans entrée) ; c'est ce que l'opérateur écrit avec `prod_approval: manual`.

```yaml github
# Fichier CI du projet : il vous appartient, Domestik ne le réécrit jamais.
name: domestik
on:
  push:
    branches: ["**"]
  pull_request:
  workflow_dispatch:
permissions:
  contents: write
  pull-requests: write
  statuses: write
jobs:
  domestik:
    uses: domestik-io/domestik-ci/.github/workflows/simple.yml@v1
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
