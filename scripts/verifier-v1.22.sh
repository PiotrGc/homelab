#!/usr/bin/env bash
# Tests de passage de la V1.22 : Sonde v1.1 lit le journal de Racine (DNS) et repère un tunnel DNS.
#   bash scripts/verifier-v1.22.sh            ne modifie rien ;
#   bash scripts/verifier-v1.22.sh --tunnel   en plus, une fausse fuite de données par DNS : 20 longs noms différents sous
#                                             example.org (un domaine de documentation). L'alerte arrive sur le téléphone.
# À lancer sous Arch, sans sudo, après scripts/demarrer.sh. Le code de sortie est le nombre d'échecs.
# Le reste de Sonde (conteneur, réseau, montages, autres journaux) : verifier-v1.17.sh.
set -u
cd "$(dirname "$0")/.." || exit 1
coffre="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/coffre"
echecs=0

# verifier NOM CODE : affiche le résultat d'un test (CODE = le $? du test, 0 = réussi) et compte les échecs.
# Attention : aucun $(…) dans les arguments, il remettrait $? à 0 avant qu'on le lise.
verifier() {
  if [ "$2" = "0" ]; then echo "OK     $1"; else echo "ÉCHEC  $1"; echecs=$((echecs + 1)); fi
}
# attendre SECONDES COMMANDE… : relance la commande toutes les 3 s jusqu'à ce qu'elle réussisse, ou échoue au bout du délai.
attendre() {
  local fin=$((SECONDS + $1))
  shift
  until "$@" >/dev/null 2>&1; do
    [ "$SECONDS" -ge "$fin" ] && return 1
    sleep 3
  done
}
# page : la page /metrics de Sonde, lue par Prometheus, le seul qui la joint.
page() { docker compose exec -T prometheus wget -qO- http://sonde:9102/metrics 2>/dev/null; }
# lues : le nombre de lignes de Racine analysées. tunnels : le nombre de détections de la règle tunnel-dns.
lues() { page | sed -n 's/^sonde_lignes_total{source="racine",resultat="lue"} //p'; }
tunnels() { page | sed -n 's/^sonde_detections_total{regle="tunnel-dns",.*} //p'; }

page | grep -q '^sonde_source_ouverte{source="racine"} 1$'
verifier "Sonde a ouvert le journal de Racine" $?
avant=$(lues)
python3 -I scripts/demander.py example.org >/dev/null
plus_de_lignes() { [ "$(lues)" -gt "$1" ]; }
attendre 10 plus_de_lignes "${avant:-0}"
verifier "Une question posée à Racine arrive dans Sonde" $?
[ "$(page | grep -E '^sonde_lignes_total\{source="racine",resultat="(invalide|trop_longue)"\}' | awk '{s += $2} END {print s + 0}')" = 0 ]
verifier "Aucune ligne de Racine jetée (invalide ou trop longue)" $?
contenu=$(page)
grep -q '^sonde_detections_total{regle="tunnel-dns"' <<<"$contenu" && grep -q '^sonde_detections_total{regle="rafale-domaines-bloques"' <<<"$contenu"
verifier "Les règles tunnel-dns et rafale-domaines-bloques sont chargées" $?
[ -n "$contenu" ] && ! grep -v '^#' <<<"$contenu" | grep -qE 'example|\.(com|org|net)'
verifier "Aucun nom de domaine dans les métriques de Sonde" $?
# Racine arrêtée : son fichier reste ouvert, donc SondeAveugle ne voit rien. C'est RacineTombee qui prévient.
docker compose exec -T prometheus wget -qO- http://127.0.0.1:9090/api/v1/rules 2>/dev/null | grep -q RacineTombee
verifier "L'arrêt de Racine est couvert par l'alerte RacineTombee" $?

# ---------- La fausse fuite ----------
if [ "${1:-}" = "--tunnel" ]; then
  debut=$(date +%s)
  avant=$(tunnels)
  # Chaque nom porte 56 caractères au hasard, comme un morceau de fichier. Racine les cherche vraiment : 20 questions
  # partent vers les serveurs d'example.org, qui répondent « n'existe pas ».
  for _ in $(seq 20); do
    python3 -I scripts/demander.py "$(od -An -N28 -tx1 /dev/urandom | tr -d ' \n').example.org" >/dev/null
  done
  un_tunnel() { [ "$(tunnels)" -gt "$1" ]; }
  attendre 15 un_tunnel "${avant:-0}"
  verifier "La fuite de données par DNS est détectée (règle tunnel-dns)" $?
  recu() {
    printf 'header = "Authorization: Bearer %s"\n' "$(cat "$coffre/ntfy_jeton_alertmanager" 2>/dev/null)" \
      | curl -s --max-time 5 -K - "http://127.0.0.1:8002/homelab/json?poll=1&since=$debut" | grep -q 'Règle tunnel-dns'
  }
  echo "       (l'alerte arrive en 1 min environ, aussi sur le téléphone ; 6 min si une autre alerte de Sonde vient de partir)"
  attendre 400 recu
  verifier "L'alerte « tunnel-dns » est arrivée dans ntfy" $?
fi

echo
echo "$echecs échec(s)."
exit "$echecs"
