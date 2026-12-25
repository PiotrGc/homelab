#!/usr/bin/env bash
# Tests de passage de la V0.5 : Prometheus lit node-exporter et Caddy, Grafana est servi par Caddy sous
# /grafana/ avec son tableau de bord. Reprend aussi tous les tests de la V0.4 (Caddy, réseaux, durcissement).
# À lancer sous Arch, sans sudo, après « docker compose up -d » : bash scripts/verifier-v0.5.sh
# Attention :
# - il arrête puis relance serveur-http (test du 502) ; avec --effacer-grafana seulement, il EFFACE puis
#   recrée le volume de Grafana (test du provisioning) : le jeton de vigie, les sessions et
#   les réglages faits à la main sont perdus, pas les mesures ;
# - ferme les onglets du homelab pendant le test : le compteur de Caddy doit augmenter d'exactement 100 ;
# - Grafana verrouille « admin » après 5 mauvais mots de passe en 5 min, et ce script en essaie un : ne le
#   relance pas plus de 4 fois en 5 minutes.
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

# avec_mdp ARGS… : curl avec le mot de passe de serveur-http. « -K - » : curl le lit sur son entrée, il
# n'apparaît donc pas dans la liste des processus (ps).
avec_mdp() {
  printf 'user = "piotr:%s"\n' "$(cat "$coffre"/serveur_http_password)" | curl -s -K - "$@"
}

# promql REQUÊTE : la valeur du premier résultat d'une requête Prometheus (vide si aucun). Prometheus n'a pas
# de port publié : on passe par le wget de son conteneur. En POST, pour ne pas encoder la requête dans l'URL.
promql() {
  docker compose exec -T prometheus wget -qO- --post-data "query=$1" http://localhost:9090/api/v1/query \
    2>/dev/null | grep -o '"value":\[[^]]*\]' | head -1 | sed -E 's/.*,"([^"]*)"\]/\1/'
}

# compteur_caddy : le total des requêtes du site « web » de Caddy, lu à la source (port 2020).
# Caddy étiquette ses mesures avec les maillons du haut de la route (request_body, puis subroute pour les
# blocs « handle »), jamais avec reverse_proxy : chaque requête relayée compte une fois dans « subroute ».
compteur_caddy() {
  docker compose exec -T prometheus wget -qO- http://caddy:2020/metrics 2>/dev/null \
    | awk '/^caddy_http_requests_total\{/ && /handler="subroute"/ && /server="web"/ {s += $NF} END {printf "%d", s}'
}

# grafana_connexion MOT_DE_PASSE : se connecte comme admin (cookie dans $cookies), affiche le code HTTP.
# Le mot de passe passe par l'entrée de curl (-d @-), pas par la ligne de commande.
grafana_connexion() {
  printf '{"user":"admin","password":"%s"}' "$1" | curl -s -c "$cookies" -o /dev/null -w '%{http_code}' \
    -H 'Content-Type: application/json' -d @- "$proxy/grafana/login"
}

# attendre_url URL CODE : jusqu'à 60 s, que l'URL réponde CODE.
attendre_url() {
  for _ in $(seq 120); do
    [ "$(curl -s -o /dev/null -w '%{http_code}' "$1")" = "$2" ] && return 0
    sleep 0.5
  done
  return 1
}

# ---------- Configs ----------
docker compose exec -T caddy caddy validate --config /etc/caddy/Caddyfile >/dev/null 2>&1
verifier "Caddyfile valide (caddy validate)" $?
docker compose exec -T prometheus promtool check config /etc/prometheus/prometheus.yml >/dev/null 2>&1
verifier "prometheus.yml valide (promtool check config)" $?

# ---------- Caddy et serveur-http (repris de la V0.4) ----------
attendre_url "$proxy/" 401
verifier "Caddy relaie vers serveur-http (401 sans mot de passe)" $?
code=$(avec_mdp -o /dev/null -w '%{http_code}' "$proxy/")
[ "$code" = "200" ]
verifier "serveur-http avec le mot de passe du coffre : 200 (reçu : $code)" $?

encodage=$(avec_mdp -o /dev/null -D - -H 'Accept-Encoding: gzip' "$proxy/" | tr -d '\r' \
  | awk -F': ' 'tolower($1) == "content-encoding" {print $2}')
[ "$encodage" = "gzip" ]
verifier "gzip : Content-Encoding gzip à travers Caddy (trouvé : ${encodage:-aucun})" $?

