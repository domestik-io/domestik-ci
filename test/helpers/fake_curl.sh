#!/bin/sh
# Faux curl des tests (installé sous le nom curl dans $STUBS) : API GitLab simulée, sans réseau.
#
# Enregistre dans $CALLS une ligne « curl MÉTHODE URL » par appel, puis « data <corps> » si la
# requête a un corps (--data @fichier), et « config <fichier> » pour -K : jamais le contenu du
# fichier de configuration (il contient le jeton), seulement son chemin et ses droits.
# Réponses : $FAKE_API/<MÉTHODE> <chemin>, où <chemin> est le chemin de l'URL (après l'hôte, sans
# la requête) avec / remplacé par _. Première ligne : code HTTP ; le reste : corps. Sans fichier :
# 404 et {}. Options reconnues : -X, -o, -w '%{http_code}', -K, --data/-d @fichier ; les autres
# sont ignorées.
method=GET out= write= data= url=
while [ "$#" -gt 0 ]; do
  case "$1" in
    -X | --request) method="$2"; shift ;;
    -o | --output) out="$2"; shift ;;
    -w | --write-out) write="$2"; shift ;;
    -K | --config)
      printf 'config %s %s\n' "$2" "$(ls -l "$2" | cut -c1-10)" >>"$CALLS"
      shift
      ;;
    -d | --data | --data-binary)
      data="$2"
      [ "$method" != GET ] || method=POST
      shift
      ;;
    -H | --header) shift ;;
    -*) ;;
    *) url="$1" ;;
  esac
  shift
done
printf 'curl %s %s\n' "$method" "$url" >>"$CALLS"
case "$data" in
  @*) printf 'data %s\n' "$(tr -d '\n' <"${data#@}")" >>"$CALLS" ;;
  ?*) printf 'data %s\n' "$data" >>"$CALLS" ;;
esac
path="${url#*://}"
path="/${path#*/}"
path="${path%%\?*}"
key="$method $(printf '%s' "$path" | tr '/' '_')"
if [ -f "$FAKE_API/$key" ]; then
  code="$(head -n 1 "$FAKE_API/$key")"
  body="$(tail -n +2 "$FAKE_API/$key")"
else
  code=404 body='{}'
fi
if [ -n "$out" ]; then printf '%s\n' "$body" >"$out"; else printf '%s\n' "$body"; fi
[ "$write" != '%{http_code}' ] || printf '%s' "$code"
exit 0
