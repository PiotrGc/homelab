#!/usr/bin/env bash
# Tests de passage de la V1.2 : l'app Candidatures (https://github.com/PiotrGc/candidatures) dans le homelab.
#   - elle tourne durcie, avec l'image épinglée par digest dans compose.yaml, sur ses deux réseaux et aucun autre ;
#   - par Caddy (127.0.0.1:8001) : connexion, ajout d'une candidature avec un PDF, téléchargement du PDF ;
#   - par Tailscale : HTTPS sur le port 8443, une autre origine que serveur-http et Grafana (443), qui, elle,
#     ne mène jamais à l'app ; rien sur le Wi-Fi ;
#   - Prometheus lit ses métriques ; personne d'autre ne joint ni son site ni ses métriques ;
#   - une sauvegarde (scripts/sauvegarder.sh), remise dans un volume VIDE, redonne les mêmes candidatures et
#     les mêmes fichiers.
# À lancer sous Arch, sans sudo, après « docker compose up -d » et les deux « tailscale serve » :
#   bash scripts/verifier-v1.2.sh
# Attention :
# - il crée une candidature fictive « Témoin V1.2 » avec un petit PDF, puis la supprime à la fin ;
# - il lance scripts/sauvegarder.sh (kv-go, Prometheus et Grafana s'arrêtent quelques secondes) : une
#   sauvegarde de plus dans backups/ ;
# - il ne restaure rien dans le homelab : la sauvegarde est remise dans un volume jetable, effacé ensuite.
set -u
cd "$(dirname "$0")/.." || exit 1
# V1.6 : les mots de passe sont lus dans le coffre déverrouillé (scripts/demarrer.sh), plus dans secrets/,
# qui ne garde que le coffre chiffré.
coffre="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/coffre"

site=http://localhost:8001 # localhost : curl n'envoie le cookie de session (Secure) en HTTP qu'à localhost
echecs=0
tmp=$(mktemp -d)
volume_essai=homelab-verifier-v1.2
essai=verifier-v1.2-app
nettoyer() {
  docker rm -f "$essai" >/dev/null 2>&1
  docker volume rm -f "$volume_essai" >/dev/null 2>&1
  rm -rf "$tmp"
}
trap nettoyer EXIT
nettoyer
tmp=$(mktemp -d)

# verifier NOM CODE : affiche le résultat d'un test (CODE = le $? du test, 0 = réussi) et compte les échecs.
# Attention : aucun $(…) dans les arguments, il remettrait $? à 0 avant qu'on le lise.
verifier() {
  if [ "$2" = "0" ]; then echo "OK     $1"; else echo "ÉCHEC  $1"; echecs=$((echecs + 1)); fi
}

# requete URL_DE_BASE ARGS… : curl avec le cookie de la session de ce test et l'en-tête Origin de l'app (sa
# protection contre les autres origines le compare à Host). Affiche le code ; le corps va dans $tmp/corps.
requete() {
  local base=$1 jarre
  shift
  # Un fichier de cookies par site, nommé sans « / » ni « : » (l'adresse entière ferait un chemin de dossiers).
  jarre="$tmp/cookies-$(tr -c 'a-z0-9' _ <<<"$base")"
  curl -s -o "$tmp/corps" -w '%{http_code}' --max-time 15 -b "$jarre" -c "$jarre" \
    -H "Origin: $(cut -d/ -f1-3 <<<"$base")" "$@"
}
# connecter URL_DE_BASE : la connexion, le mot de passe passé à curl par son entrée (invisible dans ps).
connecter() {
  printf '%s' "$(cat "$coffre"/candidatures_password)" | requete "$1" --data-urlencode mot_de_passe@- "$1/connexion"
}

# depuis SERVICE COMMANDE : COMMANDE dans un conteneur jetable qui partage le réseau de SERVICE (voir
# verifier-v1.1.sh). L'image de Prometheus fournit wget ; aucun droit.
image_prom=$(docker inspect --format '{{.Config.Image}}' "$(docker compose ps -q prometheus)" 2>/dev/null)
depuis() {
  docker run --rm --network "container:$(docker compose ps -q "$1")" --read-only --cap-drop ALL \
    --security-opt no-new-privileges:true --entrypoint sh "$image_prom" -c "$2" >/dev/null 2>&1
}

# promql REQUÊTE : la valeur du premier résultat d'une requête Prometheus (vide si aucun).
promql() {
  docker compose exec -T prometheus wget -qO- --post-data "query=$1" http://localhost:9090/api/v1/query \
    2>/dev/null | grep -o '"value":\[[^]]*\]' | head -1 | sed -E 's/.*,"([^"]*)"\]/\1/'
}

