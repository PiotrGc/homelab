#!/usr/bin/env bash
# Tests de passage de la V1.7 : devant Grafana, Caddy ne retire plus que le mot de passe du navigateur (« Basic »).
# Un jeton « Bearer » passe : c'est ainsi que vigie (https://github.com/PiotrGc/vigie) lit Prometheus, avec le jeton
# d'un compte de service Viewer de Grafana. Ne modifie aucun conteneur.
# À lancer APRÈS « docker compose up -d --force-recreate caddy » et « coffre deverrouiller », avec le jeton de vigie
# rangé dans le coffre sous le nom grafana_vigie_jeton.
set -u
cd "$(dirname "$0")/.." || exit 1
echecs=0
proxy=http://127.0.0.1:8000
coffre="$XDG_RUNTIME_DIR/coffre"
requete="$proxy/grafana/api/datasources/proxy/uid/prometheus/api/v1/query?query=up"

# verifier NOM CODE : affiche le résultat d'un test (CODE = le $? du test, 0 = réussi) et compte les échecs.
# Attention : aucun $(…) dans les arguments, il remettrait $? à 0 avant qu'on le lise.
verifier() {
  if [ "$2" = "0" ]; then echo "OK     $1"; else echo "ÉCHEC  $1"; echecs=$((echecs + 1)); fi
}

# avec_jeton JETON CURL… : curl avec l'en-tête « Authorization: Bearer JETON », passé par l'entrée standard (-K -) :
# le jeton n'apparaît jamais dans la liste des processus.
avec_jeton() {
  local jeton=$1
  shift
  printf 'header = "Authorization: Bearer %s"\n' "$jeton" | curl -s -K - "$@"
}

# avec_mdp CURL… : curl avec le mot de passe de serveur-http, comme un navigateur déjà connecté (voir verifier-v0.5.sh).
avec_mdp() {
  printf 'user = "piotr:%s"\n' "$(cat "$coffre"/serveur_http_password)" | curl -s -K - "$@"
}

# ---------- La config ----------
grep -qE '^\s*request_header @mot_de_passe_navigateur -Authorization' caddy/Caddyfile
verifier "Caddyfile : seul le mot de passe « Basic » est retiré devant Grafana" $?
! grep -qE '^\s*request_header -Authorization' caddy/Caddyfile
verifier "Caddyfile : plus aucune ligne qui retire tous les en-têtes Authorization" $?
docker compose exec -T caddy grep -q mot_de_passe_navigateur /etc/caddy/Caddyfile
verifier "Le conteneur Caddy lit le nouveau Caddyfile (recréé après la modification)" $?
docker compose exec -T caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null 2>&1
verifier "Caddyfile valide (caddy validate)" $?

# ---------- Le jeton de vigie ----------
code=$(curl -s -o /dev/null -w '%{http_code}' "$requete")
[ "$code" = "401" ]
verifier "Sans jeton, Grafana refuse (reçu : $code)" $?
code=$(avec_jeton "faux-jeton" -o /dev/null -w '%{http_code}' "$requete")
[ "$code" = "401" ]
verifier "Avec un faux jeton, Grafana refuse (reçu : $code)" $?
jeton=$(cat "$coffre"/grafana_vigie_jeton 2>/dev/null)
reponse=$(avec_jeton "$jeton" -w '\n%{http_code}' "$requete")
unset jeton
# ${reponse##*$'\n'} : la dernière ligne, le code HTTP ajouté par -w.
grep -q '"status":"success"' <<<"$reponse" && [ "${reponse##*$'\n'}" = "200" ]
verifier "Avec le jeton de vigie, Prometheus répond à travers Caddy et Grafana" $?

# ---------- Le navigateur (le cas de verifier-v0.5.sh, sans effacer le volume de Grafana) ----------
cookies=$(mktemp)
trap 'rm -f "$cookies"' EXIT
printf '{"user":"admin","password":"%s"}' "$(cat "$coffre"/grafana_admin_password)" |
  curl -s -c "$cookies" -o /dev/null -H 'Content-Type: application/json' -d @- "$proxy/grafana/login"
code=$(avec_mdp -b "$cookies" -o /dev/null -w '%{http_code}' "$proxy/grafana/api/user")
[ "$code" = "200" ]
verifier "Navigateur : connecté à Grafana, même avec le mot de passe de serveur-http en plus (reçu : $code)" $?

echo
if [ "$echecs" = 0 ]; then echo "Tous les tests sont passés."; else echo "$echecs échec(s)."; fi
exit "$echecs"
