#!/usr/bin/env bash
# Tests de passage de la V0.3 : Compose lance les deux apps, durcies et sur 127.0.0.1, et les données de
# kv-go survivent à un « down » puis « up ».
# À lancer sous Arch, sans sudo, après « docker compose up -d » : bash scripts/verifier-v0.3.sh
# Attention : il arrête puis relance les services (down sans -v : le volume est gardé).
# Pas testé ici : le redémarrage d'Arch. Relancer ce script avec « --sans-relance » juste après.
set -u
cd "$(dirname "$0")/.." || exit 1
# V1.6 : les mots de passe sont lus dans le coffre déverrouillé (scripts/demarrer.sh), plus dans secrets/,
# qui ne garde que le coffre chiffré.
coffre="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/coffre"

cle=homelab:test-v0.3 # une clé à part, effacée à la fin, pour ne pas toucher aux vraies données
echecs=0

# verifier NOM CODE : affiche le résultat d'un test (CODE = le $? du test, 0 = réussi) et compte les échecs.
# Attention : aucun $(…) dans les arguments, il remettrait $? à 0 avant qu'on le lise.
verifier() {
  if [ "$2" = "0" ]; then echo "OK     $1"; else echo "ÉCHEC  $1"; echecs=$((echecs + 1)); fi
}

# attendre : jusqu'à 10 s, que kv-go réponde PONG et que serveur-http réponde en HTTP.
attendre() {
  for _ in $(seq 100); do
    [ "$(valkey-cli -p 6380 PING 2>/dev/null)" = "PONG" ] \
      && curl -s -o /dev/null http://127.0.0.1:8080/ && return 0
    sleep 0.1
  done
  return 1
}

# 1. Les deux services répondent.
attendre
verifier "serveur-http et kv-go répondent" $?

# 2. Le durcissement est appliqué aux conteneurs qui tournent, pas seulement écrit dans compose.yaml.
for service in serveur-http kv-go; do
  id=$(docker compose ps -q "$service")
  etat=$(docker inspect --format \
    '{{.Config.User}} {{.HostConfig.ReadonlyRootfs}} {{.HostConfig.CapDrop}} {{.HostConfig.SecurityOpt}} {{.HostConfig.RestartPolicy.Name}} {{gt .HostConfig.Memory 0}}' \
    "$id" 2>/dev/null)
  [ "$etat" = "65534:65534 true [ALL] [no-new-privileges:true] unless-stopped true" ]
  verifier "$service : nobody, lecture seule, sans capacité, limite de mémoire, restart (trouvé : $etat)" $?
done

# 3. Ni conteneur privilégié, ni socket Docker monté, ni réseau de l'hôte. Le code de retour de « config » est
#    vérifié à part : s'il échouait, grep ne trouverait rien et le test passerait pour une mauvaise raison.
config=$(docker compose config 2>/dev/null)
[ $? = 0 ] && ! grep -qE 'privileged|docker\.sock|network_mode: host|pid: host' <<<"$config"
verifier "docker compose config : ni privileged, ni socket Docker, ni réseau de l'hôte" $?

# 4. Tous les ports ouverts par Docker (rootlesskit, en rootless) sont sur 127.0.0.1, et il y en a bien deux.
ports=$(ss -tlnpH | grep rootlesskit | awk '{print $4}' | sort | xargs)
[ "$ports" = "127.0.0.1:6380 127.0.0.1:8080" ]
verifier "ports de Docker sur 127.0.0.1 seulement (trouvés : $ports)" $?

# 5. Le mot de passe du coffre est exigé, et il marche. « -K - » : curl lit le mot de passe sur son entrée,
#    il n'apparaît donc pas dans la liste des processus (ps).
code=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/)
[ "$code" = "401" ]
verifier "serveur-http sans mot de passe : 401 (reçu : $code)" $?
code=$(printf 'user = "piotr:%s"\n' "$(cat "$coffre"/serveur_http_password)" \
  | curl -s -K - -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/)
[ "$code" = "200" ]
verifier "serveur-http avec le mot de passe du coffre : 200 (reçu : $code)" $?

# 6. Les données de kv-go survivent à la suppression des conteneurs (journal AOF dans le volume).
if [ "${1:-}" != "--sans-relance" ]; then
  valkey-cli -p 6380 SET "$cle" 1 >/dev/null
  docker compose down >/dev/null 2>&1 && docker compose up -d >/dev/null 2>&1 && attendre
  valeur=$(valkey-cli -p 6380 GET "$cle" 2>/dev/null)
  valkey-cli -p 6380 DEL "$cle" >/dev/null 2>&1
  [ "$valeur" = "1" ]
  verifier "kv-go : SET, down, up, GET renvoie 1 (trouvé : $valeur)" $?
fi

# 7. Les secrets sont ignorés par Git, et aucun n'est déjà suivi.
git check-ignore -q .env && git check-ignore -q secrets/serveur_http_password \
  && [ -z "$(git ls-files .env secrets)" ]
verifier "aucun secret suivi par Git" $?

echo
echo "$echecs échec(s)."
exit "$echecs"