# ---------- Le service ----------
conteneur=$(docker compose ps -q candidatures)
image=$(docker inspect --format '{{.Config.Image}}' "$conteneur" 2>/dev/null)
# L'image en marche est celle de compose.yaml, épinglée par digest (v0.6.0 à la V1.2, puis les suivantes).
attendue=$(docker compose config --images candidatures)
[[ $attendue == ghcr.io/piotrgc/candidatures:v*@sha256:* ]] && [ "$image" = "$attendue" ]
verifier "candidatures tourne avec l'image de compose.yaml, épinglée par digest (trouvé : ${image:-pas lancé})" $?
durci=$(docker inspect --format '{{.Config.User}} {{.HostConfig.ReadonlyRootfs}} {{.HostConfig.CapDrop}} {{.HostConfig.SecurityOpt}} {{.HostConfig.Memory}}' "$conteneur" 2>/dev/null)
[ "$durci" = "65534:65534 true [ALL] [no-new-privileges:true] 134217728" ]
verifier "durcie : nobody, lecture seule, aucune capacité, no-new-privileges, 128 Mo (trouvé : $durci)" $?
reseaux=$(docker inspect --format '{{range $nom, $_ := .NetworkSettings.Networks}}{{$nom}} {{end}}' "$conteneur" 2>/dev/null | xargs)
# Depuis la V1.3, un troisième : sa sortie vers Internet (verifier-v1.3.sh).
[ "$reseaux" = "homelab_metrics-candidatures homelab_sortie-candidatures homelab_web-candidatures" ]
verifier "sur ses trois réseaux seulement (trouvé : $reseaux)" $?
for reseau in homelab_web-candidatures homelab_metrics-candidatures; do
  [ "$(docker network inspect --format '{{.Internal}}' "$reseau" 2>/dev/null)" = "true" ]
  verifier "$reseau est interne (aucune sortie)" $?
done
docker compose exec -T caddy caddy validate --config /etc/caddy/Caddyfile >/dev/null 2>&1
verifier "Caddyfile valide (caddy validate)" $?

# ---------- Par Caddy : le parcours du téléphone, depuis le PC ----------
curl -s -D "$tmp/entetes" -o /dev/null --max-time 5 "$site/connexion"
grep -qi "^content-security-policy: default-src 'none'" "$tmp/entetes"
verifier "127.0.0.1:8001 : la page de connexion de l'app, avec sa CSP" $?
[ "$(connecter "$site")" = "303" ]
verifier "connexion avec le mot de passe du coffre (candidatures_password)" $?
code=$(requete "$site" --data-urlencode "entreprise=Témoin V1.2" -d poste=Vérification -d type=stage -d etat=a_envoyer "$site/candidatures")
id=$(requete "$site" "$site/candidatures" >/dev/null; grep -o 'href="/candidatures/[0-9]*"[^>]*>Témoin V1.2<' "$tmp/corps" | grep -o '[0-9]\+' | head -1)
[ "$code" = "303" ] && [ -n "$id" ]
verifier "ajout de la candidature « Témoin V1.2 » (n°${id:-?})" $?
printf '%%PDF-1.7\n%% fichier fictif du test V1.2\n%%%%EOF\n' > "$tmp/temoin.pdf"
code=$(requete "$site" --form-string sorte=cv -F "fichier=@$tmp/temoin.pdf;type=application/pdf" "$site/candidatures/$id/pieces")
piece=$(requete "$site" "$site/candidatures/$id" >/dev/null; grep -o "/candidatures/$id/pieces/[0-9]*\"" "$tmp/corps" | head -1 | tr -d '"')
[ "$code" = "303" ] && [ -n "$piece" ]
verifier "pièce jointe : un PDF envoyé (${piece:-aucune})" $?
[ "$(requete "$site" "$site$piece")" = "200" ] && cmp -s "$tmp/corps" "$tmp/temoin.pdf"
verifier "pièce jointe : le PDF téléchargé est identique à l'envoyé" $?

