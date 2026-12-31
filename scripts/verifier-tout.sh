#!/usr/bin/env bash
# Lance les vérificateurs de version encore valables et donne un résumé : une ligne par vérificateur, et le
# détail de ceux qui échouent.
# À lancer sous Arch, sans sudo, après scripts/demarrer.sh :
#   bash scripts/verifier-tout.sh                 seulement ceux qui n'arrêtent et ne modifient rien ;
#   bash scripts/verifier-tout.sh --avec-effets   aussi les autres. Avant : lire la liste « avec_effets », fermer
#                                                 les onglets du homelab (des compteurs sont comparés à l'unité près).
# Le code de sortie est le nombre de vérificateurs en échec : 0 veut dire que tout ce qui a été lancé passe.
set -u
cd "$(dirname "$0")/.." || exit 1
echecs=0

# Chaque scripts/verifier-v*.sh est rangé dans une de ces trois listes, après l'avoir LU : son numéro ne dit pas
# s'il a un effet. Format : « version [option] », et pour avec_effets « |ce qu'il fait ».
sans_effet=(0.0 0.6 1.3 1.5 1.7 1.8 1.10 "1.11 --deploye" 1.12 1.17 1.18 1.21 1.22 1.25 1.27 1.29 1.36 1.37)
avec_effets=(
  "0.5|arrête puis relance serveur-http, essaie un mauvais mot de passe dans Grafana"
  "1.1|écrit puis supprime une clé dans kv-go"
  "1.2|crée puis supprime une candidature fictive, et lance une sauvegarde (services arrêtés quelques secondes)"
  "1.4|envoie une alerte d'essai sur le téléphone"
  "1.5 --deploye|tue Grafana, qui doit redémarrer seul"
  "1.21 --panne|arrête Racine environ 2 min (Internet coupe si le PC est branché dessus) : une alerte arrive sur le téléphone"
  "1.17 --attaque|simule une attaque par Caddy : une alerte de Sonde arrive sur le téléphone"
  "1.22 --tunnel|simule une fuite de données par DNS (20 noms sous example.org) : une alerte de Sonde arrive sur le téléphone"
  "1.27 --temoin|pose puis retire un faux service, jamais lancé, dans ~/.config/systemd/user : une alerte de Sonde arrive sur le téléphone"
)
perimes=(0.3 0.4) # d'avant Caddy et les ports 8001 et 8002 : ils échouent toujours

# Une faute de frappe dans l'option ne doit pas passer pour une vérification complète.
if [ $# -gt 1 ] || { [ $# = 1 ] && [ "$1" != "--avec-effets" ]; }; then
  echo "Usage : bash scripts/verifier-tout.sh [--avec-effets]" >&2
  exit 2
fi

# lancer "VERSION [OPTION]" : lance un vérificateur et affiche son résultat. Un code 0 sans aucun test « OK »
# compte comme un échec : le script s'est arrêté avant de vérifier quoi que ce soit.
lancer() {
  local version option sortie code reussis
  read -r version option <<<"$1"
  sortie=$(bash "scripts/verifier-v$version.sh" ${option:+"$option"} 2>&1)
  code=$?
  reussis=$(grep -c '^OK ' <<<"$sortie")
  if [ "$code" = 0 ] && [ "$reussis" -gt 0 ]; then
    echo "OK     v$1 ($reussis tests)"
  else
    echo "ÉCHEC  v$1 (code $code, $reussis tests réussis) :"
    grep -vE '^(OK |$)' <<<"$sortie" | sed 's/^/         /'
    echecs=$((echecs + 1))
  fi
}

for v in "${sans_effet[@]}"; do lancer "$v"; done
for ligne in "${avec_effets[@]}"; do
  if [ "${1:-}" = "--avec-effets" ]; then
    lancer "${ligne%%|*}"
  else
    echo "SAUTÉ  v${ligne%%|*} : ${ligne#*|}"
  fi
done

# Un vérificateur ajouté plus tard et oublié ici serait sauté en silence : il compte comme un échec.
connus=" $(printf '%s\n' "${sans_effet[@]}" "${avec_effets[@]}" "${perimes[@]}" | sed 's/[ |].*//' | xargs) "
for fichier in scripts/verifier-v*.sh; do
  version=${fichier#scripts/verifier-v}
  version=${version%.sh}
  if [[ $connus != *" $version "* ]]; then
    echo "ÉCHEC  v$version n'est dans aucune liste de verifier-tout.sh : le lire, puis le ranger"
    echecs=$((echecs + 1))
  fi
done

echo
echo "$echecs vérificateur(s) en échec."
exit "$echecs"
