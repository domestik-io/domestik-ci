# promote

## Rôle

Publie l'image validée (le dernier rc, ou la dernière image `dev-…`) sous son tag de release `x.y.z`, **sans reconstruire** : `crane copy` par digest, le digest de la release est donc celui de l'image qui a été testée. Job `domestik:promote`, qui publie le digest pour les jobs suivants (`deploy`).

Avant la copie, le composant vérifie que le code n'a pas changé depuis l'image validée : `git diff --no-renames --name-only <commit de l'image> HEAD` ne doit lister que `CHANGELOG.md`, le seul fichier que modifie la PR de release. La comparaison se fait sans détection de renommage : un fichier supprimé ou renommé en `CHANGELOG.md` compte comme un changement de code. Si un autre fichier diffère, le job **échoue** (« code differs from the validated image »), avec la liste des fichiers : aucun tag de release n'est créé, rien n'est déployé. Il faut alors produire une nouvelle image candidate (un nouveau rc) depuis ce code.

Le commit de l'image validée est lu dans son label `org.opencontainers.image.revision`, posé par [build](build.md). Le label fait foi : l'entrée `candidate_commit` ne sert que pour une image sans label, et si elle contredit le label le job échoue en nommant les deux commits (une entrée mal câblée ne peut donc pas désactiver la vérification).

Sur GitLab, `domestik:deploy` déclare `needs` sur `domestik:promote` (optionnel) : si promote échoue, le déploiement ne s'exécute pas. Un client qui surcharge `needs` de `domestik:deploy` pour la prod doit y garder `domestik:promote`.

Cas sans effet : si le tag de release existe déjà et pointe sur la même image (pipeline relancé), le job réussit sans rien copier. S'il pointe sur une autre image, le job échoue : les tags de release sont immuables dans Harbor.

## Entrées

