// doccheck vérifie que chaque composant du catalogue a une page de documentation complète,
// et extrait les exemples de la doc pour que la CI les passe au lint de leur plateforme.
//
//	doccheck <racine>                  code 1 si un composant de templates/ ou actions/ n'a pas sa
//	                                   page docs/components/<nom>.md, si une section obligatoire
//	                                   manque ou est hors d'ordre, si une entrée déclarée n'est pas
//	                                   listée dans « ## Entrées », ou s'il manque un exemple vérifié
//	doccheck -extract <dir> <racine>   écrit aussi les fichiers à linter sous <dir> (voir Extract)
package main

import (
	"flag"
	"fmt"
	"os"
)

func main() {
	extract := flag.String("extract", "", "répertoire où écrire les documents à linter (gitlab/, github/)")
	flag.Usage = func() {
		fmt.Fprintln(flag.CommandLine.Output(), "usage : doccheck [-extract <dir>] <racine du dépôt>")
		flag.PrintDefaults()
	}
	flag.Parse()
	if flag.NArg() != 1 {
		flag.Usage()
		os.Exit(2)
	}
	root := flag.Arg(0)

	problems, err := Check(root)
	if err != nil {
		fmt.Fprintln(os.Stderr, "doccheck :", err)
		os.Exit(2)
	}
	if *extract != "" {
		files, err := Extract(root, *extract)
		if err != nil {
			fmt.Fprintln(os.Stderr, "doccheck :", err)
			os.Exit(2)
		}
		fmt.Printf("doccheck : %d fichier(s) extrait(s) sous %s\n", len(files), *extract)
	}
	for _, p := range problems {
		fmt.Fprintln(os.Stderr, "ERREUR:", p)
	}
	if len(problems) > 0 {
		fmt.Fprintf(os.Stderr, "doccheck : %d problème(s) ; un composant sans documentation complète ne se publie pas\n", len(problems))
		os.Exit(1)
	}
	fmt.Println("doccheck : documentation complète")
}
