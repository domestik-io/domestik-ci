# scan

## Rôle

Fait scanner l'image poussée par le Trivy intégré à Harbor, attend le résultat et affiche les vulnérabilités par gravité, avec le détail des `Critical`. Job `domestik:scan`.

Par défaut, c'est **un rapport, jamais un échec** : même une erreur de Harbor (scan refusé, délai dépassé) n'est qu'un avertissement. Avec `block_on: critical`, le job échoue s'il existe au moins une vulnérabilité `Critical` **corrigeable** (une version corrigée existe), et sur toute erreur de Harbor.

## Entrées

| Nom | Type | Défaut | Description |
|---|---|---|---|
| `stage` | string | `test` | GitLab seulement : stage du job `domestik:scan`. |
| `digest` | string | GitLab : `DOMESTIK_DIGEST` de `domestik:push` ; GitHub : obligatoire | Digest (`sha256:…`) de l'image à scanner. |
| `block_on` | `none` \| `critical` | `none` | `critical` : échoue sur une vulnérabilité Critical corrigeable. |

## Sorties

Aucune ; le rapport est dans le journal du job (et dans Harbor).

## Variables et secrets

| Variable | Secret | Usage |
|---|---|---|
| `DOMESTIK_IMAGE` | non | dépôt de l'image dans Harbor |
| `DOMESTIK_REGISTRY` | non | Harbor (API `https://<registre>/api/v2.0`) |
| `DOMESTIK_REGISTRY_USER` | oui | robot Harbor du projet, avec le droit de lancer un scan |
| `DOMESTIK_REGISTRY_PASSWORD` | oui | mot de passe du robot |
| `DOMESTIK_SCAN_TIMEOUT` | non | attente maximale du scan en secondes (défaut 600) |

**Portée (GitLab)** : l'opérateur pose `DOMESTIK_REGISTRY_USER` et `DOMESTIK_REGISTRY_PASSWORD` dans les environnements `domestik-registry`, `dev`, `staging`, `production` et `prod`, pas en portée `*`. `domestik:scan` déclare `environment: {name: domestik-registry, action: access}` : il reçoit les variables sans créer de déploiement. `lint` et `test` ne reçoivent aucun de ces secrets.

**Limite** : une MR qui modifie `.gitlab-ci.yml` peut déclarer, dans un job de son choix, l'environnement `domestik-registry` ou tout environnement de déploiement qui porte les identifiants du registre (`dev`, `staging`, `production`, `prod`), et lire les identifiants Harbor du projet ; et `domestik:build`, qui construit le code de la branche, les reçoit quelle que soit la stratégie de build (Dockerfile ou buildpacks). La portée les retire des jobs de lint et de test, elle ne les protège pas contre qui peut modifier le code ou la CI.

## Exemple GitLab

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/build@1
  - component: $CI_SERVER_FQDN/domestik/ci/push@1
  - component: $CI_SERVER_FQDN/domestik/ci/scan@1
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
      - uses: domestik-io/domestik-ci/actions/scan@v1
        with:
          digest: ${{ steps.push.outputs.digest }}
```

## Surcharger

Bloquer sur les vulnérabilités critiques corrigeables :

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/build@1
  - component: $CI_SERVER_FQDN/domestik/ci/push@1
  - component: $CI_SERVER_FQDN/domestik/ci/scan@1
    inputs:
      block_on: critical
```

Pour ne pas scanner, retirez l'include ; le scan automatique de Harbor reste disponible dans son interface. Voir [le guide de surcharge](../guide-surcharge.md).

## Compatibilité

| Plateforme | Support | Notes |
|---|---|---|
| GitLab Domestik | oui | runner Domestik, sous gVisor |
| GitLab du client | oui | `include: remote:` d'une version publiée ; runner du client avec exécuteur Docker ou Kubernetes |
| GitHub | oui | runner avec Docker, étape lancée sur l'hôte du runner (pas dans un job `container:`) ; runners hébergés par GitHub : oui |
| Gitea / Forgejo | non pris en charge | Domestik ne met en place la CI que sur GitLab et GitHub ; les actions ne sont pas vérifiées sur Forgejo Actions |
