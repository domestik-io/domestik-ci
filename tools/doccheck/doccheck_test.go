package main

import (
	"os"
	"path/filepath"
	"sort"
	"strings"
	"testing"
)

func fixture(name string) string { return filepath.Join("testdata", name) }

// assertProblem échoue si aucun problème ne contient tous les fragments.
func assertProblem(t *testing.T, problems []string, fragments ...string) {
	t.Helper()
	for _, p := range problems {
		ok := true
		for _, f := range fragments {
			if !strings.Contains(p, f) {
				ok = false
				break
			}
		}
		if ok {
			return
		}
	}
	t.Fatalf("aucun problème ne contient %q ; problèmes : %q", fragments, problems)
}

func TestDocCheck_OK(t *testing.T) {
	problems, err := Check(fixture("ok"))
	if err != nil {
		t.Fatal(err)
	}
	if len(problems) != 0 {
		t.Fatalf("attendu aucun problème, obtenu %q", problems)
	}
}

func TestDocCheck_NoComponents(t *testing.T) {
	problems, err := Check(fixture("empty"))
	if err != nil {
		t.Fatal(err)
	}
	if len(problems) != 0 {
		t.Fatalf("attendu aucun problème, obtenu %q", problems)
	}
}

func TestDocCheck_MissingPage(t *testing.T) {
	problems, err := Check(fixture("missing-page"))
	if err != nil {
		t.Fatal(err)
	}
	assertProblem(t, problems, "hello", "docs/components/hello.md", "absente")
}

func TestDocCheck_MissingSection(t *testing.T) {
	problems, err := Check(fixture("missing-section"))
	if err != nil {
		t.Fatal(err)
	}
	assertProblem(t, problems, "docs/components/hello.md", "## Surcharger")
}

func TestDocCheck_SectionOrder(t *testing.T) {
	problems, err := Check(fixture("section-order"))
	if err != nil {
		t.Fatal(err)
	}
	assertProblem(t, problems, "docs/components/hello.md", "ordre")
}

func TestDocCheck_UndocumentedInput(t *testing.T) {
	problems, err := Check(fixture("undocumented-input"))
	if err != nil {
		t.Fatal(err)
	}
	assertProblem(t, problems, "greeting", "actions/hello/action.yml", "## Entrées")
	if len(problems) != 1 {
		t.Fatalf("attendu un seul problème (greeting), obtenu %q", problems)
	}
}

func TestDocCheck_MissingExample(t *testing.T) {
	problems, err := Check(fixture("missing-example"))
	if err != nil {
		t.Fatal(err)
	}
	assertProblem(t, problems, "docs/components/hello.md", "```yaml github", "## Exemple GitHub")
}

// GitHub accepte action.yaml autant qu'action.yml : un tel composant doit aussi être documenté.
func TestDocCheck_ActionYamlNeedsPage(t *testing.T) {
	problems, err := Check(fixture("action-yaml"))
	if err != nil {
		t.Fatal(err)
	}
	assertProblem(t, problems, "bar", "docs/components/bar.md", "absente")
}

// Le CI/CD Catalog accepte aussi templates/<nom>/template.yml.
func TestDocCheck_TemplateDirNeedsPage(t *testing.T) {
	problems, err := Check(fixture("template-dir"))
	if err != nil {
		t.Fatal(err)
	}
	assertProblem(t, problems, "baz", "docs/components/baz.md", "absente")
}

func TestDocCheck_EmptySection(t *testing.T) {
	problems, err := Check(fixture("empty-section"))
	if err != nil {
		t.Fatal(err)
	}
	assertProblem(t, problems, "docs/components/hello.md", "## Sorties", "vide")
}

func TestDocCheck_DuplicateWrapper(t *testing.T) {
	problems, err := Check(fixture("duplicate-wrapper"))
	if err != nil {
		t.Fatal(err)
	}
	assertProblem(t, problems, "hello", "action.yml", "action.yaml")
}

