# flow-deliver

## Rôle

Dit bonjour.

## Entrées

| Nom | Type | Défaut | Description |
|---|---|---|---|
| `env` | string | `dev` | Mauvaise entrée. |

## Sorties

Aucune.

## Variables et secrets

Aucun.

## Exemple GitLab

```yaml gitlab
include:
  - component: gitlab.example.com/domestik/ci/hello@1
    inputs:
      who: domestik
```

## Exemple GitHub

```yaml github
name: ci
on: push
jobs:
  hello:
    runs-on: ubuntu-24.04
    steps:
      - run: echo deliver
```

## Surcharger

```yaml gitlab
include:
  - component: gitlab.example.com/domestik/ci/hello@1
"domestik:hello":
  script:
    - echo "bonjour"
```

## Compatibilité

GitLab et GitHub.
