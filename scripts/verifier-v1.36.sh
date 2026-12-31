#!/usr/bin/env bash
# Tests de passage de la V1.36 : Portier, à l'essai à côté de Caddy, répond comme lui.
#   bash scripts/verifier-v1.36.sh   ne modifie rien, et n'envoie aucun mot de passe.
# À lancer sous Arch, sans sudo, après scripts/demarrer.sh. Le code de sortie est le nombre d'échecs.
set -u
cd "$(dirname "$0")/.." || exit 1
echecs=0
tmp=$(mktemp -d)
trap 'rm -f "$tmp"/*; rmdir "$tmp"' EXIT

# verifier NOM CODE : affiche le résultat d'un test (CODE = le $? du test, 0 = réussi) et compte les échecs.
# Attention : aucun $(…) dans les arguments, il remettrait $? à 0 avant qu'on le lise.
verifier() {
  if [ "$2" = "0" ]; then echo "OK     $1"; else echo "ÉCHEC  $1"; echecs=$((echecs + 1)); fi
}

# reponse FICHIER URL [OPTIONS DE CURL…] : ce qui doit être pareil des deux côtés : le code, quelques en-têtes, et
# l'empreinte du corps.
reponse() {
  local sortie=$1 url=$2
  shift 2
  curl -s -m 15 -o "$tmp/corps" -D "$tmp/entetes" -w '%{http_code}\n' "$@" "$url" >"$sortie"
  tr -d '\r' <"$tmp/entetes" | grep -iE '^(content-type|content-encoding|content-range|www-authenticate|location|content-security-policy|x-content-type-options):' |
    tr '[:upper:]' '[:lower:]' | sort >>"$sortie"
  sha256sum <"$tmp/corps" >>"$sortie"
}

# pareil NOM CODE_ATTENDU SITE PORT_DE_CADDY CHEMIN [OPTIONS…] : la même demande, avec le même nom de site, à Caddy puis à Portier.
pareil() {
  local nom=$1 code=$2 site=$3 port=$4 chemin=$5
  shift 5
  reponse "$tmp/caddy" "http://$site.localhost:$port$chemin" "$@"
  reponse "$tmp/portier" "http://$site.localhost:8003$chemin" "$@"
  # Une adresse complète dans « Location » contient le port demandé : le seul écart permis.
  sed -i -E "s#(localhost):($port|8003)#\1#" "$tmp/caddy" "$tmp/portier"
  [ "$(head -1 "$tmp/portier")" = "$code" ] && cmp -s "$tmp/caddy" "$tmp/portier"
  local resultat=$?
  verifier "$nom : $code, comme Caddy" $resultat
  [ $resultat = 0 ] || diff "$tmp/caddy" "$tmp/portier" | cut -c1-200
}

# ---------- Le conteneur ----------
[ "$(docker inspect -f '{{.State.Running}} {{.Config.User}} {{.HostConfig.ReadonlyRootfs}} {{.HostConfig.CapDrop}} {{.HostConfig.SecurityOpt}} {{.HostConfig.Privileged}}' homelab-portier-1 2>/dev/null)" = \
  "true 65534:65534 true [ALL] [no-new-privileges:true] false" ]
verifier "Portier tourne, durci comme les autres" $?
[ "$(docker port homelab-portier-1)" = "8080/tcp -> 127.0.0.1:8003" ]
verifier "Un seul port publié, sur 127.0.0.1" $?
! tailscale serve status 2>/dev/null | grep -q ':8003'
verifier "Tailscale ne le relaie pas" $?
metriques=$(docker compose exec -T prometheus wget -qO- http://portier:9180/metrics 2>/dev/null)
[ "$(grep -c '^portier_service_debout{.*} 1$' <<<"$metriques")" = 4 ] && ! grep -q '^portier_service_debout{.*} 0$' <<<"$metriques"
verifier "Prometheus lit ses métriques, et les quatre services sont debout" $?

# ---------- Les mêmes demandes, à Caddy et à Portier ----------
pareil "serveur-http, sans mot de passe" 401 notes 8000 /
pareil "Grafana, la santé" 200 notes 8000 /grafana/api/health
pareil "Grafana, sans compte" 401 notes 8000 /grafana/api/user
# Le plus gros script de la page de connexion : assez long pour la compression et les morceaux.
script=$(curl -s -m 10 http://notes.localhost:8000/grafana/login | grep -oE 'public/build/[A-Za-z0-9._/-]+\.js' | head -1)
[ -n "$script" ]
verifier "Grafana, la page de connexion nomme ses scripts" $?
pareil "Grafana, un script" 200 notes 8000 "/grafana/$script"
pareil "Grafana, un script compressé" 200 notes 8000 "/grafana/$script" -H 'Accept-Encoding: gzip'
pareil "Grafana, un morceau de script" 206 notes 8000 "/grafana/$script" -r 100-299
pareil "Candidatures, sans session" 303 candidatures 8001 /
pareil "Candidatures, la page de connexion" 200 candidatures 8001 /connexion
pareil "Candidatures, un formulaire venu d'un autre site" 403 candidatures 8001 /connexion -H 'Origin: http://exemple.invalid' -d x=y
pareil "ntfy, la santé" 200 alertes 8002 /v1/health
pareil "ntfy, un sujet sans compte" 403 alertes 8002 '/essai/json?poll=1'

# ---------- Ce que Portier doit refuser ----------
head -c 70000 /dev/zero >"$tmp/gros"
[ "$(curl -s -m 10 -o /dev/null -w '%{http_code}' --data-binary @"$tmp/gros" http://alertes.localhost:8003/essai)" = 413 ]
verifier "Un corps trop gros pour ntfy : 413" $?
[ "$(curl -s -m 10 -o /dev/null -w '%{http_code}' http://inconnu.localhost:8003/)" = 421 ]
verifier "Un site inconnu : 421" $?

echo
echo "$echecs échec(s)."
exit "$echecs"
