#!/usr/bin/env bash
# Tests de passage de la V1.8 : l'app Candidatures v1.4.0 et sa clé de La bonne alternance, dans le coffre.
#   - l'app tourne dans la version de compose.yaml (v1.4.0 en V1.8), épinglée par digest, avec -lba-cle ;
#   - la clé est dans le coffre déverrouillé (644, lisible par nobody), et plus nulle part en clair ;
#   - l'app joint l'API de La bonne alternance par sa sortie (443).
# À lancer sous Arch, sans sudo, après scripts/demarrer.sh : bash scripts/verifier-v1.8.sh
set -u
cd "$(dirname "$0")/.." || exit 1
echecs=0

verifier() {
  if [ "$2" = "0" ]; then echo "OK     $1"; else echo "ÉCHEC  $1"; echecs=$((echecs + 1)); fi
}

conteneur=$(docker compose ps -q candidatures 2>/dev/null)
image=$(docker inspect --format '{{.Config.Image}}' "$conteneur" 2>/dev/null)
# V1.13 : la version attendue est celle de compose.yaml, pour que ce test survive aux mises à jour de l'app.
attendue=$(sed -n 's/^ *image: \(ghcr\.io\/piotrgc\/candidatures:.*\)$/\1/p' compose.yaml)
[ "$image" = "$attendue" ] && [[ $image == *@sha256:* ]]
verifier "candidatures tourne dans la version de compose.yaml, épinglée par digest (trouvé : ${image:-pas lancé})" $?
docker inspect --format '{{join .Args " "}}' "$conteneur" 2>/dev/null | grep -q -- '-lba-cle /run/secrets/lba_cle'
verifier "l'app reçoit -lba-cle /run/secrets/lba_cle" $?

coffre="${XDG_RUNTIME_DIR:-/absent}/coffre"
[ "$(stat -c '%a' "$coffre/lba_cle" 2>/dev/null)" = "644" ] && [ -s "$coffre/lba_cle" ]
verifier "la clé est dans le coffre déverrouillé, lisible par nobody (644)" $?
# -f : git lit la clé dans le fichier, elle n'est jamais un argument. Fichier absent ou vide : échec, pas un faux OK.
[ ! -e secrets/lba_cle ] && [ -s "$coffre/lba_cle" ] && ! git grep -q -F -f "$coffre/lba_cle" -- . 2>/dev/null
verifier "la clé n'est plus en clair dans secrets/, ni dans aucun fichier suivi par Git" $?

image_prom=$(docker inspect --format '{{.Config.Image}}' "$(docker compose ps -q prometheus)" 2>/dev/null)
docker run --rm --network "container:$conteneur" --read-only --cap-drop ALL --security-opt no-new-privileges:true \
  --entrypoint sh "$image_prom" -c 'nc -z -w 5 api.apprentissage.beta.gouv.fr 443' >/dev/null 2>&1
verifier "l'app joint l'API de La bonne alternance (443)" $?

echo
echo "$echecs échec(s)."
exit "$echecs"
