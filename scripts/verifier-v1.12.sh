#!/usr/bin/env bash
# Tests de passage de la V1.12 : l'app Candidatures v1.7.1 (Go 1.27.5, les failles de Go 1.27.4 corrigées), son API pour vigie toujours en place.
#   - l'app tourne dans la version de compose.yaml (v1.7.1 en V1.12), épinglée par digest, avec -jeton-vigie ;
#   - le jeton est dans le coffre déverrouillé (64 caractères hexadécimaux), et nulle part ailleurs ;
#   - à travers Caddy (127.0.0.1:8001) : 401 sans jeton ou avec un faux, 200 et une liste JSON avec le bon.
# Ne modifie rien. À lancer sous Arch, sans sudo, après scripts/demarrer.sh : bash scripts/verifier-v1.12.sh
set -u
cd "$(dirname "$0")/.." || exit 1
echecs=0
jeton_fichier="$XDG_RUNTIME_DIR/coffre/candidatures_vigie_jeton"
api=http://127.0.0.1:8001/api/relances

# verifier NOM CODE : affiche le résultat d'un test (CODE = le $? du test, 0 = réussi) et compte les échecs.
# Attention : aucun $(…) dans les arguments, il remettrait $? à 0 avant qu'on le lise.
verifier() {
  if [ "$2" = "0" ]; then echo "OK     $1"; else echo "ÉCHEC  $1"; echecs=$((echecs + 1)); fi
}

# avec_jeton JETON CURL… : curl avec « Authorization: Bearer JETON », passé par l'entrée standard (-K -) :
# le jeton n'apparaît jamais dans la liste des processus.
avec_jeton() {
  local jeton=$1
  shift
  printf 'header = "Authorization: Bearer %s"\n' "$jeton" | curl -s -K - "$@"
}

# ---------- La config ----------
# V1.14 : la version attendue est celle de compose.yaml, pour que ce test survive aux mises à jour de l'app.
attendue=$(sed -n 's/^ *image: \(ghcr\.io\/piotrgc\/candidatures:.*\)$/\1/p' compose.yaml)
[[ $attendue =~ :v[0-9.]+@sha256:[0-9a-f]{64}$ ]]
verifier "compose.yaml : l'app épinglée par version et digest" $?
grep -q '"-jeton-vigie", "/run/secrets/candidatures_vigie_jeton"' compose.yaml &&
  grep -q 'lba_cle, candidatures_vigie_jeton]' compose.yaml
verifier "compose.yaml : -jeton-vigie et son secret donnés à l'app" $?

# ---------- Le jeton ----------
grep -qE '^[0-9a-f]{64}$' "$jeton_fichier" 2>/dev/null
verifier "Le jeton est dans le coffre déverrouillé (64 caractères hexadécimaux, coffre generer)" $?
# grep -F -f : cherche le contenu du fichier, sans jamais l'écrire ni le passer en argument. Le fichier doit
# exister : sans lui, « ! grep » réussirait pour une mauvaise raison.
[ -s "$jeton_fichier" ] && ! docker inspect homelab-candidatures-1 | grep -qF -f "$jeton_fichier"
verifier "Le jeton n'apparaît pas dans la config du conteneur (ni variable, ni argument)" $?

# ---------- Le conteneur ----------
[ -n "$attendue" ] && [ "$(docker inspect -f '{{.Config.Image}}' homelab-candidatures-1 2>/dev/null)" = "$attendue" ]
verifier "Le conteneur de l'app tourne dans la version de compose.yaml" $?
[ "$(docker inspect -f '{{.State.Running}}' homelab-candidatures-1 2>/dev/null)" = "true" ]
verifier "Le conteneur de l'app tourne (l'image n'a pas de healthcheck)" $?

# ---------- L'API, à travers Caddy ----------
code=$(curl -s -o /dev/null -w '%{http_code}' "$api")
[ "$code" = "401" ]
verifier "Sans jeton : 401 (reçu : $code)" $?
code=$(avec_jeton "faux-jeton" -o /dev/null -w '%{http_code}' "$api")
[ "$code" = "401" ]
verifier "Avec un faux jeton : 401 (reçu : $code)" $?
jeton=$(cat "$jeton_fichier" 2>/dev/null)
reponse=$(avec_jeton "$jeton" -w '\n%{http_code}' "$api")
unset jeton
# La première ligne est le JSON (une liste) ; la dernière, le code HTTP ajouté par -w.
[ "${reponse##*$'\n'}" = "200" ] && [ "${reponse:0:1}" = "[" ]
verifier "Avec le jeton : 200 et une liste JSON des relances du jour" $?
unset reponse

echo
if [ "$echecs" = 0 ]; then echo "Tous les tests sont passés."; else echo "$echecs échec(s)."; fi
exit "$echecs"