# ---------- Par Tailscale : une origine à part, et rien sur le Wi-Fi ----------
statut=$(tailscale status --json 2>/dev/null)
hote=$(python3 -I -c 'import json,sys; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))' <<<"$statut" 2>/dev/null)
ip_ts=$(tailscale ip -4 2>/dev/null)
ip_lan=$(ip -4 route get 1.1.1.1 2>/dev/null | grep -o 'src [0-9.]*' | cut -d' ' -f2)
relais=$(tailscale serve status --json 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin)
print(sorted((d.get("TCP") or {}).keys()), {k.rsplit(":", 1)[1]: [h.get("Proxy") for h in (w.get("Handlers") or {}).values()] for k, w in (d.get("Web") or {}).items()}, bool(d.get("AllowFunnel")))' 2>/dev/null)
# Depuis la V1.4, un troisième relais : ntfy (8444 → 8002).
[ "$relais" = "['443', '8443', '8444'] {'443': ['http://127.0.0.1:8000'], '8443': ['http://127.0.0.1:8001'], '8444': ['http://127.0.0.1:8002']} False" ]
verifier "tailscale serve : 443 → 8000, 8443 → 8001, 8444 → 8002, Funnel coupé (trouvé : $relais)" $?
curl -s -D "$tmp/entetes" -o /dev/null --max-time 10 "https://$hote:8443/connexion"
grep -qi "^content-security-policy: default-src 'none'" "$tmp/entetes" && grep -q '^HTTP/[0-9.]* 200' "$tmp/entetes"
verifier "https://<pc>.ts.net:8443/ : l'app, en HTTPS avec un certificat valide" $?
tsite="https://$hote:8443"
[ "$(connecter "$tsite")" = "303" ] && grep -qi 'set-cookie: __Host-session' <(printf '%s' "$(cat "$coffre"/candidatures_password)" \
  | curl -s -D - -o /dev/null --max-time 10 -H "Origin: $tsite" --data-urlencode mot_de_passe@- "$tsite/connexion")
verifier "par Tailscale : connexion, cookie __Host-session posé" $?
# L'origine de Grafana (443) ne mène jamais à l'app : /connexion, /export.json y sont des pages de serveur-http.
for chemin in /connexion /export.json /candidatures; do
  curl -s -D "$tmp/entetes" -o "$tmp/corps" --max-time 10 "https://$hote$chemin"
  ! grep -qi "content-security-policy: default-src 'none'" "$tmp/entetes" && ! grep -q 'candidatures-' "$tmp/corps"
  verifier "https://<pc>.ts.net$chemin (origine de Grafana) : pas l'app" $?
done
# Un formulaire envoyé depuis l'origine de Grafana vers l'app est refusé (Sec-Fetch-Site: same-site).
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 -b "$tmp/cookies-$(tr -c 'a-z0-9' _ <<<"$tsite")" -H "Origin: https://$hote" \
  -H 'Sec-Fetch-Site: same-site' -d mode=clair -d theme=nuit -d accent=bleu "$tsite/reglages")
[ "$code" = "403" ]
verifier "POST vers l'app depuis l'origine de Grafana : refusé (reçu : $code)" $?
ouverts=""
for port in 8001 8081 8443 9090; do
  curl -sk -o /dev/null --max-time 2 "https://$ip_lan:$port/"
  r=$?
  [ "$r" = 7 ] || [ "$r" = 28 ] || ouverts="$ouverts $port"
done
[ -z "$ouverts" ]
verifier "IP Wi-Fi ($ip_lan) : 8001, 8081, 8443, 9090 fermés (ouverts :${ouverts:- aucun})" $?
ouverts=""
for port in 8001 8081 9090; do
  curl -s -o /dev/null --max-time 2 "http://$ip_ts:$port/"
  r=$?
  [ "$r" = 7 ] || [ "$r" = 28 ] || ouverts="$ouverts $port"
done
[ -z "$ouverts" ]
verifier "IP Tailscale : 8001, 8081, 9090 fermés, seul le relais 8443 répond (ouverts :${ouverts:- aucun})" $?
git check-ignore -q secrets/candidatures_password && ! git grep -q -F "$hote" -- . 2>/dev/null
verifier "le secret et le nom du tailnet ne sont dans aucun fichier suivi par Git" $?

# ---------- Métriques et isolation ----------
for _ in $(seq 45); do [ "$(promql 'up{job="candidatures"}')" = "1" ] && break; sleep 1; done
[ "$(promql 'up{job="candidatures"}')" = "1" ]
verifier "Prometheus lit les métriques de l'app (up{job=\"candidatures\"} = 1)" $?
docker compose exec -T prometheus wget -qO- -T 3 http://candidatures:9090/metrics 2>/dev/null > "$tmp/metrics"
grep -q '^candidatures_http_requests_total{route="POST /candidatures",code="303"}' "$tmp/metrics" && ! grep -q 'Témoin' "$tmp/metrics"
verifier "page /metrics : l'ajout compté sous sa route, aucun nom d'entreprise" $?
depuis caddy 'wget -qO- -T 3 http://candidatures:8080/connexion | grep -q mot_de_passe'
verifier "témoin : depuis Caddy, le site de l'app répond" $?
depuis caddy '! wget -qO- -T 3 http://10.213.41.2:9090/metrics && ! wget -qO- -T 3 http://candidatures:9090/metrics'
verifier "depuis Caddy : métriques de l'app injoignables" $?
depuis prometheus '! wget -qO- -T 3 http://10.213.40.2:8080/connexion && ! wget -qO- -T 3 http://candidatures:8080/connexion'
verifier "depuis Prometheus : le site de l'app injoignable" $?
for service in serveur-http kv-go grafana; do
  depuis "$service" '! wget -qO- -T 3 http://candidatures:8080/ && ! wget -qO- -T 3 http://10.213.40.2:8080/ && ! wget -qO- -T 3 http://10.213.41.2:9090/metrics'
  verifier "depuis $service : ni le site ni les métriques de l'app" $?