# Range : il faut un fichier de plus de 1 Ko au nom simple (lettres, chiffres, . _ -) à la racine du dossier
# partagé, pour ne pas avoir à encoder son nom dans l'URL.
dossier=$(grep -E '^DOSSIER_PARTAGE=' .env 2>/dev/null | cut -d= -f2-)
fichier=$(find "$dossier" -maxdepth 1 -type f -size +1k -regextype posix-extended \
  -regex '.*/[A-Za-z0-9._-]+' 2>/dev/null | head -1)
if [ -n "$fichier" ]; then
  # Le nom est calculé avant : un $(…) dans les arguments de « verifier » remettrait $? à 0, et le test
  # passerait même raté (vu le 04/12/2026 : 403 affiché OK).
  nom_fichier=$(basename "$fichier")
  code=$(avec_mdp -o /dev/null -w '%{http_code} %{size_download}' -r 0-99 "$proxy/$nom_fichier")
  [ "$code" = "206 100" ]
  verifier "Range : 206 et 100 octets pour -r 0-99 sur $nom_fichier (reçu : $code)" $?
else
  verifier "Range : aucun fichier de plus de 1 Ko au nom simple à la racine de $dossier" 1
fi

docker compose stop serveur-http >/dev/null 2>&1
debut=$(date +%s%N)
code=$(curl -s -o /dev/null --max-time 10 -w '%{http_code}' "$proxy/")
duree=$(( ($(date +%s%N) - debut) / 1000000 ))
docker compose start serveur-http >/dev/null 2>&1
[ "$code" = "502" ] && [ "$duree" -lt 3000 ]
verifier "serveur-http arrêté : 502 en moins de 3 s (reçu : $code en $duree ms)" $?
attendre_url "$proxy/" 401
verifier "serveur-http relancé : Caddy relaie de nouveau" $?

docker compose logs --no-log-prefix caddy 2>/dev/null | grep -q '"logger":"http.log.access'
verifier "logs d'accès de Caddy en JSON (docker compose logs caddy)" $?

# ---------- Durcissement et exposition, pour les 6 services ----------
for service in caddy serveur-http kv-go prometheus node-exporter grafana; do
  id=$(docker compose ps -q "$service")
  etat=$(docker inspect --format \
    '{{.Config.User}} {{.HostConfig.ReadonlyRootfs}} {{.HostConfig.CapDrop}} {{.HostConfig.SecurityOpt}} {{.HostConfig.RestartPolicy.Name}} {{gt .HostConfig.Memory 0}}' \
    "$id" 2>/dev/null)
  [ "$etat" = "65534:65534 true [ALL] [no-new-privileges:true] unless-stopped true" ]
  verifier "$service : nobody, lecture seule, sans capacité, limite de mémoire, restart (trouvé : ${etat:-pas lancé})" $?
done
ajout=$(docker inspect --format '{{.HostConfig.CapAdd}}' "$(docker compose ps -q caddy)" 2>/dev/null)
[ "$ajout" = "[NET_BIND_SERVICE]" ] || [ "$ajout" = "[CAP_NET_BIND_SERVICE]" ]
verifier "caddy : seule capacité ajoutée NET_BIND_SERVICE (trouvé : $ajout)" $?

config=$(docker compose config 2>/dev/null)
[ $? = 0 ] && ! grep -qE 'privileged|docker\.sock|network_mode: host|pid: host' <<<"$config"
verifier "docker compose config : ni privileged, ni socket Docker, ni réseau de l'hôte" $?

# node-exporter ne voit du disque « / » que /srv : ni /etc, ni /run (où vit le socket de Docker). Tout dans
# le même conteneur : si l'exec échouait, le test échouerait aussi, au lieu de passer pour une mauvaise raison.
# Depuis la V1.4, /host/root/home existe : un dossier VIDE (la taille du disque /home), jamais mon /home.
docker compose exec -T node-exporter sh -c \
  '[ -d /host/root ] && [ ! -e /host/root/etc ] && [ ! -e /host/root/run ] && [ -z "$(ls -A /host/root/home 2>/dev/null)" ]' >/dev/null 2>&1
verifier "node-exporter : ni /etc, ni /run, ni /home du PC visibles (seuls /srv et un dossier vide sont montés)" $?

