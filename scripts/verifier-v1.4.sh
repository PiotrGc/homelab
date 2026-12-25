#!/usr/bin/env bash
# Tests de passage de la V1.4 : les alertes du homelab sur mon téléphone (Prometheus → Alertmanager → ntfy).
#   - Prometheus a chargé toutes les règles du dépôt et voit Alertmanager ; il lit les deux disques et le nombre de
#     candidatures à relancer (app v1.2.0) ;
#   - Alertmanager n'a aucune sortie ; ntfy n'en a qu'une, à lui seul (le « réveil » de l'iPhone) ;
#   - ntfy refuse qui n'a pas de compte, par Caddy et par Tailscale ; le port 8002 n'est que sur 127.0.0.1 ;
#   - une alerte d'essai envoyée à Alertmanager arrive dans ntfy, en français (et sur le téléphone).
# À lancer sous Arch, sans sudo, après « docker compose up -d » : bash scripts/verifier-v1.4.sh
# Puis verifier-v1.3.sh, v1.2, v1.1, v0.6 et v0.5, qui doivent passer toujours.
set -u
cd "$(dirname "$0")/.." || exit 1
# V1.6 : les mots de passe sont lus dans le coffre déverrouillé (scripts/demarrer.sh), plus dans secrets/,
# qui ne garde que le coffre chiffré.
coffre="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/coffre"
echecs=0

verifier() {
  if [ "$2" = "0" ]; then echo "OK     $1"; else echo "ÉCHEC  $1"; echecs=$((echecs + 1)); fi
}

image_prom=$(docker inspect --format '{{.Config.Image}}' "$(docker compose ps -q prometheus)" 2>/dev/null)
# depuis SERVICE COMMANDE : COMMANDE dans un conteneur jetable qui partage le réseau de SERVICE (verifier-v1.1.sh).
depuis() {
  docker run --rm --network "container:$(docker compose ps -q "$1")" --read-only --cap-drop ALL \
    --security-opt no-new-privileges:true --entrypoint sh "$image_prom" -c "$2" >/dev/null 2>&1
}
# promql REQUÊTE : le résultat d'une requête à Prometheus, en JSON.
promql() { docker compose exec -T prometheus wget -qO- "http://127.0.0.1:9090/api/v1/$1" 2>/dev/null; }

# ---------- Prometheus ----------
regles=$(promql rules | python3 -I -c 'import json,sys; print(" ".join(sorted(r["name"] for g in json.load(sys.stdin)["data"]["groups"] for r in g["rules"])))' 2>/dev/null)
# V1.21 : les règles attendues sont celles des fichiers du dépôt, pour que ce test survive à une alerte de plus.
attendues=$(sed -n "s/^ *- alert: //p" prometheus/alertes.yml prometheus/sonde.yml | sort | xargs)
[ -n "$attendues" ] && [ "$regles" = "$attendues" ]
verifier "toutes les règles du dépôt sont chargées (trouvé : $regles)" $?
promql alertmanagers | grep -q '"url":"http://alertmanager:9093/api/v2/alerts"'
verifier "Prometheus voit Alertmanager" $?
disques=$(promql 'query?query=node_filesystem_size_bytes' | python3 -I -c 'import json,sys; print(" ".join(sorted(r["metric"]["mountpoint"] for r in json.load(sys.stdin)["data"]["result"])))' 2>/dev/null)
[ "$disques" = "/ /home" ]
verifier "node-exporter mesure / et /home, et eux seuls (trouvé : $disques)" $?
promql 'query?query=candidatures_a_relancer' | grep -q '"__name__":"candidatures_a_relancer"'
verifier "Prometheus lit candidatures_a_relancer (l'app v1.2.0)" $?

# ---------- Réseaux et durcissement ----------
for paire in "alertmanager=homelab_alertes homelab_notifications" "ntfy=homelab_notifications homelab_sortie-ntfy homelab_web-ntfy"; do
  service=${paire%%=*}
  reseaux=$(docker inspect --format '{{range $nom, $_ := .NetworkSettings.Networks}}{{$nom}} {{end}}' "$(docker compose ps -q "$service")" 2>/dev/null | xargs)
  [ "$reseaux" = "${paire#*=}" ]
  verifier "$service sur ${paire#*=} seulement (trouvé : ${reseaux:-pas lancé})" $?
  durci=$(docker inspect --format '{{.Config.User}} {{.HostConfig.ReadonlyRootfs}} {{.HostConfig.CapDrop}} {{.HostConfig.SecurityOpt}}' "$(docker compose ps -q "$service")" 2>/dev/null)
  [ "$durci" = "65534:65534 true [ALL] [no-new-privileges:true]" ]
  verifier "$service durci : nobody, lecture seule, aucune capacité (trouvé : $durci)" $?
