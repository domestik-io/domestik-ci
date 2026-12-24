# push

## Rôle

Publie l'image construite par [build](build.md) dans Harbor, sous `$DOMESTIK_IMAGE:<tag>`, avec `crane` : `crane push` de `image.tar`, ou `crane copy` par digest de `image.ref` (aucune reconstruction). Job `domestik:push`, qui publie le digest de l'image pour les jobs suivants (`scan`, `deploy`).

Les tags semver (`1.2.3`, `1.2.3-rc.1`) sont immuables dans Harbor : pousser deux fois le même échoue.

## Entrées

| Nom | Type | Défaut | Description |
|---|---|---|---|
| `stage` | string | `build` | GitLab seulement : stage du job `domestik:push`. |
| `tag` | string | GitLab : `dev-$CI_COMMIT_SHORT_SHA` ; GitHub : obligatoire | Tag de l'image dans Harbor. |

## Sorties

| Sortie | GitLab | GitHub |
|---|---|---|
| digest (`sha256:…`) | variable `DOMESTIK_DIGEST` (artifact dotenv `push.env`), visible des jobs qui ont `needs: domestik:push` | `steps.<id>.outputs.digest` |
| tag (l'entrée `tag`) | variable `DOMESTIK_TAG` (même artifact), tag par défaut de `deploy` | `steps.<id>.outputs.tag` |

## Variables et secrets

| Variable | Secret | Usage |
|---|---|---|
| `DOMESTIK_IMAGE` | non | dépôt de l'image dans Harbor |
| `DOMESTIK_REGISTRY` | non | registre Harbor |
| `DOMESTIK_REGISTRY_USER` | oui | robot Harbor du projet (droit push) |
| `DOMESTIK_REGISTRY_PASSWORD` | oui | mot de passe du robot |

**Portée (GitLab)** : l'opérateur pose `DOMESTIK_REGISTRY_USER` et `DOMESTIK_REGISTRY_PASSWORD` dans les environnements `domestik-registry`, `dev`, `staging`, `production` et `prod`, pas en portée `*`. `domestik:push` déclare `environment: {name: domestik-registry, action: access}` : il reçoit les variables sans créer de déploiement. `lint` et `test` ne reçoivent aucun de ces secrets.

**Limite** : une MR qui modifie `.gitlab-ci.yml` peut déclarer, dans un job de son choix, l'environnement `domestik-registry` ou tout environnement de déploiement qui porte les identifiants du registre (`dev`, `staging`, `production`, `prod`), et lire les identifiants Harbor du projet ; et `domestik:build`, qui construit le code de la branche, les reçoit quelle que soit la stratégie de build (Dockerfile ou buildpacks). La portée les retire des jobs de lint et de test, elle ne les protège pas contre qui peut modifier le code ou la CI.

## Exemple GitLab

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/build@1
  - component: $CI_SERVER_FQDN/domestik/ci/push@1
    inputs:
      tag: dev-$CI_COMMIT_SHORT_SHA
```

## Exemple GitHub

```yaml github
name: ci
on: push
jobs:
  image:
    runs-on: ubuntu-24.04
    env:
      DOMESTIK_REGISTRY: ${{ vars.DOMESTIK_REGISTRY }}
      DOMESTIK_IMAGE: ${{ vars.DOMESTIK_IMAGE }}
      DOMESTIK_REGISTRY_USER: ${{ secrets.DOMESTIK_REGISTRY_USER }}
      DOMESTIK_REGISTRY_PASSWORD: ${{ secrets.DOMESTIK_REGISTRY_PASSWORD }}
    steps:
      - uses: actions/checkout@v5
      # Tag dev-<sha court 8>, comme sur GitLab.
      - id: sha
        run: echo "short=${GITHUB_SHA::8}" >>"$GITHUB_OUTPUT"
      - uses: domestik-io/domestik-ci/actions/build@v1
      - id: push
        uses: domestik-io/domestik-ci/actions/push@v1
        with:
          tag: dev-${{ steps.sha.outputs.short }}
      - run: echo "digest ${{ steps.push.outputs.digest }}"
```

## Surcharger

Pousser seulement sur la branche par défaut, après les tests :

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/test@1
  - component: $CI_SERVER_FQDN/domestik/ci/build@1
  - component: $CI_SERVER_FQDN/domestik/ci/push@1
"domestik:push":
  needs: ["domestik:build", "domestik:test"]
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
```

Voir [le guide de surcharge](../guide-surcharge.md).

## Compatibilité

| Plateforme | Support | Notes |
|---|---|---|
| GitLab Domestik | oui | runner Domestik, sous gVisor |
| GitLab du client | oui | `include: remote:` d'une version publiée ; runner du client avec exécuteur Docker ou Kubernetes |
| GitHub | oui | runner avec Docker, étape lancée sur l'hôte du runner (pas dans un job `container:`) ; runners hébergés par GitHub : oui |
| Gitea / Forgejo | non pris en charge | Domestik ne met en place la CI que sur GitLab et GitHub ; les actions ne sont pas vérifiées sur Forgejo Actions |
