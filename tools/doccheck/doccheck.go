package main

import (
	"bufio"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"go.yaml.in/yaml/v3"
)

// Sections obligatoires d'une page de composant, dans cet ordre.
var requiredSections = []string{
	"## Rôle",
	"## Entrées",
	"## Sorties",
	"## Variables et secrets",
	"## Exemple GitLab",
	"## Exemple GitHub",
	"## Surcharger",
	"## Compatibilité",
}

// Étiquettes des blocs de code vérifiés par la CI (lint de la plateforme visée).
const (
	tagGitLab = "yaml gitlab"
	tagGitHub = "yaml github"
)

// component : un composant du catalogue et ses enveloppes par plateforme.
type component struct {
	name   string
	gitlab string // templates/<name>.yml, relatif à la racine ; vide si absent
	github string // actions/<name>/action.yml, relatif à la racine ; vide si absent
}

func (c component) page() string { return filepath.Join("docs", "components", c.name+".md") }

// section : un titre de niveau 2 de la page et son contenu.
type section struct {
	title string
	body  string
}

// codeBlock : un bloc de code délimité par ``` et son étiquette (info string).
type codeBlock struct {
	tag     string
	content string
}

// Check renvoie la liste des problèmes de documentation des composants sous root.
// Une erreur n'est renvoyée que si le dépôt ne peut pas être lu.
func Check(root string) ([]string, error) {
	comps, err := discover(root)
	if err != nil {
		return nil, err
	}
	var problems []string
	for _, c := range comps {
		ps, err := checkComponent(root, c)
		if err != nil {
			return nil, err
		}
		problems = append(problems, ps...)
	}
	return problems, nil
}

func checkComponent(root string, c component) ([]string, error) {
	page := c.page()
	data, err := os.ReadFile(filepath.Join(root, page))
	if errors.Is(err, fs.ErrNotExist) {
		return []string{fmt.Sprintf("%s : page de documentation %s absente", c.name, page)}, nil
	}
	if err != nil {
		return nil, err
	}
	sections := parseSections(string(data))

	var problems []string
	pos := make(map[string]int, len(sections))
	for i, s := range sections {
		if _, seen := pos[s.title]; !seen {
			pos[s.title] = i
		}
	}
	last, ordered := -1, true
	for _, want := range requiredSections {
		i, ok := pos[want]
		if !ok {
			problems = append(problems, fmt.Sprintf("%s : section « %s » manquante", page, want))
			continue
		}
		if i < last {
			ordered = false
		}
		last = i
	}
	if !ordered {
		problems = append(problems, fmt.Sprintf("%s : sections dans le désordre, ordre attendu : %s",
			page, strings.Join(requiredSections, ", ")))
	}

	body := func(title string) string {
		if i, ok := pos[title]; ok {
			return sections[i].body
		}
		return ""
	}

	// Chaque entrée déclarée par une enveloppe doit apparaître, entre backquotes, dans « ## Entrées ».
	inputs := body("## Entrées")
	for _, src := range []string{c.gitlab, c.github} {
		if src == "" {
			continue
		}
		names, err := declaredInputs(root, src)
		if err != nil {
			return nil, fmt.Errorf("%s : %w", src, err)
		}
		for _, n := range names {
			if !strings.Contains(inputs, "`"+n+"`") {
				problems = append(problems, fmt.Sprintf("%s : l'entrée `%s` déclarée dans %s n'est pas documentée dans « ## Entrées »",
					page, n, src))
			}
		}
	}

	// Un exemple vérifié par plateforme où le composant existe.
	if c.gitlab != "" && !hasBlock(body("## Exemple GitLab"), tagGitLab) {
		problems = append(problems, fmt.Sprintf("%s : aucun bloc ```%s dans « ## Exemple GitLab »", page, tagGitLab))
	}
	if c.github != "" && !hasBlock(body("## Exemple GitHub"), tagGitHub) {
		problems = append(problems, fmt.Sprintf("%s : aucun bloc ```%s dans « ## Exemple GitHub »", page, tagGitHub))
	}
	return problems, nil
}

