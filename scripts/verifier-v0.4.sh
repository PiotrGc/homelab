#!/usr/bin/env bash
# Tests de passage de la V0.4 : Caddy est la seule porte d'entrée HTTP, sur 127.0.0.1:8000, et serveur-http
# n'a plus de port publié ni d'accès à Internet. Les fonctions de serveur-http (mot de passe, Range, gzip)
# passent le proxy.
# À lancer sous Arch, sans sudo, après « docker compose up -d » : bash scripts/verifier-v0.4.sh
# Attention : il arrête puis relance serveur-http (test du 502).
set -u
cd "$(dirname "$0")/.." || exit 1
# V1.6 : les mots de passe sont lus dans le coffre déverrouillé (scripts/demarrer.sh), plus dans secrets/,
# qui ne garde que le coffre chiffré.
coffre="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/coffre"

proxy=http://127.0.0.1:8000
echecs=0

# verifier NOM CODE : affiche le résultat d'un test (CODE = le $? du test, 0 = réussi) et compte les échecs.
# Attention : aucun $(…) dans les arguments, il remettrait $? à 0 avant qu'on le lise.
verifier() {
  if [ "$2" = "0" ]; then echo "OK     $1"; else echo "ÉCHEC  $1"; echecs=$((echecs + 1)); fi
}

# avec_mdp ARGS… : curl avec le mot de passe du coffre. « -K - » : curl le lit sur son entrée, il
# n'apparaît donc pas dans la liste des processus (ps).
avec_mdp() {
  printf 'user = "piotr:%s"\n' "$(cat "$coffre"/serveur_http_password)" | curl -s -K - "$@"
}

# attendre : jusqu'à 10 s, que Caddy relaie une réponse de serveur-http (401 sans mot de passe).
attendre() {
  for _ in $(seq 100); do
    [ "$(curl -s -o /dev/null -w '%{http_code}' "$proxy/")" = "401" ] && return 0
    sleep 0.1
  done
  return 1
}

# 1. La config de Caddy est valide, et Caddy relaie vers serveur-http.
docker compose exec -T caddy caddy validate --config /etc/caddy/Caddyfile >/dev/null 2>&1
verifier "Caddyfile valide (caddy validate)" $?
attendre
verifier "Caddy relaie vers serveur-http sur $proxy" $?

# 2. Le durcissement est appliqué aux conteneurs qui tournent, pas seulement écrit dans compose.yaml.
for service in caddy serveur-http kv-go; do
  id=$(docker compose ps -q "$service")
  etat=$(docker inspect --format \
    '{{.Config.User}} {{.HostConfig.ReadonlyRootfs}} {{.HostConfig.CapDrop}} {{.HostConfig.SecurityOpt}} {{.HostConfig.RestartPolicy.Name}} {{gt .HostConfig.Memory 0}}' \
    "$id" 2>/dev/null)
  [ "$etat" = "65534:65534 true [ALL] [no-new-privileges:true] unless-stopped true" ]
  verifier "$service : nobody, lecture seule, sans capacité, limite de mémoire, restart (trouvé : $etat)" $?
done
# Caddy ne garde que NET_BIND_SERVICE (sans elle, le noyau refuse de lancer son binaire), les autres rien.
ajout=$(docker inspect --format '{{.HostConfig.CapAdd}}' "$(docker compose ps -q caddy)" 2>/dev/null)
[ "$ajout" = "[NET_BIND_SERVICE]" ] || [ "$ajout" = "[CAP_NET_BIND_SERVICE]" ]
verifier "caddy : seule capacité ajoutée NET_BIND_SERVICE (trouvé : $ajout)" $?

# 3. Ni conteneur privilégié, ni socket Docker monté, ni réseau de l'hôte. Le code de retour de « config » est
#    vérifié à part : s'il échouait, grep ne trouverait rien et le test passerait pour une mauvaise raison.
config=$(docker compose config 2>/dev/null)
[ $? = 0 ] && ! grep -qE 'privileged|docker\.sock|network_mode: host|pid: host' <<<"$config"
verifier "docker compose config : ni privileged, ni socket Docker, ni réseau de l'hôte" $?

