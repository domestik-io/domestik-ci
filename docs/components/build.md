# build

## Rôle

Construit l'image de l'application, **sans démon Docker ni privilège** (sur GitLab Domestik, le job tourne sous gVisor). Job `domestik:build`.

- **Dockerfile présent** : kaniko (fork maintenu `osscontainertools/kaniko`) construit l'image sans la pousser et l'écrit dans `image.tar`.
- **Pas de Dockerfile** : buildpacks Paketo (`lifecycle creator`). Builder `paketobuildpacks/builder-jammy-base` (Node, Python, Go ; image de run `run-jammy-base`) ; pour un projet PHP (`composer.json` dans le répertoire de build ; sur GitLab, un `composer.json` à la racine ou dans `path` suffit aussi à prendre ce builder, plus gros), `paketobuildpacks/builder-jammy-full`, seul builder Paketo qui embarque le buildpack PHP. Versions épinglées dans `images.env`. lifecycle ne sait que pousser : l'image part sous un tag temporaire `build-<id du pipeline>`, et son adresse par digest est écrite dans `image.ref`. Ces tags `build-*` sont à nettoyer par une règle de rétention Harbor.

Dans les deux cas, l'image porte le label `org.opencontainers.image.revision` : le SHA du commit construit (`$CI_COMMIT_SHA` sur GitLab, `github.sha` sur GitHub). Le composant [promote](promote.md) s'en sert pour vérifier que le code mis en prod est bien celui de l'image validée. Avec kaniko, c'est l'option `--label` ; avec les buildpacks, la variable `BP_OCI_REVISION` de la plateforme, lue par le buildpack Paketo `image-labels`.

Les buildpacks Paketo se configurent par des variables `BP_*` (`BP_NODE_VERSION`, `BP_PHP_SERVER`…) : toutes celles du job leur sont passées, comme `pack build --env`, sur GitLab (variables CI/CD du projet, ou `variables:` d'un job surchargé) comme sur GitHub (`env:` du job ou de l'étape, par exemple `BP_NODE_VERSION: ${{ vars.BP_NODE_VERSION }}`). Pour un projet Node (`package.json` sans `composer.json`) dont `package.json` définit un script `build` (`next build`, `vite build`, `tsc`…), `BP_NODE_RUN_SCRIPTS` vaut `build` s'il n'est pas posé : Paketo ne lance aucun script npm sans lui, et une application Next.js n'aurait pas de build. Posez `BP_NODE_RUN_SCRIPTS` (liste de scripts séparés par des virgules) pour en lancer d'autres. Pour un projet PHP (`composer.json`) qui a des fichiers PHP dans `public/` (Laravel, Symfony), `BP_PHP_WEB_DIR` vaut `public` s'il n'est pas posé : le défaut de Paketo, `htdocs`, ferait échouer la détection.

Les couches sont construites dans `/layers` (`CNB_LAYERS_DIR` pour un autre chemin, jamais sous `/tmp`) : ce chemin est inscrit dans l'image, et le launcher y lit `config/metadata.toml` au démarrage. Sous `/tmp`, le volume que la plateforme monte sur `/tmp` les masquerait et l'application ne démarrerait pas.

Le composant [push](push.md) publie ensuite l'image au bon tag, à partir de `image.tar` ou `image.ref`, sans reconstruire.

## Entrées

| Nom | Type | Défaut | Description |
|---|---|---|---|
| `stage` | string | `build` | GitLab seulement : stage du job `domestik:build`. |
| `path` | string | vide | Dossier du composant dans le dépôt ; vide pour la racine. |
| `context` | string | vide | Répertoire de build, relatif à la racine du dépôt ; vide pour `path`, ou la racine. |
| `dockerfile` | string | vide | Chemin du Dockerfile, depuis la racine du dépôt (ou absolu) ; vide pour `<path>/Dockerfile`, ou `Dockerfile`. |
| `strategy` | `auto` \| `dockerfile` \| `buildpack` | `auto` | `auto` : kaniko si le Dockerfile existe, sinon buildpacks. |

### Code dans un sous-dossier

`path` donne les valeurs par défaut de `context` et de `dockerfile`. Avec le code dans `apps/web` et le Dockerfile à la racine :

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/build@1
    inputs:
      path: apps/web
      context: .
      dockerfile: Dockerfile
