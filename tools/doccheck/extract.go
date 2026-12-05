package main

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

// docSeparator : ligne « --- » qui sépare deux documents YAML (en-tête spec et jobs d'un
// composant GitLab). check-jsonschema ne lit qu'un document par fichier.
var docSeparator = regexp.MustCompile(`(?m)^---[ \t]*$`)

// Extract écrit sous out, un document YAML par fichier, ce que la CI doit passer au lint :
//
//	out/gitlab/<composant>.template-<n>.yml  documents de templates/<composant>.yml
//	out/gitlab/<composant>.example-<n>.yml   blocs ```yaml gitlab de la page du composant
//	out/github/<composant>.example-<n>.yml   blocs ```yaml github de la page du composant
//
// Les GitLab vont à check-jsonschema (schéma vendor.gitlab-ci), les GitHub à actionlint.
// Les sous-répertoires gitlab/ et github/ de out sont vidés au préalable. Renvoie les chemins écrits.
func Extract(root, out string) ([]string, error) {
	comps, err := discover(root)
	if err != nil {
		return nil, err
	}
	// Repartir de zéro : un composant ou un exemple retiré ne doit plus être linté.
	// Seuls les sous-répertoires gérés ici sont vidés, jamais out lui-même.
	for _, platform := range []string{"gitlab", "github"} {
		if err := os.RemoveAll(filepath.Join(out, platform)); err != nil {
			return nil, err
		}
	}
	var written []string
	write := func(platform, name, kind string, docs []string) error {
		dir := filepath.Join(out, platform)
		if err := os.MkdirAll(dir, 0o755); err != nil {
			return err
		}
		n := 0
		for _, d := range docs {
			for _, part := range splitDocuments(d) {
				n++
				p := filepath.Join(dir, fmt.Sprintf("%s.%s-%d.yml", name, kind, n))
				if err := os.WriteFile(p, []byte(part), 0o644); err != nil {
					return err
				}
				written = append(written, p)
			}
		}
		return nil
	}

	for _, c := range comps {
		if c.gitlab != "" {
			data, err := os.ReadFile(filepath.Join(root, c.gitlab))
			if err != nil {
				return nil, err
			}
			if err := write("gitlab", c.name, "template", []string{string(data)}); err != nil {
				return nil, err
			}
		}
		page, err := os.ReadFile(filepath.Join(root, c.page()))
		if errors.Is(err, fs.ErrNotExist) {
			continue // signalé par Check
		}
		if err != nil {
			return nil, err
		}
		var gl, gh []string
		for _, b := range codeBlocks(string(page)) {
			switch b.tag {
			case tagGitLab:
				gl = append(gl, b.content)
			case tagGitHub:
				gh = append(gh, b.content)
			}
		}
		if err := write("gitlab", c.name, "example", gl); err != nil {
			return nil, err
		}
		if err := write("github", c.name, "example", gh); err != nil {
			return nil, err
		}
	}
	return written, nil
}

// splitDocuments découpe un texte YAML sur les lignes « --- » et ignore les documents vides.
func splitDocuments(s string) []string {
	var out []string
	for _, part := range docSeparator.Split(s, -1) {
		if strings.TrimSpace(part) == "" {
			continue
		}
		part = strings.TrimLeft(part, "\n")
		if !strings.HasSuffix(part, "\n") {
			part += "\n"
		}
		out = append(out, part)
	}
	return out
}
