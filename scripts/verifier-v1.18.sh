#!/usr/bin/env bash
# Tests de passage de la V1.18 : la version application de Candidatures (installable sur l'iPhone et le PC), et la panne
# du journal de kv-go visible dans Prometheus, avec son alerte.
# Ne modifie rien. À lancer sous Arch, sans sudo, après scripts/demarrer.sh : bash scripts/verifier-v1.18.sh
# Le code de sortie est le nombre d'échecs.
set -u
cd "$(dirname "$0")/.." || exit 1
echecs=0

# verifier NOM CODE : affiche le résultat d'un test (CODE = le $? du test, 0 = réussi) et compte les échecs.
# Attention : aucun $(…) dans les arguments, il remettrait $? à 0 avant qu'on le lise.
verifier() {
  if [ "$2" = "0" ]; then echo "OK     $1"; else echo "ÉCHEC  $1"; echecs=$((echecs + 1)); fi
}

for app in candidatures kv-go; do
  attendue=$(sed -n "s/^ *image: \(ghcr\.io\/piotrgc\/$app:.*\)$/\1/p" compose.yaml)
  [[ $attendue =~ :v[0-9.]+@sha256:[0-9a-f]{64}$ ]] && [ "$(docker inspect -f '{{.Config.Image}} {{.State.Running}}' "homelab-$app-1" 2>/dev/null)" = "$attendue true" ]
  verifier "$app tourne dans la version de compose.yaml, épinglée par digest" $?
done

# ---------- L'application Candidatures, à travers Caddy ----------
site=http://127.0.0.1:8001
# Par Tailscale aussi : l'iPhone n'installe une app que depuis une adresse HTTPS. Le nom du PC vient de .env.
https=$(sed -n 's/^NTFY_BASE_URL=//p' .env | sed 's/:8444.*//'):8443
curl -s "$site/connexion" | grep -q '<link rel="manifest" href="/statique/app.webmanifest">'
verifier "La page donne l'adresse du manifeste" $?
curl -s "$site/statique/app.webmanifest" | python3 -I -c 'import json,sys; m=json.load(sys.stdin); sys.exit(not (m["display"]=="standalone" and m["start_url"]=="/" and len(m["icons"])==3))'
verifier "Le manifeste est valide (plein écran, départ à l'accueil, 3 icônes)" $?
entetes=$(curl -s -D - -o /dev/null --max-time 10 "$https/sw.js")
grep -q '^HTTP/[0-9.]* 200' <<<"$entetes" && grep -qi '^content-type: text/javascript' <<<"$entetes" && grep -qi "connect-src 'self'" <<<"$entetes"
verifier "Le service worker est servi à la racine, en HTTPS par Tailscale" $?
page=$(curl -s "$site/hors-ligne")
grep -q 'Homelab injoignable' <<<"$page" && ! grep -q 'name="mot_de_passe"' <<<"$page"
verifier "La page hors ligne s'ouvre sans session" $?
code=$(curl -s -o /dev/null -w '%{http_code}' "$site/candidatures")
[ "$code" = 303 ]
verifier "Les candidatures, elles, demandent toujours une session (code $code)" $?

# ---------- Le journal de kv-go ----------
promql() { docker compose exec -T prometheus wget -qO- --post-data "query=$1" http://127.0.0.1:9090/api/v1/query 2>/dev/null; }
promql 'kv_go_aof_write_failed' | grep -q '"0"\]'
verifier "Prometheus voit le journal de kv-go en bonne santé" $?
docker compose exec -T prometheus wget -qO- http://127.0.0.1:9090/api/v1/rules 2>/dev/null | grep -q JournalKvGoEnPanne
verifier "Prometheus a chargé l'alerte JournalKvGoEnPanne" $?
image_prom=$(docker inspect --format '{{.Config.Image}}' homelab-prometheus-1 2>/dev/null)
docker run --rm --network none -v "$PWD/prometheus:/alertes:ro" -w /alertes --entrypoint promtool "$image_prom" test rules alertes_test.yml >/dev/null 2>&1
verifier "L'alerte part après une minute de panne, pas sur un raté isolé (promtool)" $?

echo
echo "$echecs échec(s)."
exit "$echecs"
