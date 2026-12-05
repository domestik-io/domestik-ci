# Contrôles du catalogue domestik-ci : les mêmes en local et dans la CI (.github/workflows/ci.yaml).
# Outils : go, shellcheck, bats (bats-core >= 1.5), actionlint, check-jsonschema, crane, jq, yq,
# python3 (faux Harbor des tests de scan).
#   brew install shellcheck bats-core actionlint check-jsonschema crane jq yq

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := check

# Un go.work parent (dépôts voisins) ne doit pas capter ce module.
export GOWORK := off

# Documents extraits par doccheck (vidés et réécrits à chaque passage), ignorés par git.
LINT_DIR := .lint

.PHONY: help check generate check-generated shellcheck bats test doccheck lint-gitlab lint-github

help: ## Liste les cibles
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-12s %s\n", $$1, $$2}'

check: check-generated shellcheck bats test doccheck lint-gitlab lint-github ## Tous les contrôles, dans l'ordre de la CI

generate: ## Régénère les composants GitLab (templates/) depuis gitlab/, scripts/ et images.env
	go run ./tools/gentemplates .

check-generated: ## Échoue si templates/ n'est pas à jour (make generate oublié)
	go run ./tools/gentemplates -check .

shellcheck: ## shellcheck sur scripts/*.sh (sh POSIX strict : busybox sh des images de job)
	@shopt -s nullglob; files=(scripts/*.sh); \
	if [ $${#files[@]} -eq 0 ]; then echo "shellcheck : aucun script"; \
	else shellcheck -x "$${files[@]}" && echo "shellcheck : $${#files[@]} script(s) OK"; fi

bats: ## Tests bats de test/ (DOMESTIK_TEST_SHELL="busybox sh" : shell des images kaniko et crane)
	@shopt -s nullglob; files=(test/*.bats); \
	if [ $${#files[@]} -eq 0 ]; then echo "bats : aucun test"; else bats test/; fi

test: ## go vet, gofmt, go mod tidy et tests Go de tools/
	go vet ./...
	@out=$$(gofmt -l .); [ -z "$$out" ] || { echo "gofmt à appliquer :"; echo "$$out"; exit 1; }
	go mod tidy -diff
	go test ./tools/...

doccheck: ## Documentation obligatoire des composants, extraction des exemples sous .lint/
	go run ./tools/doccheck -extract $(LINT_DIR) .

lint-gitlab: doccheck ## Schéma GitLab CI : documents de templates/ et exemples ```yaml gitlab
	@shopt -s nullglob; files=($(LINT_DIR)/gitlab/*.yml); \
	if [ $${#files[@]} -eq 0 ]; then echo "lint-gitlab : aucun fichier"; \
	else check-jsonschema --builtin-schema vendor.gitlab-ci "$${files[@]}"; fi

lint-github: doccheck ## actionlint : .github/workflows/ et exemples ```yaml github
	@shopt -s nullglob; files=(.github/workflows/*.yml .github/workflows/*.yaml $(LINT_DIR)/github/*.yml); \
	if [ $${#files[@]} -eq 0 ]; then echo "lint-github : aucun fichier"; \
	else actionlint "$${files[@]}" && echo "actionlint : $${#files[@]} fichier(s) OK"; fi