ports=$(ss -tlnpH | grep rootlesskit | awk '{print $4}' | sort | xargs)
# 127.0.0.1:8001 depuis la V1.2 : le site de l'app Candidatures, par Caddy.
# Depuis la V1.4, 8002 : ntfy.
# Depuis la V1.21, 5300 : Racine, le résolveur DNS.
[ "$ports" = "127.0.0.1:5300 127.0.0.1:6380 127.0.0.1:8000 127.0.0.1:8001 127.0.0.1:8002" ]
verifier "ports de Docker : 127.0.0.1:5300, 6380, 8000, 8001 et 8002 seulement (trouvés : $ports)" $?
for port in 8080 2019 2020 3000 9090 9100; do
  curl -s -o /dev/null --max-time 2 "http://127.0.0.1:$port/"
  [ $? = 7 ] # 7 : connexion refusée
  verifier "127.0.0.1:$port injoignable depuis le PC" $?
done

# Chaque service n'est que sur ses réseaux, et ces réseaux sont internes. Depuis la V1.1, serveur-http et
# Prometheus sont aussi sur les réseaux des métriques (testés en détail par verifier-v1.1.sh).
for paire in "serveur-http=homelab_back homelab_metrics-http" \
  "prometheus=homelab_alertes homelab_metrics-candidatures homelab_metrics-http homelab_metrics-kv homelab_metrics-racine homelab_metrics-sonde homelab_monitoring" node-exporter=homelab_monitoring \
  grafana=homelab_monitoring; do
  service=${paire%%=*}
  reseaux=$(docker inspect --format '{{range $nom, $_ := .NetworkSettings.Networks}}{{$nom}} {{end}}' \
    "$(docker compose ps -q "$service")" 2>/dev/null | xargs)
  [ "$reseaux" = "${paire#*=}" ]
  verifier "$service seul sur ${paire#*=} (trouvé : $reseaux)" $?
done
for reseau in homelab_back homelab_monitoring; do
  [ "$(docker network inspect --format '{{.Internal}}' "$reseau" 2>/dev/null)" = "true" ]
  verifier "$reseau est interne (aucune sortie)" $?
done

# Les métriques de Caddy : lisibles depuis « monitoring », pas depuis « back » (là où est serveur-http). Un
# conteneur jetable fait l'essai, avec l'image de Prometheus déjà téléchargée (elle a wget) et sans aucun droit.
image_prom=$(docker inspect --format '{{.Config.Image}}' "$(docker compose ps -q prometheus)" 2>/dev/null)
essai_metriques() {
  docker run --rm --network "$1" --read-only --cap-drop ALL --security-opt no-new-privileges:true \
    --entrypoint wget "$image_prom" -qO- -T 3 http://caddy:2020/metrics 2>/dev/null | grep -q '^caddy_'
}
essai_metriques homelab_monitoring
verifier "métriques de Caddy lisibles depuis le réseau monitoring" $?
essai_metriques homelab_back
[ $? != 0 ]
verifier "métriques de Caddy illisibles depuis le réseau back (serveur-http)" $?

# ---------- Prometheus ----------
# Toutes les cibles répondent (3 à la V0.5, une de plus par app depuis). Jusqu'à 45 s : une lecture
# toutes les 15 s, et Prometheus vient peut-être de démarrer.
# V1.21 : le nombre attendu est celui de prometheus.yml, pour que ce test survive à une cible de plus.
cibles=$(grep -c "job_name:" prometheus/prometheus.yml)
for _ in $(seq 45); do [ "$(promql 'count(up == 1)')" = "$cibles" ] && break; sleep 1; done
total=$(promql 'count(up)')
enligne=$(promql 'count(up == 1)')
[ "$total" = "$cibles" ] && [ "$enligne" = "$cibles" ]
verifier "Prometheus : $cibles cibles sur $cibles en ligne, up == 1 (trouvé : ${enligne:-0} sur ${total:-0})" $?

# node-exporter lit bien le PC : sa mémoire totale est celle de /proc/meminfo de l'hôte.
attendu=$(( $(awk '/^MemTotal:/ {print $2}' /proc/meminfo) * 1024 ))
lu=$(promql 'node_memory_MemTotal_bytes')
[ "${lu%%.*}" = "$attendu" ] || [ "$(printf '%.0f' "$lu" 2>/dev/null)" = "$attendu" ]
verifier "node-exporter : mémoire totale = celle du PC ($attendu octets, lu : ${lu:-rien})" $?
# La taille du disque « / » lue à travers /srv est celle que « df » donne pour « / » sur le PC.
attendu=$(df -B1 --output=size / | tail -1 | tr -d ' ')
taille=$(promql 'node_filesystem_size_bytes{mountpoint="/"}')
[ -n "$taille" ] && [ "$(printf '%.0f' "$taille")" = "$attendu" ]
verifier "node-exporter : taille du disque « / » = celle de df ($attendu octets, lu : ${taille:-rien})" $?