// discover liste les composants : templates/<name>.yml (GitLab) et actions/<name>/action.yml (GitHub).
func discover(root string) ([]component, error) {
	byName := map[string]*component{}
	get := func(n string) *component {
		if c, ok := byName[n]; ok {
			return c
		}
		c := &component{name: n}
		byName[n] = c
		return c
	}
	tpls, err := filepath.Glob(filepath.Join(root, "templates", "*.yml"))
	if err != nil {
		return nil, err
	}
	for _, p := range tpls {
		n := strings.TrimSuffix(filepath.Base(p), ".yml")
		get(n).gitlab = filepath.Join("templates", n+".yml")
	}
	acts, err := filepath.Glob(filepath.Join(root, "actions", "*", "action.yml"))
	if err != nil {
		return nil, err
	}
	for _, p := range acts {
		n := filepath.Base(filepath.Dir(p))
		get(n).github = filepath.Join("actions", n, "action.yml")
	}
	comps := make([]component, 0, len(byName))
	for _, c := range byName {
		comps = append(comps, *c)
	}
	sort.Slice(comps, func(i, j int) bool { return comps[i].name < comps[j].name })
	return comps, nil
}

// declaredInputs lit les noms d'entrées d'une enveloppe : spec.inputs (en-tête d'un composant
// GitLab, premier document) ou inputs (action GitHub).
func declaredInputs(root, rel string) ([]string, error) {
	f, err := os.Open(filepath.Join(root, rel))
	if err != nil {
		return nil, err
	}
	defer f.Close()
	var doc struct {
		Spec struct {
			Inputs yaml.Node `yaml:"inputs"`
		} `yaml:"spec"`
		Inputs yaml.Node `yaml:"inputs"`
	}
	if err := yaml.NewDecoder(f).Decode(&doc); err != nil && !errors.Is(err, io.EOF) {
		return nil, err
	}
	node := doc.Inputs
	if strings.HasPrefix(filepath.ToSlash(rel), "templates/") {
		node = doc.Spec.Inputs
	}
	if node.Kind == 0 {
		return nil, nil
	}
	if node.Kind != yaml.MappingNode {
		return nil, fmt.Errorf("inputs doit être une table")
	}
	var names []string
	for i := 0; i+1 < len(node.Content); i += 2 {
		names = append(names, node.Content[i].Value)
	}
	return names, nil
}

// parseSections découpe une page Markdown en sections de niveau 2, en ignorant les titres
// situés dans des blocs de code.
func parseSections(md string) []section {
	var out []section
	var cur *section
	inCode := false
	sc := bufio.NewScanner(strings.NewReader(md))
	sc.Buffer(make([]byte, 0, 64*1024), 1024*1024)
	for sc.Scan() {
		line := sc.Text()
		if strings.HasPrefix(strings.TrimSpace(line), "```") {
			inCode = !inCode
		}
		if !inCode && strings.HasPrefix(line, "## ") {
			out = append(out, section{title: strings.TrimSpace(line)})
			cur = &out[len(out)-1]
			continue
		}
		if cur != nil {
			cur.body += line + "\n"
		}
	}
	return out
}

// codeBlocks renvoie les blocs de code d'un texte Markdown, avec leur étiquette.
func codeBlocks(md string) []codeBlock {
	var out []codeBlock
	var cur *codeBlock
	sc := bufio.NewScanner(strings.NewReader(md))
	sc.Buffer(make([]byte, 0, 64*1024), 1024*1024)
	for sc.Scan() {
		line := sc.Text()
		trimmed := strings.TrimSpace(line)
		if strings.HasPrefix(trimmed, "```") {
			if cur == nil {
				cur = &codeBlock{tag: strings.Join(strings.Fields(strings.TrimPrefix(trimmed, "```")), " ")}
			} else {
				out = append(out, *cur)
				cur = nil
			}
			continue
		}
		if cur != nil {
			cur.content += line + "\n"
		}
	}
	return out
}

func hasBlock(md, tag string) bool {
	for _, b := range codeBlocks(md) {
		if b.tag == tag {
			return true
		}
	}
	return false
}
