# deploy

## Rôle

Déploie une image en commitant `envs/<env>/image.yaml` dans le repo de config : `image: {repository, tag, digest}`. ArgoCD fait le reste, en lisant `values.domestik.yaml`, puis `image.yaml`, puis `values.override.yaml`. Le commit est `chore(<env>): deploy <tag>`. Job `domestik:deploy`.

Le composant **ne touche jamais un autre fichier** du repo de config (ni `values.domestik.yaml`, ni `values.override.yaml`). Les commentaires et l'ordre des clés d'un `image.yaml` existant sont conservés.

Sur GitLab, le job déclare `needs` sur `domestik:promote` et `domestik:push`, tous deux optionnels (ignorés s'ils sont absents du pipeline), sans stage de plus : quand promote est présent, deploy l'attend et ne s'exécute pas s'il échoue (code différent de l'image validée), et le digest de `DOMESTIK_DIGEST` est celui de ce job. Un client qui surcharge `needs` doit garder `domestik:promote` pour la prod. Sur GitHub, c'est à `needs:` du job de le garantir.

Cas sans commit, qui réussissent (code 0) :

- le dossier `envs/<env>/` n'existe pas dans le repo de config (pas d'environnement `staging`, par exemple) : un message l'explique ;
- `image.yaml` contient déjà ce tag et ce digest.

Si deux pipelines déploient en même temps (dev et prod, par exemple) et que le push est refusé parce que la branche a avancé (`rejected`, `non-fast-forward`, `fetch first`), le composant repart de la branche à jour, réécrit `image.yaml` et recommence, 5 essais au plus : aucun commit n'est perdu. Toute autre erreur de push échoue tout de suite avec sa cause, notamment un refus du serveur (`[remote rejected]` : hook, branche protégée, jeton en lecture seule). Sur GitLab, un `resource_group` par environnement sérialise en plus les déploiements d'un même environnement.

## Entrées

| Nom | Type | Défaut | Description |
|---|---|---|---|
| `stage` | string | `deploy` | GitLab seulement : stage du job `domestik:deploy`. |
| `env` | string | obligatoire | Environnement : dossier `envs/<env>/` du repo de config (minuscules, chiffres, tirets). |
| `tag` | string | GitLab : `dev-$CI_COMMIT_SHORT_SHA` ; GitHub : obligatoire | Tag de l'image déployée. |
| `digest` | string | GitLab : `DOMESTIK_DIGEST` de `push` ou `promote` ; GitHub : obligatoire | Digest (`sha256:…`) de l'image déployée. |

## Sorties

Aucune.

## Variables et secrets

| Variable | Secret | Usage |
|---|---|---|
| `DOMESTIK_IMAGE` | non | dépôt de l'image, écrit dans `image.repository` |
| `DOMESTIK_CONFIG_REPO` | non | URL HTTPS du repo de config, **sans identifiants** : `https://forge.example.com/acme/shop-config.git` |
| `DOMESTIK_CONFIG_TOKEN` | oui | jeton avec le droit d'écrire dans le repo de config |
| `DOMESTIK_CONFIG_USER` | non | nom d'utilisateur associé au jeton (défaut `x-access-token`, exigé par GitHub ; GitLab accepte tout nom non vide avec un project access token) |
| `DOMESTIK_DEPLOY_RETRY_DELAY` | non | base du délai entre deux essais, en secondes (défaut 2, multiplié par le numéro de l'essai) |

Ne mettez jamais le jeton dans `DOMESTIK_CONFIG_REPO` : le composant fournit les identifiants à git par un credential helper qui lit `DOMESTIK_CONFIG_USER` et `DOMESTIK_CONFIG_TOKEN` au moment de l'appel. Le jeton n'apparaît ni dans l'URL, ni dans la ligne de commande, ni dans `.git/config`, ni dans le journal.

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
    env:
      DOMESTIK_REGISTRY: ${{ vars.DOMESTIK_REGISTRY }}
      DOMESTIK_IMAGE: ${{ vars.DOMESTIK_IMAGE }}
      DOMESTIK_REGISTRY_USER: ${{ secrets.DOMESTIK_REGISTRY_USER }}
      DOMESTIK_REGISTRY_PASSWORD: ${{ secrets.DOMESTIK_REGISTRY_PASSWORD }}
      DOMESTIK_CONFIG_REPO: ${{ vars.DOMESTIK_CONFIG_REPO }}
      DOMESTIK_CONFIG_TOKEN: ${{ secrets.DOMESTIK_CONFIG_TOKEN }}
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

Voir [le guide de surcharge](../guide-surcharge.md).

## Compatibilité

| Plateforme | Support | Notes |
|---|---|---|
| GitLab Domestik | oui | runner Domestik, sous gVisor |
| GitLab du client | oui | `include: remote:` d'une version publiée ; runner du client avec exécuteur Docker ou Kubernetes |
| GitHub | oui | runner avec Docker, étape lancée sur l'hôte du runner (pas dans un job `container:`) ; runners hébergés par GitHub : oui |
| Gitea / Forgejo | non vérifié | actions GitHub (Forgejo Actions) ; act_runner en mode hôte (label `:host`) avec Docker. Le mode conteneur par défaut d'act_runner n'est pas pris en charge |