| Nom | Type | Défaut | Description |
|---|---|---|---|
| `stage` | string | `deploy` | GitLab seulement : stage du job `domestik:promote`. |
| `environment` | string | `domestik-registry` | GitLab seulement : environnement qui porte les secrets du job (voir « Variables et secrets ») ; `dev` avec `candidate_from: parent`, qui lit le repo de config. |
| `candidate_tag` | string | vide | Tag de l'image validée dans Harbor, par exemple `1.4.0-rc.3` ou `dev-1234abcd`. Obligatoire sans `candidate_from`. |
| `candidate_from` | string | vide | Calcul du candidat à la place de `candidate_tag` (les deux ensemble sont refusés). `rc` : le plus grand `<release_tag>-rc.<n>` du registre (`crane ls`, tri numérique sur `n`) **construit depuis la branche fusionnée** : si `HEAD` est un commit de merge, son label de révision est un ancêtre (ou égal) de la tête de la branche `release/x.y.z` ou `hotfix/x.y.z` fusionnée (`HEAD^2`) ; sinon (squash, rebase, fast-forward), le code de sa révision est identique à `HEAD` hors `CHANGELOG.md` (`git diff --quiet <rev> HEAD -- . ':!CHANGELOG.md'`). Les autres rc du même numéro sont ignorés (Gitflow). `parent` : `dev-<8 premiers caractères de la base de la branche de release>`, `HEAD^2^1` (premier parent de la branche `domestik/release` fusionnée) ou `HEAD^1` sans merge commit (squash, fast-forward) : l'image du merge de travail d'où la MR de release est partie. Si `main` a avancé depuis, le contrôle du code fait échouer (Simple). En mode `parent`, l'image candidate doit en plus être **celle que dev fait tourner** : même digest que `envs/dev/image.yaml` du repo de config. Sinon (squash ou rebase d'une MR de release après un merge de travail dont l'image a échoué au scan ou n'est pas encore déployée), le composant échoue sans rien publier : relancez la release une fois ce commit déployé en dev. Ce contrôle ne s'applique qu'avant une publication : si `x.y.z` existe déjà avec le même digest (relance après un `release-tag` en échec), le composant le constate sans relire dev. |
| `component` | string | `DOMESTIK_COMPONENT`, sinon vide | Composant du projet, lu seulement avec `candidate_from: parent` : l'image de dev est celle de `components/<c>/envs/dev/image.yaml`. Le job échoue si `components/<c>/` manque, ou sans composant sur un repo de config qui a `components/`. |
| `release_tag` | string | GitLab : `DOMESTIK_VERSION` de `release-tag` ; GitHub : obligatoire | Tag de release, par exemple `1.4.0`. Vide avec `DOMESTIK_RELEASE=false` (sortie de `release-tag` : le merge sur `main` n'est pas une release) : rien à faire, le job réussit et écrit des sorties vides (le dotenv GitLab existe toujours). |
| `candidate_commit` | string | vide | Commit de l'image validée, utilisé seulement si l'image n'a pas de label `org.opencontainers.image.revision`. Contredire le label fait échouer le job. |

## Sorties

| Sortie | GitLab | GitHub |
|---|---|---|
| digest (`sha256:…`) | variable `DOMESTIK_DIGEST` (artifact dotenv `promote.env`), visible des jobs qui ont `needs: domestik:promote` | `steps.<id>.outputs.digest` |
| tag de release (l'entrée `release_tag`) | variable `DOMESTIK_TAG` (même artifact), tag par défaut de `deploy` | `steps.<id>.outputs.tag` |

Le digest est aussi écrit sur la sortie standard du script.

## Variables et secrets

| Variable | Secret | Usage |
|---|---|---|
| `DOMESTIK_IMAGE` | non | dépôt de l'image dans Harbor |
| `DOMESTIK_REGISTRY` | non | registre Harbor |
| `DOMESTIK_REGISTRY_USER` | oui | robot Harbor du projet (droit push) |
| `DOMESTIK_REGISTRY_PASSWORD` | oui | mot de passe du robot |
| `DOMESTIK_CONFIG_REPO` | non | `candidate_from: parent` seulement : URL du repo de config, lu pour comparer l'image candidate à `envs/dev/image.yaml` |
| `DOMESTIK_COMPONENT` | non | `candidate_from: parent` seulement : composant du dépôt, valeur par défaut de l'entrée `component` |
| `DOMESTIK_CONFIG_TOKEN` | oui | `candidate_from: parent` seulement : jeton de lecture du repo de config (sur GitLab, variable protégée : branches protégées seulement) |
| `DOMESTIK_CONFIG_USER` | non | `candidate_from: parent` seulement : nom d'utilisateur du jeton (défaut `x-access-token`) |

Le commit de l'image validée doit être dans le clone. Sur GitLab, le job force `GIT_DEPTH: "0"` (historique complet). Sur GitHub, le `checkout` est en profondeur 1 : le script récupère lui-même le commit avec `git fetch --depth=1 origin <sha>`, ce qui demande que le jeton de `checkout` reste utilisable (comportement par défaut).

**Portée (GitLab)** : `DOMESTIK_REGISTRY_USER` et `DOMESTIK_REGISTRY_PASSWORD` sont posées dans les environnements `domestik-registry`, `dev`, `staging`, `production` et `prod` ; `DOMESTIK_CONFIG_USER` et `DOMESTIK_CONFIG_TOKEN` dans `dev`, `staging`, `production` et `prod` seulement. `domestik:promote` déclare l'environnement de l'entrée `environment`, avec `action: access` (les variables, sans créer de déploiement). Avec `candidate_from: parent`, passez `environment: dev` : le défaut, `domestik-registry`, ne porte pas le jeton du repo de config. `lint` et `test` ne reçoivent aucun de ces secrets.

**Limite** : une MR qui modifie `.gitlab-ci.yml` peut déclarer, dans un job de son choix, l'environnement `domestik-registry` ou tout environnement de déploiement qui porte les identifiants du registre (`dev`, `staging`, `production`, `prod`), et lire les identifiants Harbor du projet ; et `domestik:build`, qui construit le code de la branche, les reçoit quelle que soit la stratégie de build (Dockerfile ou buildpacks). La portée les retire des jobs de lint et de test, elle ne les protège pas contre qui peut modifier le code ou la CI.

## Exemple GitLab

```yaml gitlab
stages: [deploy]
include:
  - component: $CI_SERVER_FQDN/domestik/ci/promote@1
    inputs:
      candidate_tag: 1.4.0-rc.3
      release_tag: 1.4.0
  - component: $CI_SERVER_FQDN/domestik/ci/deploy@1
    inputs:
      env: prod
      tag: 1.4.0
```

## Exemple GitHub

```yaml github
name: release
on:
  push:
    tags: ["v*"]
jobs:
  promote:
    runs-on: ubuntu-24.04
    env:
      DOMESTIK_REGISTRY: ${{ vars.DOMESTIK_REGISTRY }}
      DOMESTIK_IMAGE: ${{ vars.DOMESTIK_IMAGE }}
      DOMESTIK_REGISTRY_USER: ${{ secrets.DOMESTIK_REGISTRY_USER }}
      DOMESTIK_REGISTRY_PASSWORD: ${{ secrets.DOMESTIK_REGISTRY_PASSWORD }}
    steps:
      - uses: actions/checkout@v5
      # Flow Simple : l'image validée porte le tag dev-<sha court 8> du commit testé.
      - id: sha
        run: echo "short=${GITHUB_SHA::8}" >>"$GITHUB_OUTPUT"
      - id: promote
        uses: domestik-io/domestik-ci/actions/promote@v1
        with:
          candidate_tag: dev-${{ steps.sha.outputs.short }}
          release_tag: 1.4.0
      - run: echo "digest ${{ steps.promote.outputs.digest }}"
```

## Surcharger

Promouvoir seulement sur un tag de version :

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/promote@1
    inputs:
      candidate_tag: 1.4.0-rc.3
      release_tag: 1.4.0
"domestik:promote":
  rules:
    - if: $CI_COMMIT_TAG
```

La vérification du code ne se désactive pas : sans elle, la release ne serait plus l'image validée. Pour promouvoir autrement, remplacer le job `domestik:promote` par ses propres commandes. Voir [le guide de surcharge](../guide-surcharge.md).

## Compatibilité

| Plateforme | Support | Notes |
|---|---|---|
| GitLab Domestik | oui | runner Domestik, sous gVisor |
| GitLab du client | oui | `include: remote:` d'une version publiée ; runner du client avec exécuteur Docker ou Kubernetes |
| GitHub | oui | runner avec Docker, étape lancée sur l'hôte du runner (pas dans un job `container:`) ; runners hébergés par GitHub : oui |
| Gitea / Forgejo | non pris en charge | Domestik ne met en place la CI que sur GitLab et GitHub ; les actions ne sont pas vérifiées sur Forgejo Actions |
