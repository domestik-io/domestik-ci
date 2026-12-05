package main

import (
	"strings"
	"testing"
)

func fakeScripts(files map[string]string) func(string) (string, error) {
	return func(name string) (string, error) {
		s, ok := files[name]
		if !ok {
			return "", errNotFound(name)
		}
		return s, nil
	}
}

var lib = "#!/bin/sh\n# shellcheck shell=busybox\n# commentaire de lib\nset -eu\nlog() { echo \"$*\" >&2; }\n"

func TestRender_InlinesScriptWithLib(t *testing.T) {
	src := "spec:\n  inputs:\n    stage:\n      default: build\n---\n\"domestik:hello\":\n  script:\n    - \"@@script hello@@\"\n"
	scripts := fakeScripts(map[string]string{
		"lib":   lib,
		"hello": "#!/bin/sh\n# shellcheck shell=busybox\n# Composant hello.\n# shellcheck source=scripts/lib.sh\n. \"$(dirname \"$0\")/lib.sh\"\n\nlog bonjour\n",
	})
	out, err := Render("hello", []byte(src), scripts, nil)
	if err != nil {
		t.Fatal(err)
	}
	got := string(out)
	want := "    - |\n" +
		"      # Composant hello.\n" +
		"      # --- scripts/lib.sh ---\n" +
		"      # commentaire de lib\n" +
		"      set -eu\n" +
		"      log() { echo \"$*\" >&2; }\n" +
		"      # --- fin de scripts/lib.sh ---\n" +
		"\n" +
		"      log bonjour\n"
	if !strings.HasSuffix(got, want) {
		t.Fatalf("rendu inattendu :\n%s\n--- attendu en fin :\n%s", got, want)
	}
	if !strings.HasPrefix(got, "# Généré par make generate depuis gitlab/hello.yml et scripts/hello.sh") {
		t.Fatalf("en-tête manquant :\n%s", got)
	}
	if strings.Contains(got, "@@") || strings.Contains(got, "shellcheck") || strings.Contains(got, "dirname") {
		t.Fatalf("marqueurs, directives shellcheck ou source de lib restants :\n%s", got)
	}
}

func TestRender_SubstitutesImages(t *testing.T) {
	src := "\"domestik:push\":\n  image:\n    name: \"@@image CRANE@@\"\n  script: [\"true\"]\n"
	out, err := Render("push", []byte(src), fakeScripts(nil), map[string]string{"DOMESTIK_CRANE_IMAGE": "gcr.io/x/crane:debug@sha256:abc"})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(out), `name: "gcr.io/x/crane:debug@sha256:abc"`) {
		t.Fatalf("image non substituée :\n%s", out)
	}
}

func TestRender_UnknownImageFails(t *testing.T) {
	_, err := Render("x", []byte("image: \"@@image NOPE@@\"\n"), fakeScripts(nil), map[string]string{})
	if err == nil || !strings.Contains(err.Error(), "NOPE") {
		t.Fatalf("attendu une erreur sur NOPE, obtenu %v", err)
	}
}

func TestRender_ScriptWithoutLibSourceFails(t *testing.T) {
	scripts := fakeScripts(map[string]string{"lib": lib, "x": "#!/bin/sh\necho sans lib\n"})
	_, err := Render("x", []byte("j:\n  script:\n    - \"@@script x@@\"\n"), scripts, nil)
	if err == nil || !strings.Contains(err.Error(), "lib.sh") {
		t.Fatalf("attendu une erreur sur la source de lib.sh, obtenu %v", err)
	}
}

func TestRender_RejectsGitLabInterpolationInScripts(t *testing.T) {
	scripts := fakeScripts(map[string]string{"lib": lib, "x": ". \"$(dirname \"$0\")/lib.sh\"\necho \"$[[ inputs.x ]]\"\n"})
	_, err := Render("x", []byte("j:\n  script:\n    - \"@@script x@@\"\n"), scripts, nil)
	if err == nil || !strings.Contains(err.Error(), "$[[") {
		t.Fatalf("attendu une erreur sur $[[, obtenu %v", err)
	}
}

func TestRender_LeftoverMarkerFails(t *testing.T) {
	_, err := Render("x", []byte("j:\n  script: [\"@@script x@@\"]\n"), fakeScripts(map[string]string{"lib": lib}), nil)
	if err == nil || !strings.Contains(err.Error(), "@@") {
		t.Fatalf("attendu une erreur sur le marqueur hors liste, obtenu %v", err)
	}
}

func TestParseImages(t *testing.T) {
	got, err := ParseImages([]byte("# commentaire\n\nDOMESTIK_NODE_IMAGE=node:22\nDOMESTIK_GO_IMAGE=golang:1.26 # fin\n"))
	if err != nil {
		t.Fatal(err)
	}
	if got["DOMESTIK_NODE_IMAGE"] != "node:22" || got["DOMESTIK_GO_IMAGE"] != "golang:1.26" || len(got) != 2 {
		t.Fatalf("images = %v", got)
	}
	if _, err := ParseImages([]byte("pas une affectation\n")); err == nil {
		t.Fatal("attendu une erreur sur une ligne invalide")
	}
}
