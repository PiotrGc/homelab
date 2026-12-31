#!/usr/bin/env bash
# V1.5 : démarre le homelab avec les secrets du coffre, après un redémarrage du PC (D17) ou un changement de
# secret. Je tape le mot de passe du coffre ; les secrets sont déposés en mémoire (tmpfs) dans
# $XDG_RUNTIME_DIR/coffre/, d'où Compose les monte dans les conteneurs.
#   export COFFRE_FICHIER=~/code/homelab/secrets/coffre.chiffre   # une fois, dans ~/.zshrc par exemple
#   bash scripts/demarrer.sh
# Au boot, Docker relance seul les services sans secret (ntfy aussi jusqu'à la V1.10 : plus depuis la V1.11) ;
# ceux qui lisent un secret restent arrêtés (« no such file or directory ») jusqu'à ce script.
set -euo pipefail
cd "$(dirname "$0")/.."

command -v coffre >/dev/null || { echo "coffre n'est pas installé (voir ~/code/coffre/README.md, « Installer »)." >&2; exit 1; }
[ -n "${COFFRE_FICHIER:-}" ] || { echo "COFFRE_FICHIER n'est pas posée : export COFFRE_FICHIER=$PWD/secrets/coffre.chiffre" >&2; exit 1; }

# V1.37 : Alertmanager tourne déjà ? Alors les alertes partaient : rien à redire à Sonde à la fin.
alertes_en_marche=$(docker ps -q --filter name=homelab-alertmanager-1)

# Pas de « coffre verrouiller » avant : essai V1.5, Docker ne crée jamais de dossier vide à la place d'un secret
# absent (Compose monte les secrets en « --mount », qui refuse un chemin absent), et deverrouiller remplace les
# fichiers déjà là.
# Entre deverrouiller et la recréation ci-dessous, un conteneur à secret encore en marche lit des zéros :
# quelques secondes, voulu (l'ancienne valeur est effacée). Si deverrouiller échoue, rien n'est recréé.
coffre deverrouiller

# Les services qui montent un secret du coffre, lus dans compose.yaml (aucune liste à tenir à jour ici).
mapfile -t a_secret < <(docker compose config --format json \
  | python3 -I -c 'import json,sys; print("\n".join(sorted(n for n, s in json.load(sys.stdin)["services"].items() if s.get("secrets"))))')
[ ${#a_secret[@]} -gt 0 ] || { echo "Aucun service à secret trouvé dans compose.yaml : rien n'est lancé." >&2; exit 1; }

# V1.21 : sans aucune liste, Racine refuse de démarrer, et un PC branché dessus n'aurait plus d'Internet. Une liste
# d'attente d'un domaine qui n'existe pas la laisse répondre ; l'alerte ListeRacineAbsente réclame la vraie.
liste="$HOME/.local/share/homelab/racine/refuses.txt"
if [ ! -s "$liste" ]; then
  mkdir -p "${liste%/*}"
  echo "liste-absente.invalid" >"$liste"
  echo "Racine n'a pas sa liste de blocage : bash ~/code/racine/scripts/mettre-a-jour-liste.sh ${liste%/*}"
fi

# V1.29 : pareil pour les exceptions (scripts/autoriser.sh). Vide, le fichier suffit ; absent, Racine refuse de démarrer.
if [ ! -e "${liste%/*}/exceptions.txt" ]; then
  : >"${liste%/*}/exceptions.txt"
  chmod 644 "${liste%/*}/exceptions.txt" # lu par « nobody » dans le conteneur
fi

# --force-recreate, et pas un simple « up -d » ou « restart » (essais V1.5) :
#  - deverrouiller pose chaque secret sous un nouveau fichier et écrase l'ancien de zéros : un conteneur en
#    marche garde l'ancien fichier monté, et y lit des zéros ; « up -d » ne le voit pas (rien n'a changé
#    dans compose.yaml) ;
#  - « restart » remonte le chemin enregistré à la création du conteneur : après la migration (V1.5), ce
#    serait encore ./secrets/… ; seul un conteneur recréé prend le chemin du coffre.
# Deux lignes, pas un « && » : sous set -e, l'échec d'une commande au milieu d'une chaîne « && » n'arrête
# pas le script, qui annoncerait « démarré » alors que les conteneurs lisent des zéros (relecture V1.5).
docker compose up -d --force-recreate "${a_secret[@]}"
docker compose up -d
echo "Homelab démarré. Services à secret recréés : ${a_secret[*]}."

# V1.10 : le jeton de vigie. S'il manque, ou si Grafana le refuse (volume recréé, par exemple après restaurer.sh),
# scripts/creer-jeton-vigie.sh recrée le compte de service et son jeton (il redemande le mot de passe du coffre).
# Grafana met quelques secondes à démarrer : on attend sa page de santé, 60 s au plus.
for _ in $(seq 60); do
  [ "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8000/grafana/api/health)" = 200 ] && break
  sleep 1
done
jeton_vigie="$XDG_RUNTIME_DIR/coffre/grafana_vigie_jeton"
code=absent
if [ -s "$jeton_vigie" ]; then
  # curl -K - : le jeton passe par l'entrée standard, jamais dans la liste des processus. || true : sous set -e, un
  # Grafana injoignable ne doit pas arrêter le script ici.
  code=$(printf 'header = "Authorization: Bearer %s"\n' "$(cat "$jeton_vigie")" |
    curl -s -K - -o /dev/null -w '%{http_code}' 'http://127.0.0.1:8000/grafana/api/datasources/proxy/uid/prometheus/api/v1/query?query=up') || true
fi
if [ "$code" != "200" ]; then
  echo "Jeton de vigie $code ou refusé par Grafana : je le recrée."
  bash scripts/creer-jeton-vigie.sh || echo "Jeton de vigie non recréé : relancer bash scripts/creer-jeton-vigie.sh" >&2
fi

# V1.37 : ce que le Gardien a dit avant ce script (un fichier changé PC éteint, par exemple) n'a pu alerter personne.
# Prometheus doit avoir lu Sonde avant, sinon il ne voit pas son compteur monter : 40 s de marche suffisent.
if [ -z "$alertes_en_marche" ]; then
  for _ in $(seq 40); do
    depart=$(date -d "$(docker inspect -f '{{.State.StartedAt}}' homelab-sonde-1)" +%s) || break
    [ $(($(date +%s) - depart)) -ge 40 ] && break
    sleep 1
  done
  python3 -I scripts/renvoyer-gardien.py || echo "Gardien : changements d'avant « lab » non redonnés à Sonde." >&2
fi