done
membres=$(docker network inspect --format '{{range .Containers}}{{.Name}} {{end}}' homelab_sortie-ntfy 2>/dev/null | xargs)
[ "$membres" = "homelab-ntfy-1" ]
verifier "sortie-ntfy : ntfy seul (trouvé : $membres)" $?
for reseau in homelab_alertes homelab_notifications homelab_web-ntfy; do
  [ "$(docker network inspect --format '{{.Internal}}' "$reseau" 2>/dev/null)" = "true" ]
  verifier "$reseau est interne" $?
done
depuis alertmanager '! nc -z -w 3 1.1.1.1 443 && ! nc -z -w 3 ntfy.sh 443'
verifier "Alertmanager n'a aucune sortie vers Internet" $?
depuis ntfy 'nc -z -w 5 ntfy.sh 443'
verifier "ntfy joint ntfy.sh (le réveil de l'iPhone)" $?
depuis ntfy '! nc -z -w 3 10.213.36.2 6380 && ! nc -z -w 3 10.213.37.3 9090 && ! nc -z -w 3 10.213.40.2 8080'
verifier "ntfy ne joint ni kv-go, ni Prometheus, ni l'app Candidatures" $?
# L'API d'Alertmanager n'a pas de mot de passe : seul Prometheus la joint (témoin : lui, il la joint).
depuis prometheus 'nc -z -w 3 alertmanager 9093' && depuis ntfy '! nc -z -w 3 alertmanager 9093 && ! nc -z -w 3 10.213.43.2 9093'
verifier "l'API d'Alertmanager : Prometheus la joint, ntfy non" $?
depuis alertmanager 'nc -z -w 3 ntfy 8080' && depuis ntfy '! nc -z -w 3 127.0.0.1 8080'
verifier "ntfy écoute pour Alertmanager, mais pas sur toutes ses adresses (ni sur sa sortie)" $?

# ---------- ntfy : privé, et seulement sur 127.0.0.1 et Tailscale ----------
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 'http://127.0.0.1:8002/homelab/json?poll=1')
[ "$code" = "403" ]
verifier "sans compte, ntfy refuse de lire le sujet homelab (code $code)" $?
ecoute=$(ss -Hltn 'sport = :8002' | awk '{print $4}' | sort -u | xargs)
[ "$ecoute" = "127.0.0.1:8002" ]
verifier "le port 8002 n'écoute que sur 127.0.0.1 (trouvé : $ecoute)" $?
base=$(sed -n 's/^NTFY_BASE_URL=//p' .env)
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$base/v1/health")
[ "$code" = "200" ]
verifier "ntfy répond par Tailscale ($base, code $code)" $?

# ---------- Une alerte d'essai, de bout en bout ----------
jeton=$(cat "$coffre"/ntfy_jeton_alertmanager 2>/dev/null)
# Un nom d'alerte neuf à chaque passage : Alertmanager regroupe par alertname et ne renotifie pas une alerte
# déjà envoyée avant repeat_interval (12 h). Avec un nom fixe, un 2e passage dans la journée échouait (V1.6).
essai=$(date +%s)
fin=$(date -u -d '+2 minutes' +%Y-%m-%dT%H:%M:%SZ)
docker compose exec -T prometheus wget -qO- --header 'Content-Type: application/json' \
  --post-data "[{\"labels\":{\"alertname\":\"EssaiHomelab$essai\"},\"annotations\":{\"titre\":\"Essai du homelab\",\"description\":\"Alerte d'essai de verifier-v1.4.sh : tout marche.\"},\"endsAt\":\"$fin\"}]" \
  http://alertmanager:9093/api/v2/alerts >/dev/null 2>&1
echo "       (alerte d'essai envoyée : elle arrive en 30 s environ, aussi sur le téléphone)"
recu=1
for _ in $(seq 12); do
  sleep 5
  # -K - : le jeton passe par l'entrée standard, jamais dans la liste des processus.
  if printf 'header = "Authorization: Bearer %s"\n' "$jeton" | curl -s --max-time 5 -K - 'http://127.0.0.1:8002/homelab/json?poll=1&since=2m' | grep -q '"title":"Essai du homelab"'; then
    recu=0
    break
  fi
done
verifier "l'alerte d'essai est arrivée dans ntfy, en français" $recu

echo
echo "$echecs échec(s)."
exit "$echecs"
