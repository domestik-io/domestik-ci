# <composant>

<!--
Modèle de page de composant : copier dans docs/components/<composant>.md et remplir.
`make doccheck` refuse le composant si une section manque ou change d'ordre, si une entrée
déclarée (spec.inputs de templates/<composant>.yml, inputs de actions/<composant>/action.yml)
n'apparaît pas entre backquotes dans « Entrées », ou s'il manque un exemple vérifié.
Les blocs ```yaml gitlab et ```yaml github sont extraits et lintés par la CI
(check-jsonschema, schéma GitLab CI ; actionlint) : ils doivent être des fichiers complets.
-->

## Rôle

Ce que fait le composant, en deux ou trois phrases, et à quel moment du flow il intervient.

## Entrées

| Nom | Type | Défaut | Description |
|---|---|---|---|
| `exemple` | string | `valeur` | Rôle de l'entrée. |

## Sorties

Ce que le composant produit : fichiers (par exemple `image.tar`), variables dotenv GitLab, `outputs` GitHub. « Aucune » sinon.

## Variables et secrets

Variables `DOMESTIK_*` lues par le composant (posées par l'opérateur), et lesquelles sont des secrets. « Aucun » sinon.

## Exemple GitLab

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/<composant>@1
    inputs:
      exemple: valeur
```

## Exemple GitHub

```yaml github
name: ci
on: push
jobs:
  exemple:
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@v5
      - uses: domestik-io/domestik-ci/actions/<composant>@v1
        with:
          exemple: valeur
```

## Surcharger

Comment changer le comportement sans quitter le catalogue (entrée, surcharge du job `domestik:<composant>` par son nom), et comment le remplacer entièrement. Voir aussi [le guide de surcharge](../guide-surcharge.md).

## Compatibilité

| Plateforme | Support | Notes |
|---|---|---|
| GitLab Domestik | oui | |
| GitLab du client | oui | `include: remote:` d'une version publiée |
| GitHub | oui | |
| Gitea / Forgejo | non pris en charge | Domestik ne met en place la CI que sur GitLab et GitHub ; les actions ne sont pas vérifiées sur Forgejo Actions |