```

- `path` suit des règles strictes : chemin relatif (lettres, chiffres, `.`, `_`, `-` et `/`), sans segment `.` ni `..`, 255 caractères au plus.
- `context` et `dockerfile` acceptent aussi les formes publiées depuis la 1.0 (`./app`, `app/`, chemin absolu), sans segment `..` et sans sortir du dépôt.
- Aucun des trois ne peut mener hors du dépôt, même par un lien symbolique.
- En `strategy: auto`, si aucun Dockerfile n'est trouvé, que `path` est donné et que `context` désigne un autre dossier, le job échoue : les buildpacks construiraient autre chose que `path`, sans le dire. Trois sorties : indiquer le Dockerfile avec `dockerfile`, retirer `context` pour que les buildpacks construisent `path`, ou poser `strategy: buildpack` pour construire `context` exprès.
- Un `dockerfile` donné et introuvable est une erreur. Exception : le composant unitaire (ou l'action) sans `path` se replie sur les buildpacks en `auto`, comme avant.
- Sur GitLab, donner à `path` le dossier réel, pas un lien symbolique : `rules:exists` ne suit pas les liens.
- `image.tar` et `image.ref` restent à la racine du dépôt.
- Sur GitLab, écrire `dockerfile` sans `./` et non absolu : sinon l'image du job est choisie pour les buildpacks.

## Sorties

| Fichier | Quand | Contenu |
|---|---|---|
| `image.tar` | stratégie `dockerfile` | archive de l'image (kaniko `--no-push --tar-path`) |
| `image.ref` | stratégie `buildpack` | `<DOMESTIK_IMAGE>@sha256:…` de l'image temporaire |

Sur GitLab, ce sont des artifacts du job (1 jour), lus par `domestik:push`.

**Taille de `image.tar` sur GitLab** : un artifact est limité à 100 Mo par défaut, et une image Node ou Python dépasse souvent ce seuil ; l'envoi de l'artifact échoue alors, et `domestik:push` ne trouve pas l'image. Domestik relève la limite sur son GitLab. Sur le GitLab d'un client, relever la taille maximale des artifacts du projet ou de l'instance (`max_artifacts_size`).

## Variables et secrets

| Variable | Secret | Usage |
|---|---|---|
| `DOMESTIK_IMAGE` | non | dépôt de l'image dans Harbor (`<registre>/<projet>/<dépôt>`) |
| `DOMESTIK_REGISTRY` | non | registre Harbor (buildpacks seulement) |
| `DOMESTIK_REGISTRY_USER` | oui | robot Harbor du projet (buildpacks seulement) |
| `DOMESTIK_REGISTRY_PASSWORD` | oui | mot de passe du robot (buildpacks seulement) |

Posées par Domestik dans les variables CI du projet (GitLab) ou les variables et secrets Actions (GitHub).

**Portée (GitLab)** : l'opérateur pose `DOMESTIK_REGISTRY_USER` et `DOMESTIK_REGISTRY_PASSWORD` dans les environnements `domestik-registry`, `dev`, `staging`, `production` et `prod`, pas en portée `*`. `domestik:build` déclare `environment: {name: domestik-registry, action: access}` : il reçoit les variables sans créer de déploiement. `lint` et `test` ne reçoivent aucun de ces secrets.

**Limite** : une MR qui modifie `.gitlab-ci.yml` peut déclarer, dans un job de son choix, l'environnement `domestik-registry` ou tout environnement de déploiement qui porte les identifiants du registre (`dev`, `staging`, `production`, `prod`), et lire les identifiants Harbor du projet ; et `domestik:build`, qui construit le code de la branche, les reçoit quelle que soit la stratégie de build (Dockerfile ou buildpacks). La portée les retire des jobs de lint et de test, elle ne les protège pas contre qui peut modifier le code ou la CI.

## Exemple GitLab

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/build@1
```

## Exemple GitHub

```yaml github
name: ci
on: push
jobs:
  build:
    runs-on: ubuntu-24.04
    env:
      DOMESTIK_REGISTRY: ${{ vars.DOMESTIK_REGISTRY }}
      DOMESTIK_IMAGE: ${{ vars.DOMESTIK_IMAGE }}
      DOMESTIK_REGISTRY_USER: ${{ secrets.DOMESTIK_REGISTRY_USER }}
      DOMESTIK_REGISTRY_PASSWORD: ${{ secrets.DOMESTIK_REGISTRY_PASSWORD }}
    steps:
      - uses: actions/checkout@v5
      - uses: domestik-io/domestik-ci/actions/build@v1
```

## Surcharger

Dockerfile ailleurs qu'à la racine, ou buildpacks imposés malgré un Dockerfile :

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/build@1
    inputs:
      context: app
      dockerfile: app/Dockerfile.prod
```

```yaml github
name: ci
on: push
jobs:
  build:
    runs-on: ubuntu-24.04
    env:
      DOMESTIK_REGISTRY: ${{ vars.DOMESTIK_REGISTRY }}
      DOMESTIK_IMAGE: ${{ vars.DOMESTIK_IMAGE }}
      DOMESTIK_REGISTRY_USER: ${{ secrets.DOMESTIK_REGISTRY_USER }}
      DOMESTIK_REGISTRY_PASSWORD: ${{ secrets.DOMESTIK_REGISTRY_PASSWORD }}
    steps:
      - uses: actions/checkout@v5
      - uses: domestik-io/domestik-ci/actions/build@v1
        with:
          strategy: buildpack
```

Pour utiliser un autre outil de build, remplacez `domestik:build` par votre job, à condition de laisser `image.tar` (archive docker ou OCI) ou `image.ref` pour `domestik:push`. Voir [le guide de surcharge](../guide-surcharge.md).

## Compatibilité

| Plateforme | Support | Notes |
|---|---|---|
| GitLab Domestik | oui | runner Domestik, sous gVisor |
| GitLab du client | oui | `include: remote:` d'une version publiée ; runner du client avec exécuteur Docker ou Kubernetes |
| GitHub | oui | runner avec Docker, étape lancée sur l'hôte du runner (pas dans un job `container:`) ; runners hébergés par GitHub : oui |
| Gitea / Forgejo | non pris en charge | Domestik ne met en place la CI que sur GitLab et GitHub ; les actions ne sont pas vérifiées sur Forgejo Actions |
