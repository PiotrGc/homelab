#!/usr/bin/env bash
# Tests de passage de la V1.5 : les secrets du homelab viennent du coffre (secrets/coffre.chiffre), déposés
# en mémoire dans $XDG_RUNTIME_DIR/coffre/ par « coffre deverrouiller » (scripts/demarrer.sh).
# Deux parties :
#   bash scripts/verifier-v1.5.sh             le dépôt seul, SANS déploiement : ne touche à aucun conteneur ;
#   bash scripts/verifier-v1.5.sh --deploye   en plus, APRÈS migrer-vers-coffre.sh, demarrer.sh et une
#                                             sauvegarde : le tmpfs, les services, et un crash de Grafana
#                                             (il redémarre seul : quelques secondes sans tableaux de bord).
# COMPOSE_FILE (la variable de Compose) choisit un autre compose.yaml : sert à voir les tests échouer.
set -u
cd "$(dirname "$0")/.." || exit 1
echecs=0
fichier=${COMPOSE_FILE:-compose.yaml}

# verifier NOM CODE : affiche le résultat d'un test (CODE = le $? du test, 0 = réussi) et compte les échecs.
# Attention : aucun $(…) dans les arguments, il remettrait $? à 0 avant qu'on le lise.
verifier() {
  if [ "$2" = "0" ]; then echo "OK     $1"; else echo "ÉCHEC  $1"; echecs=$((echecs + 1)); fi
}

# Les fichiers que compose.yaml lit dans le coffre (secrets « file: » et env_file), un chemin par ligne.
# --no-env-resolution : garde le chemin de l'env_file (sinon Compose le remplace par ses variables).
# Python lit le JSON de « docker compose config » ; -I : il n'importe rien du dossier courant.
sources_coffre() {
  docker compose config --no-env-resolution --format json 2>/dev/null | python3 -I -c '
import json, sys
c = json.load(sys.stdin)
for s in c.get("secrets", {}).values(): print(s["file"])
for svc in c["services"].values():
    for e in svc.get("env_file", []): print(e["path"])'
}
# Depuis la V1.8 : lba_cle (La bonne alternance). Depuis la V1.10 : candidatures_vigie_jeton (ajouté ici en V1.14).
attendus="candidatures_password candidatures_vigie_jeton gmail_mot_de_passe grafana_admin_password lba_cle ntfy_env ntfy_jeton_alertmanager serveur_http_password"

# ================= Sans déploiement : le dépôt seul =================
echo "--- Sans déploiement"
for s in demarrer.sh migrer-vers-coffre.sh verifier-v1.5.sh; do
  [ -x "scripts/$s" ] && bash -n "scripts/$s"
  verifier "scripts/$s présent, exécutable, syntaxe bash valide" $?
done
if command -v shellcheck >/dev/null; then
  shellcheck scripts/demarrer.sh scripts/migrer-vers-coffre.sh scripts/verifier-v1.5.sh
  verifier "shellcheck : aucun avertissement" $?
else
  echo "SAUTÉ  shellcheck n'est pas installé"
fi
! grep -nE 'verifier ".*\$\([^(]' scripts/verifier-v1.5.sh
verifier "aucune substitution de commande dans les arguments de verifier (ce script)" $?

# Un XDG_RUNTIME_DIR factice : Compose exige que l'env_file de ntfy existe (vide ici, aucun secret).
faux=$(mktemp -d)
trap 'rm -rf "$faux"' EXIT
mkdir "$faux/coffre" && : > "$faux/coffre/ntfy_env"
XDG_RUNTIME_DIR=$faux docker compose config --quiet
verifier "compose valide avec XDG_RUNTIME_DIR" $?
sortie=$(env -u XDG_RUNTIME_DIR docker compose config --quiet 2>&1)
code=$?
[ "$code" != 0 ] && grep -q 'XDG_RUNTIME_DIR is missing a value: absente, ouvrir une session systemd' <<<"$sortie"
verifier "sans XDG_RUNTIME_DIR, compose refuse avec le message clair" $?

trouves=$(XDG_RUNTIME_DIR=$faux sources_coffre | sort)
noms=$(sed "s|^$faux/coffre/||" <<<"$trouves" | xargs)
! grep -qv "^$faux/coffre/[a-z0-9_]*\$" <<<"$trouves" && [ "$noms" = "$attendus" ]
verifier "les 8 secrets sont lus dans \$XDG_RUNTIME_DIR/coffre/ (trouvé : $noms)" $?
lignes=$(grep -n '\./secrets/' "$fichier" | grep -v 'coffre\.chiffre')
[ -z "$lignes" ]
verifier "plus aucun chemin ./secrets/ dans $fichier (trouvé : ${lignes:-aucun})" $?

