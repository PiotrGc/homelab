#!/usr/bin/env bash
# Tests de passage de la V1.17 : Sonde (mon mini-SIEM) dans le homelab.
#   bash scripts/verifier-v1.17.sh             ne modifie rien : le conteneur, son réseau, ses journaux, Grafana ;
#   bash scripts/verifier-v1.17.sh --attaque   en plus, une fausse attaque par Caddy (/.env, puis 12 essais de mot de passe
#                                              sur Grafana, sans compte) : la vraie alerte arrive sur le téléphone.
# À lancer sous Arch, sans sudo, après scripts/demarrer.sh. Le code de sortie est le nombre d'échecs.
set -u
cd "$(dirname "$0")/.." || exit 1
coffre="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/coffre"
echecs=0

# verifier NOM CODE : affiche le résultat d'un test (CODE = le $? du test, 0 = réussi) et compte les échecs.
# Attention : aucun $(…) dans les arguments, il remettrait $? à 0 avant qu'on le lise.
verifier() {
  if [ "$2" = "0" ]; then echo "OK     $1"; else echo "ÉCHEC  $1"; echecs=$((echecs + 1)); fi
}
# page : la page /metrics de Sonde, lue par Prometheus, le seul qui la joint.
page() { docker compose exec -T prometheus wget -qO- http://sonde:9102/metrics 2>/dev/null; }
# compteur REGLE : le nombre de détections de cette règle.
compteur() { page | sed -n "s/^sonde_detections_total{regle=\"$1\",.*} //p"; }
# attendre SECONDES COMMANDE… : relance la commande toutes les 3 s jusqu'à ce qu'elle réussisse, ou échoue au bout du délai.
attendre() {
  local fin=$((SECONDS + $1))
  shift
  until "$@" >/dev/null 2>&1; do
    [ "$SECONDS" -ge "$fin" ] && return 1
    sleep 3
  done
}

# ---------- Le conteneur ----------
attendue=$(sed -n 's/^ *image: \(ghcr\.io\/piotrgc\/sonde:.*\)$/\1/p' compose.yaml)
[[ $attendue =~ :v[0-9.]+@sha256:[0-9a-f]{64}$ ]] && [ "$(docker inspect -f '{{.Config.Image}}' homelab-sonde-1 2>/dev/null)" = "$attendue" ]
verifier "Sonde tourne dans la version de compose.yaml, épinglée par digest" $?
durci=$(docker inspect --format '{{.Config.User}} {{.HostConfig.ReadonlyRootfs}} {{.HostConfig.CapDrop}} {{.HostConfig.SecurityOpt}} {{.HostConfig.Privileged}}' homelab-sonde-1 2>/dev/null)
[ "$durci" = "65534:65534 true [ALL] [no-new-privileges:true] false" ]
verifier "Sonde est durcie comme les autres (trouvé : $durci)" $?
reseaux=$(docker inspect --format '{{range $nom, $_ := .NetworkSettings.Networks}}{{$nom}} {{end}}' homelab-sonde-1 2>/dev/null | xargs)
[ "$reseaux" = "homelab_metrics-sonde" ] && [ "$(docker network inspect --format '{{.Internal}}' homelab_metrics-sonde)" = "true" ] \
  && [ -z "$(docker port homelab-sonde-1)" ]
verifier "Sonde n'est que sur metrics-sonde, sans sortie ni port publié (trouvé : $reseaux)" $?
montages=$(docker inspect --format '{{range .Mounts}}{{.Destination}}={{.RW}} {{end}}' homelab-sonde-1 2>/dev/null | xargs -n1 | sort | xargs)
# Depuis la V1.22, /journaux/racine : les questions DNS (verifier-v1.22.sh).
[ "$montages" = "/journaux/caddy=false /journaux/racine=false /journaux/systeme=false" ]
verifier "Elle ne voit que ses trois journaux, en lecture seule (trouvé : $montages)" $?

# ---------- Ses journaux ----------
[ "$(systemctl --user is-active sonde-journal)" = active ] && [ "$(systemctl --user is-enabled sonde-journal)" != disabled ]
verifier "Le service sonde-journal tourne, et repartira au boot" $?
contenu=$(page)
[ "$(grep -c '^sonde_source_ouverte{.*} 1$' <<<"$contenu")" = 4 ]
verifier "Sonde reçoit les journaux de Caddy, du système, de Racine et du Gardien" $?
lignes() { page | sed -n "s/^sonde_lignes_total{source=\"$1\",resultat=\"lue\"} //p"; }
avant=$(lignes caddy)
curl -s -o /dev/null http://127.0.0.1:8001/connexion
plus_de_lignes() { [ "$(lignes "$1")" -gt "$2" ]; }
attendre 10 plus_de_lignes caddy "${avant:-0}"
verifier "Une requête à travers Caddy arrive dans Sonde" $?
avant=$(lignes journald)
logger -t verifier-homelab "essai de verifier-v1.17.sh"
attendre 10 plus_de_lignes journald "${avant:-0}"
verifier "Une ligne du journal système arrive dans Sonde" $?

# ---------- Prometheus et Grafana ----------
promql() { docker compose exec -T prometheus wget -qO- --post-data "query=$1" http://127.0.0.1:9090/api/v1/query 2>/dev/null; }
promql 'up{job="sonde"}' | grep -q '"1"\]'
verifier "Prometheus lit Sonde" $?
docker compose exec -T prometheus promtool check rules /etc/prometheus/sonde.yml >/dev/null 2>&1 \
  && docker compose exec -T prometheus wget -qO- http://127.0.0.1:9090/api/v1/rules 2>/dev/null | grep -q SondeAveugle
verifier "Prometheus a chargé les alertes de Sonde" $?
# Le jeton de vigie (compte Viewer), passé par l'entrée standard : jamais dans la liste des processus.
printf 'header = "Authorization: Bearer %s"\n' "$(cat "$coffre/grafana_vigie_jeton" 2>/dev/null)" \
  | curl -s -K - http://127.0.0.1:8000/grafana/api/dashboards/uid/sonde | grep -q '"title":"Sonde"'
verifier "Grafana a chargé le tableau « Sonde »" $?

# ---------- La fausse attaque ----------
if [ "${1:-}" = "--attaque" ]; then
  # Une IP de documentation (RFC 5737), comme si Tailscale relayait ce client : une vraie IP n'aurait rien à faire ici.
  attaquant() { curl -s -o /dev/null -H 'X-Forwarded-For: 203.0.113.50' "http://127.0.0.1:8000$1"; }
  avant_scan=$(compteur chemins-sensibles) avant_rafale=$(compteur rafale-401)
  debut=$(date +%s)
  attaquant /.env
  for _ in $(seq 12); do attaquant /grafana/api/user; done
  a_augmente() { [ "$(compteur "$1")" -gt "$2" ]; }
  attendre 10 a_augmente chemins-sensibles "${avant_scan:-0}"
  verifier "Le scan de /.env est détecté" $?
  attendre 10 a_augmente rafale-401 "${avant_rafale:-0}"
  verifier "La rafale de mots de passe est détectée" $?
  docker logs --since "$debut" homelab-sonde-1 2>&1 | grep 'Rafale de 401' | grep -q '"203.0.113.50"'
  verifier "La sortie de Sonde donne l'IP du client, pas celle de Docker" $?
  # 15 s de lecture, 15 s d'évaluation, 30 s de regroupement par Alertmanager.
  recu() {
    printf 'header = "Authorization: Bearer %s"\n' "$(cat "$coffre/ntfy_jeton_alertmanager" 2>/dev/null)" \
      | curl -s --max-time 5 -K - "http://127.0.0.1:8002/homelab/json?poll=1&since=$debut" | grep -q 'Règle rafale-401'
  }
  echo "       (l'alerte arrive en 1 min environ, aussi sur le téléphone ; 5 min si une autre vient de partir)"
  attendre 330 recu
  verifier "L'alerte « rafale-401 » est arrivée dans ntfy" $?
fi

echo
echo "$echecs échec(s)."
exit "$echecs"