done
depuis candidatures 'wget -qO- -T 3 http://10.213.41.2:9090/metrics | grep -q ^candidatures_'
verifier "témoin : dans le réseau de l'app, ses métriques répondent" $?
depuis candidatures '! wget -qO- -T 3 http://serveur-http:8080/ && ! wget -qO- -T 3 http://10.213.37.3:9090/-/healthy && ! wget -qO- -T 3 http://grafana:3000/api/health && ! wget -qO- -T 3 http://kv-go:9121/metrics'
verifier "l'app ne joint ni serveur-http, ni Prometheus, ni Grafana, ni kv-go" $?

# ---------- Sauvegarde, puis restauration dans un volume vide ----------
avant=$(requete "$site" "$site/export.json" >/dev/null; grep -v '"exporte_le"' "$tmp/corps")
sortie=$(bash scripts/sauvegarder.sh 2>&1)
dossier=$(sed -n 's/^Sauvegarde : //p' <<<"$sortie")
[ -n "$dossier" ] && [ -f "$dossier/candidatures-data.tar.gz" ] && (cd "$dossier" && sha256sum --check --quiet SHA256SUMS)
verifier "sauvegarde : $dossier, avec candidatures-data.tar.gz et ses empreintes" $?
contenu=$(tar -tzf "$dossier/candidatures-data.tar.gz" 2>/dev/null | sort | xargs)
grep -q '\./sauvegarde\.db' <<<"$contenu" && grep -q '\./fichiers/' <<<"$contenu" && ! grep -qE 'candidatures\.db(-wal|-shm)?( |$)' <<<"$contenu"
verifier "archive : la copie de la base et les pièces jointes, sans la base vivante ni -wal ni -shm" $?
image_cand=$(docker compose config --images candidatures)
docker volume create "$volume_essai" >/dev/null
# Les mêmes commandes que scripts/restaurer.sh, dans un volume vide.
docker run --rm --network none --read-only --cap-drop ALL --cap-add CHOWN --cap-add DAC_OVERRIDE --cap-add FOWNER \
  --security-opt no-new-privileges -v "$volume_essai:/volume" -v "$PWD/$dossier:/sauvegarde:ro" \
  alpine:3.24.4@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf \
  sh -c 'find /volume -mindepth 1 -delete && tar -xzf /sauvegarde/candidatures-data.tar.gz -C /volume && mv /volume/sauvegarde.db /volume/candidatures.db'
# Une app jetable sur ce volume, sur son propre port de test : mêmes candidatures ? même PDF ?
docker run -d --name "$essai" -p 127.0.0.1:18001:8080 --read-only --cap-drop ALL --security-opt no-new-privileges \
  -v "$volume_essai:/data" -v "$coffre/candidatures_password:/run/secrets/mot_de_passe:ro" "$image_cand" >/dev/null
essai_site=http://localhost:18001
for _ in $(seq 50); do curl -s -o /dev/null --max-time 1 "$essai_site/connexion" && break; sleep 0.1; done
connecter "$essai_site" >/dev/null
apres=$(requete "$essai_site" "$essai_site/export.json" >/dev/null; grep -v '"exporte_le"' "$tmp/corps")
grep -q '"entreprise": "Témoin V1.2"' <<<"$avant" && [ "$avant" = "$apres" ]
verifier "restauration dans un volume vide : export JSON identique (candidatures, historique, pièces)" $?
[ "$(requete "$essai_site" "$essai_site$piece")" = "200" ] && cmp -s "$tmp/corps" "$tmp/temoin.pdf"
verifier "restauration dans un volume vide : le PDF est identique" $?
docker rm -f "$essai" >/dev/null 2>&1

# ---------- Ménage : la candidature fictive disparaît du homelab ----------
[ "$(requete "$site" -X POST "$site/candidatures/$id/supprimer")" = "303" ] && [ "$(requete "$site" "$site/candidatures/$id")" = "404" ]
verifier "ménage : « Témoin V1.2 » et son PDF supprimés" $?

echo
echo "$echecs échec(s)."
exit "$echecs"
