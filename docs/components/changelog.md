# changelog

## Rôle

Tient `CHANGELOG.md` à jour à partir des [Conventional Commits](https://www.conventionalcommits.org), avec [git-cliff](https://git-cliff.org). Job `domestik:changelog`. Deux modes :

- **`gitflow`**, sur une branche `release/x.y.z` ou `hotfix/x.y.z` : la version est celle du nom de la branche. La section `## [x.y.z]` de `CHANGELOG.md` est (ré)écrite à partir des commits depuis le dernier tag `v*`, commitée (`chore(release): x.y.z`) et poussée sur la branche. Relancé sans nouveau commit, le composant ne change rien. Aucun appel d'API.
- **`simple`**, sur `main` : la version suivante est calculée depuis le dernier tag `v*` : `feat` → mineure, `fix` → patch, `!` ou `BREAKING CHANGE` → majeure, un commit hors convention → patch. Sans tag, la première version est `0.1.0`. La branche `domestik/release` est recréée depuis `main` avec ce seul changement de `CHANGELOG.md`, poussée, puis la MR (GitLab) ou la PR (GitHub) `domestik/release` → `main` est ouverte, ou mise à jour si elle existe déjà (une seule MR de release à la fois). Son merge déclenche le tag et la mise en prod (composants `release-tag`, `promote`, `deploy`).

**Rien à publier** (aucun commit depuis le dernier tag) : aucun commit, aucun push, aucun appel d'API, le job réussit.

Sections produites : `Features`, `Bug Fixes`, `Performance`, `Refactoring`, `Documentation`, `Tests`, `Build and CI`, `Miscellaneous`, et `Others` pour les commits qui ne suivent pas la convention. Les commits `chore(release)` et les commits de merge ne sont pas listés. Les entrées précédentes et l'en-tête du fichier sont conservés ; seule la section de la version est remplacée.

## Entrées

| Nom | Type | Défaut | Description |
|---|---|---|---|
| `stage` | string | `deploy` | GitLab seulement : stage du job `domestik:changelog`. |
| `mode` | string | obligatoire | `gitflow` ou `simple`, voir « Rôle ». |
| `target` | string | `main` | Branche cible de la MR de release (`simple`). |
| `config` | string | vide | Configuration git-cliff du dépôt. Vide : `cliff.toml` à la racine s'il existe, sinon celle du composant. |
| `token` | string | `github.token` | GitHub seulement : jeton qui pousse et ouvre la PR. Avec `github.token`, la PR ne déclenche aucun workflow (limite de GitHub) et n'a donc pas son check `domestik / status` : passer `secrets.DOMESTIK_RELEASE_TOKEN`. |

## Sorties

| Sortie | GitLab | GitHub |
|---|---|---|
| version (`x.y.z`) | variable `DOMESTIK_VERSION` (artifact dotenv `changelog.env`) | `steps.<id>.outputs.version` |

La version est aussi écrite sur la sortie standard du script. Rien à publier : aucune sortie.

## Variables et secrets

| Variable | Secret | Usage |
|---|---|---|
| `DOMESTIK_RELEASE_TOKEN` | oui | GitLab : project access token (rôle Developer, scopes `api` et `write_repository`) qui pousse la branche et ouvre la MR ; ses pushs déclenchent un pipeline. GitHub : entrée `token`. |
| `DOMESTIK_RELEASE_USER` | non | nom d'utilisateur associé au jeton pour `git push` (défaut `x-access-token`) |

Le jeton ne passe jamais sur une ligne de commande ni dans une URL : `git push` le reçoit d'un credential helper, `curl` d'un fichier de configuration en `0600`, `gh` de la variable `GH_TOKEN`. Le job a besoin de l'historique et des tags : `GIT_DEPTH: "0"` sur GitLab, `fetch-depth: 0` sur GitHub. Variables GitLab utilisées : `CI_API_V4_URL`, `CI_PROJECT_ID`, `CI_COMMIT_BRANCH`.

## Exemple GitLab

```yaml gitlab
stages: [test, deploy]
include:
  - component: $CI_SERVER_FQDN/domestik/ci/changelog@1
    inputs:
      mode: simple
"domestik:changelog":
  rules:
    - if: $CI_COMMIT_BRANCH == "main"
```

## Exemple GitHub

```yaml github
name: release
on:
  push:
    branches: [main]
permissions:
  contents: write
  pull-requests: write
jobs:
  changelog:
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@v5
        with:
          fetch-depth: 0
          persist-credentials: false
      - id: changelog
        uses: domestik-io/domestik-ci/actions/changelog@v1
        with:
          mode: simple
          token: ${{ secrets.DOMESTIK_RELEASE_TOKEN || github.token }}
      - run: echo "next version ${{ steps.changelog.outputs.version }}"
```

## Surcharger

Sections et format : déposer un `cliff.toml` à la racine du dépôt (ou passer `config`) ; il remplace la configuration du composant. Garder `tag_pattern = "^v[0-9]+\\.[0-9]+\\.[0-9]+$"` et un en-tête vide : le composant insère lui-même la section sous l'en-tête du fichier.

Changer le moment où la MR de release est tenue à jour :

```yaml gitlab
include:
  - component: $CI_SERVER_FQDN/domestik/ci/changelog@1
    inputs:
      mode: simple
"domestik:changelog":
  rules:
    - if: $CI_COMMIT_BRANCH == "main"
      when: manual
```

Voir [le guide de surcharge](../guide-surcharge.md).

## Compatibilité

| Plateforme | Support | Notes |
|---|---|---|
| GitLab Domestik | oui | runner Domestik ; git-cliff installé par apk dans l'image alpine du job |
| GitLab du client | oui | `include: remote:` d'une version publiée |
| GitHub | oui | runner avec Docker, étape sur l'hôte ; `gh` installé dans l'image du job |
| Gitea / Forgejo | partiel | mode `gitflow` seulement (git) : le mode `simple` ouvre la PR avec `gh`, qui ne parle pas à Forgejo |
