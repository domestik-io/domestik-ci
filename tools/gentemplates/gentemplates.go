// gentemplates génère les composants GitLab (templates/<nom>.yml) à partir de leurs sources
// (gitlab/<nom>.yml), des scripts (scripts/<nom>.sh) et des images (images.env).
//
// Un job GitLab ne voit que le dépôt du client : le script du composant, lib.sh comprise, est donc
// recopié dans le composant publié. Marqueurs des sources :
//
//   - "@@script NOM@@"   élément de liste script: remplacé par le contenu de scripts/NOM.sh, dont
//     la ligne de source de lib.sh est remplacée par scripts/lib.sh
//     @@image NOM@@        remplacé par DOMESTIK_NOM_IMAGE de images.env
//
//     gentemplates [-check] [racine]   -check : code 1 si un composant publié n'est pas à jour
package main

import (
	"bytes"
	"errors"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
)

// libSource : ligne exacte par laquelle un script source lib.sh.
const libSource = `. "$(dirname "$0")/lib.sh"`

var (
	scriptMarker = regexp.MustCompile(`(?m)^([ \t]*)- "@@script ([a-z0-9-]+)@@"[ \t]*$`)
	imageMarker  = regexp.MustCompile(`@@image ([A-Z0-9_]+)@@`)
	shellcheck   = regexp.MustCompile(`^[ \t]*# shellcheck `)
	imageKey     = regexp.MustCompile(`^DOMESTIK_[A-Z0-9_]+_IMAGE$`)
)

type notFoundError string

func (e notFoundError) Error() string { return "script introuvable : scripts/" + string(e) + ".sh" }

func errNotFound(name string) error { return notFoundError(name) }

// Render produit le composant publié du composant name à partir de sa source src.
// scripts(nom) renvoie le contenu de scripts/<nom>.sh ; images associe DOMESTIK_*_IMAGE à une image.
func Render(name string, src []byte, scripts func(string) (string, error), images map[string]string) ([]byte, error) {
	var errs []error
	var inlined []string

	out := scriptMarker.ReplaceAllStringFunc(string(src), func(m string) string {
		sub := scriptMarker.FindStringSubmatch(m)
		indent, script := sub[1], sub[2]
		body, err := inlineScript(script, scripts)
		if err != nil {
			errs = append(errs, err)
			return m
		}
		inlined = append(inlined, "scripts/"+script+".sh")
		var b strings.Builder
		b.WriteString(indent + "- |\n")
		for _, line := range strings.Split(strings.TrimRight(body, "\n"), "\n") {
			if strings.TrimSpace(line) == "" {
				b.WriteString("\n")
				continue
			}
			b.WriteString(indent + "  " + line + "\n")
		}
		return strings.TrimSuffix(b.String(), "\n")
	})

	out = imageMarker.ReplaceAllStringFunc(out, func(m string) string {
		key := "DOMESTIK_" + imageMarker.FindStringSubmatch(m)[1] + "_IMAGE"
		img, ok := images[key]
		if !ok {
			errs = append(errs, fmt.Errorf("%s : image %s absente de images.env", name, key))
			return m
		}
		return img
	})

	if len(errs) > 0 {
		return nil, errors.Join(errs...)
	}
	if strings.Contains(out, "@@") {
		return nil, fmt.Errorf("%s : marqueur @@ non remplacé (un @@script doit être seul sur un élément de liste script)", name)
	}

	from := "gitlab/" + name + ".yml"
	if len(inlined) > 0 {
		from += " et " + strings.Join(inlined, ", ")
	}
	header := "# Généré par make generate depuis " + from + " : ne pas modifier ici.\n"
	return []byte(header + out), nil
}

// inlineScript renvoie le script sans shebang ni directives shellcheck, lib.sh insérée à la place
// de sa ligne de source.
func inlineScript(name string, scripts func(string) (string, error)) (string, error) {
	body, err := scripts(name)
	if err != nil {
		return "", err
	}
	lib, err := scripts("lib")
	if err != nil {
		return "", err
	}
	var b strings.Builder
	found := false
	for _, line := range clean(body) {
		if strings.TrimSpace(line) == libSource {
			found = true
			b.WriteString("# --- scripts/lib.sh ---\n")
			for _, l := range clean(lib) {
				b.WriteString(l + "\n")
			}
			b.WriteString("# --- fin de scripts/lib.sh ---\n")
			continue
		}
		b.WriteString(line + "\n")
	}
	if !found {
		return "", fmt.Errorf("scripts/%s.sh : ligne %s introuvable (source de lib.sh obligatoire)", name, libSource)
	}
	if strings.Contains(b.String(), "$[[") {
		return "", fmt.Errorf("scripts/%s.sh : « $[[ » serait interprété par GitLab comme une entrée de composant", name)
	}
	return b.String(), nil
}

