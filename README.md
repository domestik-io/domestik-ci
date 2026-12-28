# domestik-ci

Catalogue des composants CI de Domestik (sous-projet 02, Git & CI). Le fichier CI de chaque dépôt client inclut ces composants : il reste une vraie CI, visible et modifiable dans l'outil du client (GitLab ou GitHub ; Gitea et Forgejo ne sont pas pris en charge). Domestik écrit ce fichier une seule fois et ne le réécrit jamais ; voir [le guide de surcharge](docs/guide-surcharge.md).

Spec : `domestik-docs/docs/superpowers/plans/2026-12-05-sp02-git-ci-design.md` (sections 7.1 à 7.4). Plan : `2026-12-05-sp02-git-ci.md` (Tâches 1 à 4).

## Organisation

```
scripts/<composant>.sh      logique des composants (sh POSIX), commune aux plateformes
scripts/lib.sh              log, die, need_env, need_cmd, input, output, setting, detect_stack, check_path, enter_path, inside_repo, build_inputs, registry_auth, valid_tag, valid_digest, ensure_pkgs, ci_platform, valid_version, release_auth, gitlab_api
scripts/gh-run.sh           GitHub/Forgejo : lance un composant dans son image de job (docker run)
images.env                  images des jobs, épinglées : une seule source pour GitLab et GitHub
gitlab/<composant>.yml      sources des composants GitLab (marqueurs @@script et @@image), flows compris (flow-gitflow, flow-simple)
templates/<composant>.yml   composants GitLab CI/CD Catalog, GÉNÉRÉS par make generate : ne pas modifier
actions/<composant>/        actions composites GitHub (action.yml), qui appellent gh-run.sh
.github/workflows/          CI de ce dépôt, release-please, et les workflows réutilisables des flows (gitflow.yml, simple.yml)
docs/components/<nom>.md    une page par composant, obligatoire (modèle : docs/_template.md)
docs/guide-surcharge.md     surcharger ou remplacer un composant
tools/doccheck/             contrôle de la documentation et extraction des exemples
tools/gentemplates/         génération de templates/ depuis gitlab/, scripts/ et images.env
test/*.bats                 tests des scripts (bats-core), stubs et faux services dans test/helpers/
test/flows/                 golden des pipelines des flows par événement (make golden pour les réécrire)
```

Un composant = un nom, présent dans `templates/` (GitLab), dans `actions/` (GitHub), ou dans les deux. Composants livrés : `lint`, `test`, `build`, `push`, `scan`, `promote`, `deploy`, `changelog`, `release-tag`, `branch-rules`.

Les **composants de flow** assemblent les autres en un pipeline complet, selon le tableau 7.1 de la spec : `flow-gitflow` et `flow-simple`. GitLab : `templates/flow-<flow>.yml`, un seul fichier autonome (les scripts y sont recopiés, pas d'include imbriqué), dont les jobs gardent les noms des composants unitaires (`domestik:test`…) pour être surchargés. GitHub : workflows réutilisables `.github/workflows/<flow>.yml`, appelés par le job `domestik` du fichier du client (check requis `domestik / status`). Le fichier CI d'un client ne contient que l'include (ou l'appel) du flow, épinglé en majeure.

## Un script, deux plateformes

La logique d'un composant est un seul script, `scripts/<composant>.sh`, qui tourne dans la même image de job (`images.env`) sur les deux plateformes :

- **GitLab** : un job ne voit que le dépôt du client. `make generate` recopie donc le script, avec `lib.sh`, dans le composant publié `templates/<composant>.yml`. La CI échoue si `templates/` n'est pas à jour (`make check-generated`), et un test bats lance le script extrait du composant.
- **GitHub** : l'action appelle `scripts/gh-run.sh`, qui lance le script dans l'image de job avec `docker run` (le dépôt du client sur `/workspace`, avec `umask 0000`). Le runner doit avoir Docker et lancer l'étape sur l'hôte (pas de job `container:`, act_runner en mode hôte) : les chemins montés sont ceux de l'hôte. Seuls `push`, `scan`, `promote`, `deploy` et le build buildpacks reçoivent les identifiants (registre, repo de config) ; `changelog` et `release-tag` ne reçoivent que le jeton de release (`DOMESTIK_RELEASE_TOKEN`) ; `lint`, `test` et `branch-rules` ne reçoivent aucun identifiant. Forgejo Actions n'est pas pris en charge.