# 100 requêtes → le compteur de Caddy augmente d'exactement 100, puis Prometheus voit la nouvelle valeur.
avant=$(compteur_caddy)
for _ in $(seq 100); do avec_mdp -o /dev/null "$proxy/"; done
apres=$(compteur_caddy)
[ "$((apres - avant))" = "100" ]
verifier "Caddy : 100 requêtes → compteur +100 (avant $avant, après $apres)" $?
for _ in $(seq 40); do
  vu=$(promql 'sum(caddy_http_requests_total{server="web", handler="subroute"})')
  [ -n "$vu" ] && [ "$(printf '%.0f' "$vu")" -ge "$apres" ] && break
  sleep 1
done
[ -n "$vu" ] && [ "$(printf '%.0f' "$vu")" -ge "$apres" ]
verifier "Prometheus voit le compteur de Caddy à jour (attendu ≥ $apres, lu : ${vu:-rien})" $?

# ---------- Grafana ----------
mdp_grafana=$(cat "$coffre"/grafana_admin_password)

# tests_grafana ÉTAPE : connexion, droits, source de données, tableau de bord. Lancé deux fois : avant et après
# avoir effacé le volume de Grafana.
tests_grafana() {
  attendre_url "$proxy/grafana/api/health" 200
  verifier "Grafana ($1) : répond sous /grafana/ à travers Caddy" $?
  code=$(curl -s -o /dev/null -w '%{http_code}' "$proxy/grafana/api/user")
  [ "$code" = "401" ]
  verifier "Grafana ($1) : sans connexion, l'API refuse (reçu : $code)" $?
  code=$(grafana_connexion "$mdp_grafana")
  [ "$code" = "200" ]
  verifier "Grafana ($1) : connexion admin avec le mot de passe du coffre (reçu : $code)" $?
  # Le cookie suffit, même si le navigateur envoie aussi le mot de passe de serveur-http (retiré par Caddy).
  code=$(avec_mdp -b "$cookies" -o /dev/null -w '%{http_code}' "$proxy/grafana/api/user")
  [ "$code" = "200" ]
  verifier "Grafana ($1) : connecté, même avec l'en-tête Authorization de serveur-http (reçu : $code)" $?
  sante=$(curl -s -b "$cookies" "$proxy/grafana/api/datasources/uid/prometheus/health")
  grep -q '"status":"OK"' <<<"$sante"
  verifier "Grafana ($1) : source de données Prometheus provisionnée et joignable" $?
  code=$(curl -s -b "$cookies" -o /dev/null -w '%{http_code}' "$proxy/grafana/api/dashboards/uid/homelab")
  [ "$code" = "200" ]
  verifier "Grafana ($1) : tableau de bord « Homelab » provisionné (reçu : $code)" $?
  # Une requête faite PAR Grafana à Prometheus, comme le fait un panneau du tableau de bord.
  curl -s -b "$cookies" "$proxy/grafana/api/datasources/proxy/uid/prometheus/api/v1/query?query=up" \
    | grep -q '"status":"success"'
  verifier "Grafana ($1) : interroge Prometheus (requête « up »)" $?
}

code=$(grafana_connexion admin)
[ "$code" = "401" ]
verifier "Grafana : admin/admin refusé (reçu : $code)" $?
tests_grafana "volume d'origine"

# Le volume de Grafana effacé puis recréé : source de données et tableau de bord reviennent des fichiers.
# V1.11 : seulement avec --effacer-grafana. Effacer le volume perd le compte de service « vigie » et son jeton
# (vigie tombe en 401, 18/12/2026), les sessions et les réglages faits à la main.
if [ "${1:-}" = "--effacer-grafana" ]; then
  docker compose rm -sf grafana >/dev/null 2>&1
  docker volume rm homelab_grafana-data >/dev/null 2>&1
  verifier "volume homelab_grafana-data effacé" $?
  docker compose up -d grafana >/dev/null 2>&1
  tests_grafana "volume recréé"
else
  echo "SAUTÉ  effacement du volume de Grafana : relancer avec --effacer-grafana pour le tester (perd le jeton de vigie)"
fi

# ---------- Secrets ----------
git check-ignore -q .env && git check-ignore -q secrets/serveur_http_password \
  && git check-ignore -q secrets/grafana_admin_password && [ -z "$(git ls-files .env secrets)" ]
verifier "aucun secret suivi par Git" $?

echo
echo "$echecs échec(s)."
exit "$echecs"