// clean retire le shebang, les directives shellcheck et les lignes vides de fin.
func clean(s string) []string {
	var out []string
	for i, line := range strings.Split(strings.TrimRight(s, "\n"), "\n") {
		if i == 0 && strings.HasPrefix(line, "#!") {
			continue
		}
		if shellcheck.MatchString(line) {
			continue
		}
		out = append(out, line)
	}
	return out
}

// ParseImages lit images.env : lignes NOM=valeur, commentaires (#) et lignes vides ignorés.
func ParseImages(data []byte) (map[string]string, error) {
	images := map[string]string{}
	for i, line := range strings.Split(string(data), "\n") {
		if j := strings.Index(line, " #"); j >= 0 {
			line = line[:j]
		}
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		k, v, ok := strings.Cut(line, "=")
		if !ok || !imageKey.MatchString(k) || v == "" {
			return nil, fmt.Errorf("images.env ligne %d : attendu DOMESTIK_<NOM>_IMAGE=<image>", i+1)
		}
		images[k] = v
	}
	return images, nil
}

func main() {
	check := flag.Bool("check", false, "vérifier que templates/ est à jour, sans rien écrire")
	flag.Parse()
	root := "."
	if flag.NArg() > 0 {
		root = flag.Arg(0)
	}
	if err := run(root, *check); err != nil {
		fmt.Fprintln(os.Stderr, "gentemplates :", err)
		os.Exit(1)
	}
}

func run(root string, check bool) error {
	data, err := os.ReadFile(filepath.Join(root, "images.env"))
	if err != nil {
		return err
	}
	images, err := ParseImages(data)
	if err != nil {
		return err
	}
	scripts := func(name string) (string, error) {
		b, err := os.ReadFile(filepath.Join(root, "scripts", name+".sh"))
		if errors.Is(err, os.ErrNotExist) {
			return "", errNotFound(name)
		}
		return string(b), err
	}
	sources, err := filepath.Glob(filepath.Join(root, "gitlab", "*.yml"))
	if err != nil {
		return err
	}
	sort.Strings(sources)

	want := map[string][]byte{}
	for _, src := range sources {
		name := strings.TrimSuffix(filepath.Base(src), ".yml")
		in, err := os.ReadFile(src)
		if err != nil {
			return err
		}
		out, err := Render(name, in, scripts, images)
		if err != nil {
			return err
		}
		want[filepath.Join(root, "templates", name+".yml")] = out
	}

	existing, err := filepath.Glob(filepath.Join(root, "templates", "*.yml"))
	if err != nil {
		return err
	}
	var stale []string
	for _, p := range existing {
		if _, ok := want[p]; !ok {
			stale = append(stale, p)
		}
	}

	if check {
		var diffs []string
		for p, b := range want {
			cur, err := os.ReadFile(p)
			if err != nil || !bytes.Equal(cur, b) {
				diffs = append(diffs, p)
			}
		}
		diffs = append(diffs, stale...)
		sort.Strings(diffs)
		if len(diffs) > 0 {
			return fmt.Errorf("composants GitLab pas à jour (lancer make generate) : %s", strings.Join(diffs, ", "))
		}
		fmt.Printf("gentemplates : %d composant(s) GitLab à jour\n", len(want))
		return nil
	}

	if err := os.MkdirAll(filepath.Join(root, "templates"), 0o755); err != nil {
		return err
	}
	for p, b := range want {
		if err := os.WriteFile(p, b, 0o644); err != nil {
			return err
		}
	}
	for _, p := range stale {
		if err := os.Remove(p); err != nil {
			return err
		}
	}
	fmt.Printf("gentemplates : %d composant(s) GitLab écrit(s), %d retiré(s)\n", len(want), len(stale))
	return nil
}