# 4. Les ports de Docker : Caddy (8000) et kv-go (6380), sur 127.0.0.1. Le 8080 de serveur-http a disparu.
ports=$(ss -tlnpH | grep rootlesskit | awk '{print $4}' | sort | xargs)
[ "$ports" = "127.0.0.1:6380 127.0.0.1:8000" ]
verifier "ports de Docker : 127.0.0.1:6380 et 127.0.0.1:8000 seulement (trouvés : $ports)" $?
curl -s -o /dev/null --max-time 2 http://127.0.0.1:8080/
[ $? = 7 ] # 7 : connexion refusée
verifier "serveur-http n'est plus joignable en direct sur 127.0.0.1:8080" $?

# 5. serveur-http n'est que sur « back » (et, depuis la V1.1, sur « metrics-http », testé par verifier-v1.1.sh),
#    et « back » n'a aucune sortie (internal).
reseaux=$(docker inspect --format '{{range $nom, $_ := .NetworkSettings.Networks}}{{$nom}} {{end}}' \
  "$(docker compose ps -q serveur-http)" 2>/dev/null | xargs)
interne=$(docker network inspect --format '{{.Internal}}' homelab_back 2>/dev/null)
[ "$reseaux" = "homelab_back homelab_metrics-http" ] && [ "$interne" = "true" ]
verifier "serveur-http sur homelab_back (et metrics-http) seulement, back interne (trouvé : $reseaux, internal=$interne)" $?

# 6. L'API d'admin de Caddy n'est pas publiée.
curl -s -o /dev/null --max-time 2 http://127.0.0.1:2019/config/
[ $? = 7 ]
verifier "API d'admin de Caddy injoignable depuis le PC (127.0.0.1:2019)" $?

# 7. Le mot de passe passe le proxy.
code=$(curl -s -o /dev/null -w '%{http_code}' "$proxy/")
[ "$code" = "401" ]
verifier "sans mot de passe : 401 (reçu : $code)" $?
code=$(avec_mdp -o /dev/null -w '%{http_code}' "$proxy/")
[ "$code" = "200" ]
verifier "avec le mot de passe du coffre : 200 (reçu : $code)" $?

# 8. gzip passe le proxy : la liste du dossier (du HTML) revient compressée si on la demande.
encodage=$(avec_mdp -o /dev/null -D - -H 'Accept-Encoding: gzip' "$proxy/" | tr -d '\r' \
  | awk -F': ' 'tolower($1) == "content-encoding" {print $2}')
[ "$encodage" = "gzip" ]
verifier "gzip : Content-Encoding gzip à travers Caddy (trouvé : ${encodage:-aucun})" $?

# 9. Range passe le proxy : il faut un fichier de plus de 1 Ko au nom simple (lettres, chiffres, . _ -) à la
#    racine du dossier partagé, pour ne pas avoir à encoder son nom dans l'URL.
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

# 10. serveur-http arrêté : Caddy répond 502 tout de suite, sans rester bloqué. Puis on le relance.
docker compose stop serveur-http >/dev/null 2>&1
debut=$(date +%s%N)
code=$(curl -s -o /dev/null --max-time 10 -w '%{http_code}' "$proxy/")
duree=$(( ($(date +%s%N) - debut) / 1000000 ))
docker compose start serveur-http >/dev/null 2>&1
[ "$code" = "502" ] && [ "$duree" -lt 3000 ]
verifier "serveur-http arrêté : 502 en moins de 3 s (reçu : $code en $duree ms)" $?
attendre
verifier "serveur-http relancé : Caddy relaie de nouveau" $?

# 11. Les logs d'accès de Caddy sont en JSON.
docker compose logs --no-log-prefix caddy 2>/dev/null | grep -q '"logger":"http.log.access'
verifier "logs d'accès de Caddy en JSON (docker compose logs caddy)" $?

# 12. Les secrets sont ignorés par Git, et aucun n'est déjà suivi.
git check-ignore -q .env && git check-ignore -q secrets/serveur_http_password \
  && [ -z "$(git ls-files .env secrets)" ]
verifier "aucun secret suivi par Git" $?

echo
echo "$echecs échec(s)."
exit "$echecs"
