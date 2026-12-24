# changelog

## Rôle

Tient `CHANGELOG.md` à jour à partir des [Conventional Commits](https://www.conventionalcommits.org), avec [git-cliff](https://git-cliff.org). Job `domestik:changelog`. Trois modes :

- **`gitflow`**, sur une branche `release/x.y.z` ou `hotfix/x.y.z` : la version est celle du nom de la branche. La section `## [x.y.z]` de `CHANGELOG.md` est (ré)écrite à partir des commits depuis le dernier tag `v*`, commitée (`chore(release): x.y.z`) et poussée sur la branche. Relancé sans nouveau commit, le composant ne change rien. Aucun appel d'API.
- **`simple`**, sur `main` : la version suivante est calculée depuis le dernier tag `v*` : `feat` → mineure, `fix` → patch, `!` ou `BREAKING CHANGE` → majeure, un commit hors convention → patch. Sans tag, la première version est `0.1.0`. La branche `domestik/release` est recréée depuis `main` avec ce seul changement de `CHANGELOG.md`, poussée, puis la MR (GitLab) ou la PR (GitHub) `domestik/release` → `main` est ouverte, ou mise à jour si elle existe déjà (une seule MR de release à la fois). Son merge déclenche le tag et la mise en prod (composants `release-tag`, `promote`, `deploy`). Garde-fou : si `HEAD` ne change que `CHANGELOG.md` par rapport à `HEAD^1` et que la première version du fichier n'a pas de tag, c'est un merge de la MR de release que le flow n'a pas reconnu (message de commit modifié au merge) : le job échoue avec un message clair au lieu de rouvrir la même MR en boucle.
- **`check`**, dans le pipeline de la MR/PR de release (job `domestik:release-check` du flow Simple) : échoue si la branche change autre chose que `CHANGELOG.md` par rapport à `base`. Ni jeton, ni API.

**GitHub** : les pushs faits avec `github.token` ne déclenchent aucun workflow, donc le commit du changelog (PR `domestik/release` en `simple`, commit sur `release/x.y.z` en `gitflow`) n'aurait pas le check requis `domestik / status`. Après le push, le composant vérifie que ce commit ne change que `CHANGELOG.md` par rapport à son parent, puis pose lui-même le statut de commit `domestik / status` = success (API statuses, permission `statuses: write`). La règle de branche doit exiger ce contexte sans l'épingler à l'app GitHub Actions ; le mode `simple` demande aussi le réglage « Allow GitHub Actions to create and approve pull requests ».

**Rien à publier** (aucun commit depuis le dernier tag) : aucun commit, aucun push, aucun appel d'API, le job réussit.

Sections produites : `Features`, `Bug Fixes`, `Performance`, `Refactoring`, `Documentation`, `Tests`, `Build and CI`, `Miscellaneous`, et `Others` pour les commits qui ne suivent pas la convention. Les commits `chore(release)` et les commits de merge ne sont pas listés. Les entrées précédentes et l'en-tête du fichier sont conservés ; seule la section de la version est remplacée.

## Entrées

| Nom | Type | Défaut | Description |
|---|---|---|---|
| `stage` | string | `deploy` | GitLab seulement : stage du job `domestik:changelog`. |
| `mode` | string | obligatoire | `gitflow`, `simple` ou `check`, voir « Rôle ». |
| `target` | string | `main` | Branche cible de la MR de release (`simple`). |
| `config` | string | vide | Configuration git-cliff du dépôt. Vide : `cliff.toml` à la racine s'il existe, sinon celle du composant. |
| `base` | string | `HEAD^1` | `check` : commit de base. GitLab : `$CI_MERGE_REQUEST_DIFF_BASE_SHA` (posé par le composant) ; GitHub : vide, le premier parent du commit de merge de la PR (checkout avec `fetch-depth: 2`). |
| `token` | string | `github.token` | GitHub seulement : jeton qui pousse, ouvre la PR et pose le statut `domestik / status` (`contents`, `pull-requests` et `statuses` en écriture). |

## Sorties

| Sortie | GitLab | GitHub |
|---|---|---|
| version (`x.y.z`) | variable `DOMESTIK_VERSION` (artifact dotenv `changelog.env`) | `steps.<id>.outputs.version` |

La version est aussi écrite sur la sortie standard du script. Rien à publier : aucune sortie.

## Variables et secrets

| Variable | Secret | Usage |
|---|---|---|
| `DOMESTIK_RELEASE_TOKEN` | oui (sauf `check`) | GitLab : project access token (rôle Maintainer, scopes `api` et `write_repository`, le même que celui de [release-tag](release-tag.md)), variable masquée et protégée (branches protégées seulement). Il pousse la branche et ouvre la MR ; ses pushs déclenchent un pipeline. GitHub : entrée `token` (`github.token` par défaut), pas de secret. |
| `DOMESTIK_RELEASE_USER` | non | nom d'utilisateur associé au jeton pour `git push` (défaut `x-access-token`) |

Le jeton ne passe jamais sur une ligne de commande ni dans une URL : `git push` le reçoit d'un credential helper, `curl` d'un fichier de configuration en `0600`, `gh` de la variable `GH_TOKEN`. L'URL de push porte `DOMESTIK_RELEASE_USER` (jamais le mot de passe) : le runner GitLab 19 réécrit par `insteadOf` toute URL de l'instance sans utilisateur vers le jeton du job, qui n'a pas le droit de pousser. Le job a besoin de l'historique et des tags : `GIT_DEPTH: "0"` sur GitLab, `fetch-depth: 0` sur GitHub. Variables GitLab utilisées : `CI_API_V4_URL`, `CI_PROJECT_ID`, `CI_COMMIT_BRANCH`.

**Portée (GitLab)** : l'opérateur pose `DOMESTIK_RELEASE_TOKEN` dans le seul environnement `domestik-release`. `domestik:changelog` déclare `environment: {name: domestik-release, action: access}` : il reçoit la variable sans créer de déploiement (le composant le déclare aussi en mode `check`, qui ne lit aucun jeton). `lint` et `test` ne reçoivent aucun de ces secrets.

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
  statuses: write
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
| Gitea / Forgejo | non pris en charge | Domestik ne met en place la CI que sur GitLab et GitHub ; les actions ne sont pas vérifiées sur Forgejo Actions |
