#!/usr/bin/env bash
# Tests de passage de la V1.1 : Prometheus lit les métriques de serveur-http et de kv-go, chacune sur son
# réseau (metrics-http, metrics-kv) ; ces ports ne sont joignables ni depuis le PC, ni depuis « back », ni par
# l'autre app ; les apps ne joignent toujours ni Prometheus ni Grafana ; le tableau de bord « Apps » est
# provisionné et ses requêtes marchent.
# À lancer sous Arch, sans sudo, après « docker compose up -d » : bash scripts/verifier-v1.1.sh
# Puis verifier-v0.5.sh et verifier-v0.6.sh, qui doivent passer toujours.
# Attention :
# - avec --effacer-grafana seulement, il EFFACE puis recrée le volume de Grafana (test du provisioning) : le
#   jeton de vigie est perdu, comme avec verifier-v0.5.sh ;
# - ferme les onglets du homelab pendant le test : le compteur de serveur-http doit augmenter d'exactement 50 ;
# - il écrit puis supprime une clé « homelab:verifier-v1.1 » dans kv-go.
set -u
cd "$(dirname "$0")/.." || exit 1
# V1.6 : les mots de passe sont lus dans le coffre déverrouillé (scripts/demarrer.sh), plus dans secrets/,
# qui ne garde que le coffre chiffré.
coffre="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/coffre"

proxy=http://127.0.0.1:8000
echecs=0
cookies=$(mktemp)
trap 'rm -f "$cookies"' EXIT

# verifier NOM CODE : affiche le résultat d'un test (CODE = le $? du test, 0 = réussi) et compte les échecs.
# Attention : aucun $(…) dans les arguments, il remettrait $? à 0 avant qu'on le lise.
verifier() {
  if [ "$2" = "0" ]; then echo "OK     $1"; else echo "ÉCHEC  $1"; echecs=$((echecs + 1)); fi
}

# avec_mdp ARGS… : curl avec le mot de passe de serveur-http, lu sur l'entrée de curl (invisible dans ps).
avec_mdp() {
  printf 'user = "piotr:%s"\n' "$(cat "$coffre"/serveur_http_password)" | curl -s -K - "$@"
}

# promql REQUÊTE : la valeur du premier résultat d'une requête Prometheus (vide si aucun), par le wget de
# son conteneur, sur son localhost (il n'écoute que là et sur « monitoring »).
promql() {
  docker compose exec -T prometheus wget -qO- --post-data "query=$1" http://localhost:9090/api/v1/query \
    2>/dev/null | grep -o '"value":\[[^]]*\]' | head -1 | sed -E 's/.*,"([^"]*)"\]/\1/'
}

# source URL MOTIF : la somme des séries de la page URL dont la ligne commence par MOTIF, lue à la source
# depuis le conteneur de Prometheus (le seul qui joint les ports des métriques).
source() {
  docker compose exec -T prometheus wget -qO- -T 3 "$1" 2>/dev/null \
    | awk -v m="$2" 'index($0, m) == 1 {s += $NF} END {printf "%d", s}'
}

# attendre_promql REQUÊTE MINIMUM : jusqu'à 40 s, que Prometheus voie une valeur ≥ MINIMUM. Affiche la valeur lue.
attendre_promql() {
  local vu
  for _ in $(seq 40); do
    vu=$(promql "$1")
    [ -n "$vu" ] && [ "$(printf '%.0f' "$vu")" -ge "$2" ] && break
    sleep 1
  done
  printf '%s' "$vu"
}

# depuis SERVICE COMMANDE : lance COMMANDE dans un conteneur jetable qui partage le réseau de SERVICE (mêmes
# interfaces, mêmes routes, même DNS) : on voit exactement ce que SERVICE voit, même si son image n'a pas de
# shell (serveur-http et kv-go partent de « scratch »). L'image de Prometheus fournit wget et nc ; aucun droit.
image_prom=$(docker inspect --format '{{.Config.Image}}' "$(docker compose ps -q prometheus)" 2>/dev/null)
depuis() {
  docker run --rm --network "container:$(docker compose ps -q "$1")" --read-only --cap-drop ALL \
    --security-opt no-new-privileges:true --entrypoint sh "$image_prom" -c "$2" >/dev/null 2>&1
}