Les scripts sont en **sh POSIX** (`shellcheck shell=sh`, POSIX strict) : les images kaniko et crane (`-debug`) n'ont que le sh de busybox. La CI lance les tests bats sous `sh` et sous `busybox sh`. Entrées : variables `INPUT_<NOM>` ; configuration : variables `DOMESTIK_*` posées par l'opérateur ; sorties : `$DOMESTIK_OUTPUT` (`$GITHUB_OUTPUT`, ou dotenv GitLab `DOMESTIK_<NOM>`).

## Documentation obligatoire

**Un composant sans page de documentation complète ne se publie pas** : la CI échoue. `doccheck` vérifie pour chaque composant :

- la présence de `docs/components/<composant>.md`, pour tout composant trouvé sous `templates/` (`<nom>.yml`, `<nom>.yaml`, `<nom>/template.yml`), `actions/` (`<nom>/action.yml`, `<nom>/action.yaml`) ou `.github/workflows/` (workflow réutilisable `<flow>.yml` déclarant `on.workflow_call` : composant `flow-<flow>`), une seule enveloppe par plateforme ;
- les sections, toutes non vides, dans cet ordre : `## Rôle`, `## Entrées`, `## Sorties`, `## Variables et secrets`, `## Exemple GitLab`, `## Exemple GitHub`, `## Surcharger`, `## Compatibilité` ;
- que chaque entrée déclarée (`spec.inputs` du composant GitLab, `inputs` de l'action GitHub, `on.workflow_call.inputs` du workflow réutilisable) apparaît entre backquotes dans `## Entrées` ;
- un bloc ```` ```yaml gitlab ```` dans `## Exemple GitLab` si le composant existe pour GitLab, un bloc ```` ```yaml github ```` dans `## Exemple GitHub` s'il existe pour GitHub.

Les blocs ```` ```yaml gitlab ```` et ```` ```yaml github ```` sont des exemples **vérifiés** : `doccheck -extract` les écrit dans `.lint/`, un document YAML par fichier, avec les documents des composants GitLab. La CI passe ensuite `.lint/gitlab/` à `check-jsonschema` (schéma GitLab CI intégré) et `.lint/github/` à `actionlint`. Un exemple doit donc être un fichier CI complet.

## Contrôles en local

Outils : `go`, `shellcheck`, `bats-core` (≥ 1.5), `actionlint`, `check-jsonschema`, `crane`, `jq`, `yq`, `python3`, `git-cliff`, `node` (`npx gitlab-ci-local`, version épinglée dans `test/flows/render.sh`).

```bash
brew install shellcheck bats-core actionlint check-jsonschema crane jq yq git-cliff node
```

```bash
make check     # tout, dans l'ordre de la CI
make generate  # régénère templates/ après une modification de gitlab/, scripts/ ou images.env
make golden    # réécrit les golden des flows après un changement voulu des flows
make help      # les cibles une à une
```

`make` force `GOWORK=off` : un `go.work` dans un répertoire parent ne capte pas ce module.

## Versions

Versionné en semver par [release-please](https://github.com/googleapis/release-please) à partir des Conventional Commits : chaque merge sur `main` met à jour la PR de release, dont le merge crée le tag `vX.Y.Z`, déplace le tag majeur flottant `vX` et écrit l'entrée du `CHANGELOG.md`. Les fichiers CI des clients épinglent la version majeure (`@v1` sur GitHub, `@1` sur GitLab) ; les workflows de flow référencent les actions en `@v1`.
