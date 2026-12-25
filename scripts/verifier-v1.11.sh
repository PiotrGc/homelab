#!/usr/bin/env bash
# Tests de passage de la V1.11 (maintenance) :
#   - Grafana, serveur-http et kv-go tournent dans les versions de compose.yaml, épinglées par digest ;
#   - le jeton d'Alertmanager n'est plus sur le disque : ntfy lit ntfy_env comme un secret à son démarrage, et
#     la config Docker du conteneur (config.v2.json, docker inspect) ne le contient plus ; il marche toujours ;
#   - verifier-v0.5.sh et verifier-v1.1.sh n'effacent le volume de Grafana qu'avec --effacer-grafana.
# Sans argument : le dépôt seul. Après scripts/demarrer.sh : bash scripts/verifier-v1.11.sh --deploye
# Aucun message n'est publié dans ntfy (rien sur le téléphone) : le jeton est essayé sur /v1/account.
set -u
cd "$(dirname "$0")/.." || exit 1
echecs=0

verifier() {
  if [ "$2" = "0" ]; then echo "OK     $1"; else echo "ÉCHEC  $1"; echecs=$((echecs + 1)); fi
}

# Les versions attendues sont celles de compose.yaml (kv-go depuis la V1.15, les autres depuis la V1.20), où le digest est
# exigé : ce test survit aux mises à jour.
epinglee() { sed -n "s|^ *image: \($1:v\{0,1\}[0-9.]*@sha256:[0-9a-f]\{64\}\)\$|\1|p" compose.yaml; }
grafana=$(epinglee grafana/grafana)
http=$(epinglee ghcr.io/piotrgc/serveur-http)
kv=$(epinglee ghcr.io/piotrgc/kv-go)

# ================= Sans déploiement : le dépôt seul =================
echo "--- Sans déploiement"
for paire in grafana="$grafana" serveur-http="$http" kv-go="$kv"; do
  [ -n "${paire#*=}" ]
  verifier "compose.yaml épingle ${paire%%=*} par version et digest (trouvé : ${paire#*=})" $?
done
! grep -q '^ *env_file:' compose.yaml && grep -q 'secrets: \[ntfy_env\]' compose.yaml \
  && grep -q '/coffre/ntfy_env"$' compose.yaml
verifier "ntfy lit ntfy_env comme un secret (plus aucun env_file)" $?
for s in verifier-v0.5.sh verifier-v1.1.sh; do
  # La ligne qui efface doit suivre le test du drapeau, dans le même bloc.
  grep -A2 'if \[ "${1:-}" = "--effacer-grafana" \]; then' "scripts/$s" | grep -q 'docker volume rm homelab_grafana-data'
  verifier "$s n'efface le volume de Grafana qu'avec --effacer-grafana" $?
done
for s in verifier-v0.5.sh verifier-v1.1.sh verifier-v1.11.sh; do bash -n "scripts/$s"; verifier "scripts/$s : syntaxe bash valide" $?; done

if [ "${1:-}" != "--deploye" ]; then
  echo
  echo "$echecs échec(s). (Après le déploiement : bash scripts/verifier-v1.11.sh --deploye)"
  exit "$echecs"
fi

# ================= Après déploiement =================
echo "--- Après déploiement"
for paire in grafana="$grafana" serveur-http="$http" kv-go="$kv"; do
  image=$(docker inspect --format '{{.Config.Image}}' "$(docker compose ps -q "${paire%%=*}")" 2>/dev/null)
  [ "$image" = "${paire#*=}" ]
  verifier "${paire%%=*} tourne en ${paire#*=}" $?
done

ntfy=$(docker compose ps -q ntfy)
n=$(docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$ntfy" 2>/dev/null | grep -c NTFY_AUTH)
[ -n "$ntfy" ] && [ "$n" = "0" ]
verifier "la config Docker de ntfy n'a plus aucune variable NTFY_AUTH (trouvé : $n)" $?
config="$(docker info --format '{{.DockerRootDir}}')/containers/$(docker inspect --format '{{.Id}}' "$ntfy" 2>/dev/null)/config.v2.json"
[ -f "$config" ] && ! grep -q 'tk_' "$config"
verifier "aucun jeton ntfy (tk_…) dans $config" $?

# Le jeton d'Alertmanager, lu dans le coffre, est accepté par ntfy ; un faux est refusé. Depuis le réseau de ntfy.
image_prom=$(docker inspect --format '{{.Config.Image}}' "$(docker compose ps -q prometheus)" 2>/dev/null)
compte() {
  docker run --rm -i --network "container:$ntfy" --read-only --cap-drop ALL --security-opt no-new-privileges:true \
    --entrypoint sh "$image_prom" -c 'read -r j; wget -qO- --header "Authorization: Bearer $j" http://10.213.44.2:8080/v1/account' 2>/dev/null
}
compte < "${XDG_RUNTIME_DIR:-/absent}/coffre/ntfy_jeton_alertmanager" | grep -q '"username":"alertmanager"'
verifier "ntfy accepte le jeton d'Alertmanager (/v1/account)" $?
! echo tk_faux00000000000000000000000 | compte | grep -q '"username":"alertmanager"'
verifier "ntfy refuse un faux jeton" $?

echo
echo "$echecs échec(s). Puis les autres vérificateurs (README, section 3), dont verifier-v1.7.sh (le jeton de vigie)."
exit "$echecs"