func TestExtract_RemovesStaleFiles(t *testing.T) {
	out := t.TempDir()
	stale := filepath.Join(out, "gitlab", "removed.example-1.yml")
	keep := filepath.Join(out, "notes.txt")
	if err := os.MkdirAll(filepath.Dir(stale), 0o755); err != nil {
		t.Fatal(err)
	}
	for _, p := range []string{stale, keep} {
		if err := os.WriteFile(p, []byte("x\n"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := Extract(fixture("ok"), out); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(stale); !os.IsNotExist(err) {
		t.Fatalf("%s aurait dû être supprimé (err=%v)", stale, err)
	}
	if _, err := os.Stat(keep); err != nil {
		t.Fatalf("%s ne doit pas être touché : %v", keep, err)
	}
}

func TestExtract_SplitsDocumentsAndExamples(t *testing.T) {
	out := t.TempDir()
	files, err := Extract(fixture("ok"), out)
	if err != nil {
		t.Fatal(err)
	}
	var rel []string
	for _, f := range files {
		r, err := filepath.Rel(out, f)
		if err != nil {
			t.Fatal(err)
		}
		rel = append(rel, filepath.ToSlash(r))
	}
	sort.Strings(rel)
	want := []string{
		"github/hello.example-1.yml",
		"gitlab/hello.example-1.yml",
		"gitlab/hello.example-2.yml",
		"gitlab/hello.template-1.yml",
		"gitlab/hello.template-2.yml",
	}
	if strings.Join(rel, ",") != strings.Join(want, ",") {
		t.Fatalf("fichiers extraits = %q, attendu %q", rel, want)
	}
	head, err := os.ReadFile(filepath.Join(out, "gitlab/hello.template-1.yml"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.HasPrefix(string(head), "spec:") || strings.Contains(string(head), "---") {
		t.Fatalf("template-1 doit être l'en-tête spec seul, obtenu :\n%s", head)
	}
	jobs, err := os.ReadFile(filepath.Join(out, "gitlab/hello.template-2.yml"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(jobs), `"domestik:hello":`) || strings.Contains(string(jobs), "spec:") {
		t.Fatalf("template-2 doit contenir les jobs seuls, obtenu :\n%s", jobs)
	}
	gh, err := os.ReadFile(filepath.Join(out, "github/hello.example-1.yml"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(gh), "domestik-io/domestik-ci/actions/hello@v1") || strings.Contains(string(gh), "```") {
		t.Fatalf("exemple GitHub mal extrait :\n%s", gh)
	}
}

// Le modèle de page du dépôt doit suivre exactement les sections exigées par doccheck.
func TestTemplatePage_HasRequiredSections(t *testing.T) {
	data, err := os.ReadFile(filepath.Join("..", "..", "docs", "_template.md"))
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, s := range parseSections(string(data)) {
		got = append(got, s.title)
	}
	if strings.Join(got, "|") != strings.Join(requiredSections, "|") {
		t.Fatalf("sections de docs/_template.md = %q, attendu %q", got, requiredSections)
	}
	for _, tag := range []string{tagGitLab, tagGitHub} {
		if !hasBlock(string(data), tag) {
			t.Fatalf("docs/_template.md : aucun bloc ```%s", tag)
		}
	}
}

// Un workflow réutilisable (on.workflow_call) de .github/workflows/<flow>.yml est le composant
// flow-<flow> pour GitHub : il lui faut sa page. Un workflow ordinaire (ci.yml) n'en est pas un.
func TestDocCheck_ReusableWorkflowNeedsPage(t *testing.T) {
	problems, err := Check(fixture("workflow-page"))
	if err != nil {
		t.Fatal(err)
	}
	assertProblem(t, problems, "flow-deliver", "docs/components/flow-deliver.md", "absente")
	if len(problems) != 1 {
		t.Fatalf("attendu un seul problème (flow-deliver), obtenu %q", problems)
	}
}

func TestDocCheck_ReusableWorkflowInputs(t *testing.T) {
	problems, err := Check(fixture("workflow-input"))
	if err != nil {
		t.Fatal(err)
	}
	assertProblem(t, problems, "target", ".github/workflows/deliver.yml", "## Entrées")
	if len(problems) != 1 {
		t.Fatalf("attendu un seul problème (target), obtenu %q", problems)
	}
}
