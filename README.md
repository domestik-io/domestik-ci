# domestik-ci

Catalogue des composants CI de Domestik (sous-projet 02, Git & CI). Le fichier CI de chaque dépôt client inclut ces composants : il reste une vraie CI, visible et modifiable dans l'outil du client (GitLab, GitHub, Gitea/Forgejo). Domestik écrit ce fichier une seule fois et ne le réécrit jamais ; voir [le guide de surcharge](docs/guide-surcharge.md).

Spec : `domestik-docs/docs/superpowers/plans/2026-12-05-sp02-git-ci-design.md` (sections 7.1 à 7.4). Plan : `2026-12-05-sp02-git-ci.md` (Tâches 1 à 4).

## Organisation

```
scripts/                    logique des composants (bash, set -euo pipefail), commune aux plateformes
scripts/lib.sh              log, die, need_env (variables DOMESTIK_*), need_cmd
templates/<composant>.yml   composants GitLab CI/CD Catalog (en-tête spec: inputs:, puis jobs domestik:*)
actions/<composant>/        actions composites GitHub (action.yml), qui appellent les mêmes scripts
.github/workflows/          CI de ce dépôt, release-please ; plus tard les reusable workflows des flows
docs/components/<nom>.md    une page par composant, obligatoire (modèle : docs/_template.md)
docs/guide-surcharge.md     surcharger ou remplacer un composant
tools/doccheck/             contrôle de la documentation et extraction des exemples
test/*.bats                 tests des scripts (bats-core)
```

Un composant = un nom, présent dans `templates/` (GitLab), dans `actions/` (GitHub), ou dans les deux.

## Documentation obligatoire

**Un composant sans page de documentation complète ne se publie pas** : la CI échoue. `doccheck` vérifie pour chaque composant :

- la présence de `docs/components/<composant>.md` ;
- les sections, dans cet ordre : `## Rôle`, `## Entrées`, `## Sorties`, `## Variables et secrets`, `## Exemple GitLab`, `## Exemple GitHub`, `## Surcharger`, `## Compatibilité` ;
- que chaque entrée déclarée (`spec.inputs` du composant GitLab, `inputs` de l'action GitHub) apparaît entre backquotes dans `## Entrées` ;
- un bloc ```` ```yaml gitlab ```` dans `## Exemple GitLab` si le composant existe pour GitLab, un bloc ```` ```yaml github ```` dans `## Exemple GitHub` s'il existe pour GitHub.

Les blocs ```` ```yaml gitlab ```` et ```` ```yaml github ```` sont des exemples **vérifiés** : `doccheck -extract` les écrit dans `.lint/`, un document YAML par fichier, avec les documents des composants GitLab. La CI passe ensuite `.lint/gitlab/` à `check-jsonschema` (schéma GitLab CI intégré) et `.lint/github/` à `actionlint`. Un exemple doit donc être un fichier CI complet.

## Contrôles en local

Outils : `go`, `shellcheck`, `bats-core` (≥ 1.5), `actionlint`, `check-jsonschema`.

```bash
brew install shellcheck bats-core actionlint check-jsonschema
```

```bash
make check     # tout, dans l'ordre de la CI
make help      # les cibles une à une : shellcheck, bats, test, doccheck, lint-gitlab, lint-github
```

`make` force `GOWORK=off` : un `go.work` dans un répertoire parent ne capte pas ce module.

## Versions

Versionné en semver par [release-please](https://github.com/googleapis/release-please) à partir des Conventional Commits : chaque merge sur `main` met à jour la PR de release, dont le merge crée le tag `vX.Y.Z` et l'entrée du `CHANGELOG.md`. Les fichiers CI des clients épinglent la version majeure (`@v1` sur GitHub, `@1` sur GitLab).