# attendre_url URL CODE : jusqu'à 60 s, que l'URL réponde CODE.
attendre_url() {
  for _ in $(seq 120); do
    [ "$(curl -s -o /dev/null -w '%{http_code}' "$1")" = "$2" ] && return 0
    sleep 0.5
  done
  return 1
}

# ---------- Images et config ----------
docker compose exec -T prometheus promtool check config /etc/prometheus/prometheus.yml >/dev/null 2>&1
verifier "prometheus.yml valide (promtool check config)" $?
# V1.15 : la version attendue est celle de compose.yaml, pour que ce test survive aux mises à jour des apps.
for service in serveur-http kv-go; do
  attendue=$(sed -n "s|^ *image: \(ghcr.io/piotrgc/$service:.*\)\$|\1|p" compose.yaml)
  image=$(docker inspect --format '{{.Config.Image}}' "$(docker compose ps -q "$service")" 2>/dev/null)
  [ "$image" = "$attendue" ] && [[ $image == *@sha256:* ]]
  verifier "$service tourne dans la version de compose.yaml, épinglée par digest (trouvé : ${image:-pas lancé})" $?
done

# ---------- Prometheus lit les deux apps ----------
# V1.21 : le nombre attendu est celui de prometheus.yml, pour que ce test survive à une cible de plus.
cibles=$(grep -c "job_name:" prometheus/prometheus.yml)
for _ in $(seq 45); do [ "$(promql 'count(up == 1)')" = "$cibles" ] && break; sleep 1; done
enligne=$(promql 'count(up == 1)')
total=$(promql 'count(up)')
[ "$total" = "$cibles" ] && [ "$enligne" = "$cibles" ]
verifier "Prometheus : $cibles cibles sur $cibles en ligne (trouvé : ${enligne:-0} sur ${total:-0})" $?
for job in serveur-http kv-go; do
  [ "$(promql "up{job=\"$job\"}")" = "1" ]
  verifier "Prometheus : la cible $job est en ligne" $?
done

# 50 requêtes par Caddy → le compteur de serveur-http augmente d'exactement 50, puis Prometheus le voit.
url_http=http://serveur-http:9101/metrics
avant=$(source "$url_http" "serveur_http_requests_total{")
for _ in $(seq 50); do avec_mdp -o /dev/null "$proxy/"; done
apres=$(source "$url_http" "serveur_http_requests_total{")
[ "$((apres - avant))" = "50" ]
verifier "serveur-http : 50 requêtes par Caddy → compteur +50 (avant $avant, après $apres)" $?
vu=$(attendre_promql 'sum(serveur_http_requests_total)' "$apres")
[ -n "$vu" ] && [ "$(printf '%.0f' "$vu")" -ge "$apres" ]
verifier "Prometheus voit le compteur de serveur-http à jour (attendu ≥ $apres, lu : ${vu:-rien})" $?

# 20 INCR par le port publié de kv-go → son compteur « incr » augmente d'exactement 20, puis Prometheus le voit.
url_kv=http://kv-go:9121/metrics
cle=homelab:verifier-v1.1
avant=$(source "$url_kv" 'kv_go_commands_total{command="incr"}')
for _ in $(seq 20); do redis-cli -p 6380 INCR "$cle" >/dev/null; done
apres=$(source "$url_kv" 'kv_go_commands_total{command="incr"}')
redis-cli -p 6380 DEL "$cle" >/dev/null
[ "$((apres - avant))" = "20" ]
verifier "kv-go : 20 INCR → compteur incr +20 (avant $avant, après $apres)" $?
vu=$(attendre_promql 'kv_go_commands_total{command="incr"}' "$apres")
[ -n "$vu" ] && [ "$(printf '%.0f' "$vu")" -ge "$apres" ]
verifier "Prometheus voit le compteur de kv-go à jour (attendu ≥ $apres, lu : ${vu:-rien})" $?

# La mémoire vue par Prometheus est celle que kv-go donne dans INFO (à une lecture près : on compare la source).
info=$(redis-cli -p 6380 INFO memory | tr -d '\r' | awk -F: '$1 == "used_memory" {print $2}')
page=$(source "$url_kv" 'kv_go_memory_used_bytes ')
[ -n "$info" ] && [ "$info" = "$page" ]
verifier "kv-go : kv_go_memory_used_bytes = used_memory de INFO ($page = $info)" $?

# ---------- Exposition : les ports des métriques ----------
ports=$(ss -tlnpH | grep rootlesskit | awk '{print $4}' | sort | xargs)
# 127.0.0.1:8001 depuis la V1.2 : le site de l'app Candidatures, par Caddy.
# Depuis la V1.4, 8002 : ntfy.
# Depuis la V1.21, 5300 : Racine, le résolveur DNS.
[ "$ports" = "127.0.0.1:5300 127.0.0.1:6380 127.0.0.1:8000 127.0.0.1:8001 127.0.0.1:8002" ]
verifier "ports de Docker : 127.0.0.1:5300, 6380, 8000, 8001 et 8002 seulement (trouvés : $ports)" $?
for port in 9101 9121; do
  curl -s -o /dev/null --max-time 2 "http://127.0.0.1:$port/metrics"
  [ $? = 7 ]
  verifier "127.0.0.1:$port injoignable depuis le PC (connexion refusée)" $?
done
# Les adresses des conteneurs n'existent que dans l'espace réseau de Docker rootless, pas sur le PC.
for adresse in 10.213.38.2:9101 10.213.39.2:9121; do
  ! curl -s -o /dev/null --max-time 2 "http://$adresse/metrics"
  verifier "$adresse injoignable depuis le PC" $?
done

# Chaque test d'isolation a son témoin positif : le même conteneur jetable joint bien ce qu'il doit joindre.
# Sans lui, un test « injoignable » passerait aussi si le conteneur jetable ne marchait pas du tout.
# Par son nom, « caddy » désigne pour lui son adresse sur front ou back : ses métriques n'écoutent que sur
# 10.213.37.2. wget sort avec 1 sur un 401 comme sur une connexion refusée : on lit donc son message.
depuis caddy 'wget -qO- -T 3 http://serveur-http:8080/ 2>&1 | grep -q "401 Unauthorized" && wget -qO- -T 3 http://10.213.37.2:2020/metrics | grep -q ^caddy_'
verifier "témoin : depuis Caddy, serveur-http:8080 (401) et ses propres métriques répondent" $?
depuis caddy '! wget -qO- -T 3 http://serveur-http:9101/metrics && ! wget -qO- -T 3 http://10.213.38.2:9101/metrics'
verifier "depuis Caddy (réseau back) : métriques de serveur-http injoignables" $?

depuis serveur-http 'wget -qO- -T 3 http://10.213.38.2:9101/metrics | grep -q ^serveur_http_'
verifier "témoin : dans le réseau de serveur-http, ses métriques répondent" $?
depuis serveur-http '! wget -qO- -T 3 http://prometheus:9090/-/healthy && ! wget -qO- -T 3 http://10.213.37.3:9090/-/healthy'
verifier "serveur-http ne joint pas Prometheus (ni par son nom, ni par son adresse)" $?
depuis serveur-http '! wget -qO- -T 3 http://grafana:3000/api/health && ! wget -qO- -T 3 http://10.213.37.2:2020/metrics'
verifier "serveur-http ne joint ni Grafana ni les métriques de Caddy" $?
depuis serveur-http '! wget -qO- -T 3 http://kv-go:9121/metrics && ! wget -qO- -T 3 http://10.213.39.2:9121/metrics'
verifier "serveur-http ne joint pas les métriques de kv-go" $?

depuis kv-go 'wget -qO- -T 3 http://10.213.39.2:9121/metrics | grep -q ^kv_go_'
verifier "témoin : dans le réseau de kv-go, ses métriques répondent" $?
depuis kv-go '! wget -qO- -T 3 http://prometheus:9090/-/healthy && ! wget -qO- -T 3 http://10.213.37.3:9090/-/healthy'
verifier "kv-go ne joint pas Prometheus" $?
depuis kv-go '! wget -qO- -T 3 http://serveur-http:9101/metrics && ! wget -qO- -T 3 http://10.213.38.2:9101/metrics'
verifier "kv-go ne joint pas les métriques de serveur-http" $?

# Prometheus ne lit que /metrics : le port RESP de kv-go (sans mot de passe) ne répond pas sur metrics-kv.
depuis prometheus 'printf "PING\r\n" | nc -w 3 kv-go 9121 | grep -q "^HTTP/1.1 400"'
verifier "témoin : depuis Prometheus, nc parle au port des métriques de kv-go (400 à un PING)" $?
depuis prometheus '! printf "PING\r\n" | nc -w 3 kv-go 6380 | grep -q PONG'
verifier "depuis Prometheus : le port RESP de kv-go (6380) ne répond pas" $?

for reseau in homelab_metrics-http homelab_metrics-kv; do
  [ "$(docker network inspect --format '{{.Internal}}' "$reseau" 2>/dev/null)" = "true" ]
  verifier "$reseau est interne (aucune sortie)" $?
done
for paire in "kv-go=homelab_default homelab_metrics-kv" "caddy=homelab_back homelab_front homelab_monitoring homelab_web-candidatures homelab_web-ntfy"; do
  service=${paire%%=*}
  reseaux=$(docker inspect --format '{{range $nom, $_ := .NetworkSettings.Networks}}{{$nom}} {{end}}' \
    "$(docker compose ps -q "$service")" 2>/dev/null | xargs)
  [ "$reseaux" = "${paire#*=}" ]
  verifier "$service sur ${paire#*=} seulement (trouvé : $reseaux)" $?
done

# ---------- Grafana : le tableau de bord « Apps » ----------
mdp_grafana=$(cat "$coffre"/grafana_admin_password)
grafana_connexion() {
  printf '{"user":"admin","password":"%s"}' "$1" | curl -s -c "$cookies" -o /dev/null -w '%{http_code}' \
    -H 'Content-Type: application/json' -d @- "$proxy/grafana/login"
}

# tests_apps ÉTAPE : le tableau de bord existe, et CHAQUE requête de ses panneaux marche dans Prometheus,
# envoyée par Grafana (une faute de frappe dans une requête PromQL ferait échouer ce test).
tests_apps() {
  attendre_url "$proxy/grafana/api/health" 200
  code=$(grafana_connexion "$mdp_grafana")
  [ "$code" = "200" ]
  verifier "Grafana ($1) : connexion admin (reçu : $code)" $?
  json=$(curl -s -b "$cookies" "$proxy/grafana/api/dashboards/uid/apps")
  grep -q '"title":"Apps"' <<<"$json"
  verifier "Grafana ($1) : tableau de bord « Apps » provisionné" $?
  local n=0 ko=0 expr
  while IFS= read -r expr; do
    n=$((n + 1))
    # --data-urlencode : la requête passe dans le corps du POST, encodée par curl.
    curl -s -b "$cookies" --data-urlencode "query=$expr" \
      "$proxy/grafana/api/datasources/proxy/uid/prometheus/api/v1/query" | grep -q '"status":"success"' \
      || { ko=$((ko + 1)); echo "       requête refusée : $expr"; }
  done < <(python3 -c 'import json, sys
for p in json.load(sys.stdin)["dashboard"]["panels"]:
    for t in p.get("targets", []):
        print(t["expr"].replace("$__rate_interval", "1m"))' <<<"$json")
  [ "$n" -gt 0 ] && [ "$ko" = "0" ]
  verifier "Grafana ($1) : les $n requêtes du tableau « Apps » marchent ($ko refusée(s))" $?
}
tests_apps "volume d'origine"

# Le panneau « Apps en ligne » vaut 2, vu par Grafana.
deux=$(curl -s -b "$cookies" --data-urlencode 'query=sum(up{job=~"serveur-http|kv-go"})' \
  "$proxy/grafana/api/datasources/proxy/uid/prometheus/api/v1/query" | grep -o '"value":\[[^]]*\]' \
  | sed -E 's/.*,"([^"]*)"\]/\1/')
[ "$deux" = "2" ]
verifier "Grafana : « Apps en ligne » = 2 (lu : ${deux:-rien})" $?

# V1.11 : seulement avec --effacer-grafana. Effacer le volume perd le compte de service « vigie » et son jeton
# (vigie tombe en 401, 18/12/2026), les sessions et les réglages faits à la main.
if [ "${1:-}" = "--effacer-grafana" ]; then
  docker compose rm -sf grafana >/dev/null 2>&1
  docker volume rm homelab_grafana-data >/dev/null 2>&1
  verifier "volume homelab_grafana-data effacé" $?
  docker compose up -d grafana >/dev/null 2>&1
  tests_apps "volume recréé"
else
  echo "SAUTÉ  effacement du volume de Grafana : relancer avec --effacer-grafana pour le tester (perd le jeton de vigie)"
fi

echo
echo "$echecs échec(s)."
exit "$echecs"