git check-ignore -q secrets/coffre.chiffre && [ -z "$(git ls-files secrets)" ]
verifier "secrets/coffre.chiffre est ignoré par Git, et secrets/ n'a aucun fichier suivi" $?
grep -q 'tar -czf "$dossier/config.tar.gz" .env secrets$' scripts/sauvegarder.sh \
  && grep -q 'tar -xzpf "$dossier/config.tar.gz" --skip-old-files' scripts/restaurer.sh
verifier "sauvegarder.sh archive secrets/ (donc coffre.chiffre), restaurer.sh le remet" $?
grep -q 'docker compose config --no-env-resolution' scripts/sauvegarder.sh
verifier "sauvegarder.sh marche coffre verrouillé (config --no-env-resolution)" $?

# ================= Après déploiement =================
if [ "${1:-}" != "--deploye" ]; then
  echo
  echo "$echecs échec(s). (Après le déploiement : bash scripts/verifier-v1.5.sh --deploye)"
  exit "$echecs"
fi
echo "--- Après déploiement"
coffre_dir=${XDG_RUNTIME_DIR:-/run/user/1000}/coffre
droits=$(stat -c '%a %U' "$coffre_dir" 2>/dev/null)
fs=$(stat -f -c '%T' "$coffre_dir" 2>/dev/null)
[ "$droits" = "700 $USER" ] && [ "$fs" = "tmpfs" ]
verifier "$coffre_dir : dossier 700 à moi, sur un tmpfs (trouvé : ${droits:-absent} ${fs})" $?
autres=$(find "$coffre_dir" -mindepth 1 \( ! -type f -o ! -perm 644 \) 2>/dev/null | xargs)
[ -d "$coffre_dir" ] && [ -z "$autres" ]
verifier "que des fichiers en 644 dedans (autre chose : ${autres:-rien})" $?
manquants=""
for n in $attendus; do [ -f "$coffre_dir/$n" ] || manquants="$manquants $n"; done
[ -z "$manquants" ]
verifier "un fichier par secret attendu (manquants :${manquants:- aucun})" $?

tous=$(docker compose config --services 2>/dev/null | sort | xargs)
en_marche=$(docker compose ps --status running --services 2>/dev/null | sort | xargs)
[ -n "$tous" ] && [ "$en_marche" = "$tous" ]
verifier "tous les services tournent (en marche : $en_marche)" $?
# Les conteneurs créés avant la V1.5 montent encore ./secrets/ : seul « up -d --force-recreate » (demarrer.sh)
# les fait passer au coffre. On regarde la source de chaque montage dans /run/secrets/.
vieux=""
for s in alertmanager candidatures grafana ntfy serveur-http; do
  sources=$(docker inspect --format '{{range .Mounts}}{{if eq (printf "%.13s" .Destination) "/run/secrets/"}}{{.Source}} {{end}}{{end}}' "$(docker compose ps -q "$s")" 2>/dev/null)
  [ -n "$sources" ] && ! grep -qv "^$coffre_dir/" <<<"$(xargs -n1 <<<"$sources")" || vieux="$vieux $s"
done
[ -z "$vieux" ]
verifier "les secrets montés viennent tous de $coffre_dir (autres :${vieux:- aucun})" $?

# Un crash, venu de l'intérieur : « docker kill » compte comme un arrêt manuel (essai V1.5, Docker 29), que
# « unless-stopped » ne relance pas. Grafana est la seule image à secret qui a la commande kill.
id=$(docker compose ps -q grafana)
avant=$(docker inspect --format '{{.RestartCount}}' "$id" 2>/dev/null)
docker compose exec -T grafana kill 1 </dev/null 2>/dev/null
etat=""
for _ in $(seq 60); do
  sleep 1
  etat=$(docker inspect --format '{{.State.Running}} {{.RestartCount}}' "$id" 2>/dev/null)
  [ "$etat" = "true $((avant + 1))" ] && break
done
[ "$etat" = "true $((avant + 1))" ]
verifier "Grafana, tué de l'intérieur, redémarre seul (en marche, relances : ${etat:-?}, avant : $avant)" $?
for _ in $(seq 30); do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 http://127.0.0.1:8000/grafana/api/health)
  [ "$code" = 200 ] && break
  sleep 1
done
docker compose exec -T grafana cat /run/secrets/grafana_admin_password 2>/dev/null | cmp -s - "$coffre_dir/grafana_admin_password" \
  && [ "$code" = 200 ]
verifier "Grafana relit son secret (identique à celui du coffre) et répond (code $code)" $?

derniere=$(find -H backups -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort | tail -1)
tar -tzf "$derniere/config.tar.gz" 2>/dev/null | grep -qx 'secrets/coffre.chiffre'
verifier "la dernière sauvegarde ($derniere) contient secrets/coffre.chiffre" $?

echo
echo "$echecs échec(s)."
exit "$echecs"
