#!/usr/bin/env bash
# Tests de passage de la V1.21 : Racine, mon résolveur DNS filtrant, dans le homelab.
#   bash scripts/verifier-v1.21.sh           ne modifie rien : le conteneur, ses réponses, son journal, l'alerte, Grafana ;
#   bash scripts/verifier-v1.21.sh --panne   en plus, arrête Racine environ 2 min : l'alerte arrive sur le téléphone.
#                                            Si le PC est branché dessus (scripts/brancher.sh), Internet coupe pendant ce temps.
# À lancer sous Arch, sans sudo, après scripts/demarrer.sh. Le code de sortie est le nombre d'échecs.
# Aucun nom de domaine de la liste n'est affiché, ni aucune ligne du journal.
set -u
cd "$(dirname "$0")/.." || exit 1
coffre="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/coffre"
dossier_liste="$HOME/.local/share/homelab/racine"
echecs=0
tmp=$(mktemp -d)
essai=verifier-v1.21-racine
nettoyer() {
  docker rm -f "$essai" >/dev/null 2>&1
  docker network rm "$essai" >/dev/null 2>&1
  rm -rf "$tmp"
}
trap nettoyer EXIT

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
demander() { python3 -I scripts/demander.py "$@"; }
# page : la page /metrics de Racine, lue par Prometheus, le seul qui la joint. valeur SERIE : la valeur d'une série.
page() { docker compose exec -T prometheus wget -qO- http://racine:9153/metrics 2>/dev/null; }
valeur() { page | awk -v s="$1" '$1 == s {print $2}'; }

# ---------- Le conteneur ----------
attendue=$(sed -n 's/^ *image: \(ghcr\.io\/piotrgc\/racine:.*\)$/\1/p' compose.yaml)
[[ $attendue =~ :v[0-9.]+@sha256:[0-9a-f]{64}$ ]] && [ "$(docker inspect -f '{{.Config.Image}} {{.State.Running}}' homelab-racine-1 2>/dev/null)" = "$attendue true" ]
verifier "Racine tourne dans la version de compose.yaml, épinglée par digest" $?
durci=$(docker inspect --format '{{.Config.User}} {{.HostConfig.ReadonlyRootfs}} {{.HostConfig.CapDrop}} {{.HostConfig.SecurityOpt}} {{.HostConfig.Privileged}} {{gt .HostConfig.Memory 0}}' homelab-racine-1 2>/dev/null)
[ "$durci" = "65534:65534 true [ALL] [no-new-privileges:true] false true" ]
verifier "Racine est durcie comme les autres (trouvé : $durci)" $?
reseaux=$(docker inspect --format '{{range $nom, $_ := .NetworkSettings.Networks}}{{$nom}} {{end}}' homelab-racine-1 2>/dev/null | xargs)
internes=$(docker network inspect --format '{{.Internal}}' homelab_metrics-racine homelab_sortie-racine 2>/dev/null | xargs)
[ "$reseaux" = "homelab_metrics-racine homelab_sortie-racine" ] && [ "$internes" = "true false" ]
verifier "Racine est sur sa sortie et sur metrics-racine, interne (trouvé : $reseaux)" $?
membres=$(docker network inspect --format '{{range .Containers}}{{.Name}} {{end}}' homelab_sortie-racine 2>/dev/null | xargs)
[ "$membres" = "homelab-racine-1" ]
verifier "Sa sortie n'est qu'à elle (trouvé : $membres)" $?

# ---------- Jamais un résolveur ouvert ----------
ecoute=$(ss -Hltnu 'sport = :5300' | awk '{print $1, $5}' | sort | xargs)
[ "$ecoute" = "tcp 127.0.0.1:5300 udp 127.0.0.1:5300" ]
verifier "Le port 5300 n'écoute que sur 127.0.0.1, en UDP et en TCP (trouvé : $ecoute)" $?
ip_lan=$(ip -4 route get 1.1.1.1 2>/dev/null | grep -o 'src [0-9.]*' | cut -d' ' -f2)
ip_ts=$(tailscale ip -4 2>/dev/null)
ouverts=""
for ip in "$ip_lan" "$ip_ts"; do
  for mode in "" --tcp; do
    [ -n "$ip" ] && demander example.org ${mode:+"$mode"} --a "$ip:5300" | grep -q '^PAS DE RÉPONSE' || ouverts="$ouverts $ip/${mode:-udp}"
  done
done
[ -z "$ouverts" ]
verifier "Injoignable par le réseau local et par Tailscale (ouverts :${ouverts:- aucun})" $?

# ---------- Ses réponses ----------
demander example.org | grep -q '^NOERROR [0-9]'
verifier "Racine trouve example.org en UDP, depuis les serveurs racine" $?
demander example.org --tcp | grep -q '^NOERROR [0-9]'
verifier "Et en TCP" $?
nombre=$(valeur racine_liste_domaines)
[ "${nombre:-0}" -ge 100000 ]
verifier "La vraie liste est chargée ($nombre domaines)" $?
# Un domaine pris au milieu de la liste, sans l'afficher.
bloque=$(grep -E '^[a-z0-9.-]+$' "$dossier_liste/refuses.txt" 2>/dev/null | sed -n 500000p)
avant=$(valeur 'racine_questions_total{resultat="bloquee"}')
[ -n "$bloque" ] && demander "www.$bloque" | grep -qx NXDOMAIN && [ "$(valeur 'racine_questions_total{resultat="bloquee"}')" -gt "$avant" ]
verifier "Un sous-domaine d'un domaine de la liste est refusé, et compté comme bloqué" $?
montages=$(docker inspect --format '{{range .Mounts}}{{.Destination}}={{.RW}} {{end}}' homelab-racine-1 2>/dev/null | xargs -n1 | sort | xargs)
[ "$montages" = "/journal=true /listes=false" ] && [ -z "$(git ls-files | grep -iE 'refuses|hagezi')" ]
verifier "La liste est en lecture seule, et absente du dépôt (trouvé : $montages)" $?

# ---------- Son journal : en mémoire, lisible par Sonde (même compte, nobody) ----------
type_volume=$(docker volume inspect --format '{{.Options.type}} {{.Options.o}}' homelab_journal-racine 2>/dev/null)
[ "$type_volume" = "tmpfs uid=65534,gid=65534,mode=0750,size=32m" ]
verifier "Le journal est en mémoire, jamais sur le disque (trouvé : $type_volume)" $?
image_prom=$(docker inspect --format '{{.Config.Image}}' homelab-prometheus-1 2>/dev/null)
nom="verifier-$RANDOM$RANDOM.example.org"
demander "$nom" >/dev/null
docker run --rm --network none --read-only --cap-drop ALL --security-opt no-new-privileges:true \
  -v homelab_journal-racine:/journal:ro --entrypoint grep "$image_prom" -q "\"nom\":\"$nom\.\"" /journal/racine.log
verifier "Une question arrive dans le journal, lu par nobody en lecture seule" $?
! page | grep -v '^#' | grep -qE 'example|\.(com|org|net)'
verifier "Aucun nom de domaine dans les métriques" $?

# ---------- Contre les fausses réponses : le port source, vu de l'autre côté de Docker ----------
# Une Racine jetable, avec la liste d'attente de demarrer.sh : on vérifie du même coup qu'elle démarre avec.
echo "liste-absente.invalid" >"$tmp/refuses.txt"
chmod 755 "$tmp"
docker network create --subnet 10.213.250.0/24 "$essai" >/dev/null 2>&1
docker run -d --name "$essai" --network "$essai" --ip 10.213.250.2 -p 127.0.0.1:15300:5300/udp --read-only --cap-drop ALL \
  --security-opt no-new-privileges -v "$tmp:/listes:ro" "$attendue" -ecouter 10.213.250.2:5300 -reseau-prive \
  -mode transmettre -amont "$ip_lan:15353" -bloquer /listes/refuses.txt >/dev/null 2>&1
attendre 6 sh -c "docker logs $essai 2>&1 | grep -q 'écoute sur'"
verifier "Sans la vraie liste, la liste d'attente suffit à démarrer" $?
mesure=$(python3 -I scripts/port-source.py "$ip_lan" 2>&1)
verifier "Port source imprévisible une fois sorti de Docker ($mesure)" $?

# ---------- Prometheus et Grafana ----------
promql() { docker compose exec -T prometheus wget -qO- --post-data "query=$1" http://127.0.0.1:9090/api/v1/query 2>/dev/null; }
en_ligne() { promql 'up{job="racine"}' | grep -q '"1"\]'; }
attendre 45 en_ligne
verifier "Prometheus lit Racine" $?
regles=$(docker compose exec -T prometheus wget -qO- http://127.0.0.1:9090/api/v1/rules 2>/dev/null)
grep -q RacineTombee <<<"$regles" && grep -q ListeRacineAbsente <<<"$regles"
verifier "Prometheus a chargé les alertes RacineTombee et ListeRacineAbsente" $?
docker run --rm --network none -v "$PWD/prometheus:/alertes:ro" -w /alertes --entrypoint promtool "$image_prom" test rules alertes_test.yml >/dev/null 2>&1
verifier "Les alertes partent au bon moment (promtool)" $?
# Le jeton de vigie (compte Viewer), passé par l'entrée standard : jamais dans la liste des processus.
printf 'header = "Authorization: Bearer %s"\n' "$(cat "$coffre/grafana_vigie_jeton" 2>/dev/null)" \
  | curl -s -K - http://127.0.0.1:8000/grafana/api/dashboards/uid/racine | grep -q '"title":"Racine"'
verifier "Grafana a chargé le tableau « Racine »" $?

# ---------- Brancher et débrancher : rien n'est lancé pour de vrai ----------
sortie=$(bash scripts/debrancher.sh --a-blanc 2>&1) && grep -q "rien n'a été changé" <<<"$sortie"
verifier "debrancher.sh --a-blanc passe" $?
if systemctl is-active --quiet systemd-resolved; then
  echo "SAUTÉ  brancher.sh --a-blanc : le PC est déjà branché"
else
  sortie=$(bash scripts/brancher.sh --a-blanc 2>&1) && grep -q "rien n'a été changé" <<<"$sortie"
  verifier "brancher.sh --a-blanc passe, contrôles de départ compris" $?
fi

# ---------- La panne ----------
if [ "${1:-}" = "--panne" ]; then
  debut=$(date +%s)
  # Racine repart même si le script est interrompu.
  trap 'docker compose start racine >/dev/null 2>&1; nettoyer' EXIT
  docker compose stop racine >/dev/null 2>&1
  recu() {
    printf 'header = "Authorization: Bearer %s"\n' "$(cat "$coffre/ntfy_jeton_alertmanager" 2>/dev/null)" \
      | curl -s --max-time 5 -K - "http://127.0.0.1:8002/homelab/json?poll=1&since=$debut" | grep -q 'Racine (DNS) ne répond plus'
  }
  echo "       (Racine arrêtée ; l'alerte arrive en 2 min environ, aussi sur le téléphone)"
  attendre 330 recu
  verifier "L'alerte « Racine ne répond plus » est arrivée dans ntfy" $?
  docker compose start racine >/dev/null 2>&1
  repond() { demander example.org; }
  attendre 30 repond
  verifier "Racine relancée répond de nouveau" $?
fi

echo
echo "$echecs échec(s)."
exit "$echecs"
