#!/usr/bin/env bash
# V1.5 : démarre le homelab avec les secrets du coffre, après un redémarrage du PC (D17) ou un changement de
# secret. Je tape le mot de passe du coffre ; les secrets sont déposés en mémoire (tmpfs) dans
# $XDG_RUNTIME_DIR/coffre/, d'où Compose les monte dans les conteneurs.
#   export COFFRE_FICHIER=~/code/homelab/secrets/coffre.chiffre   # une fois, dans ~/.zshrc par exemple
#   bash scripts/demarrer.sh
# Au boot, Docker relance seul les services sans secret (et ntfy, dont les variables sont gardées par Docker) ;
# ceux qui lisent un secret restent arrêtés (« no such file or directory ») jusqu'à ce script.
set -euo pipefail
cd "$(dirname "$0")/.."

command -v coffre >/dev/null || { echo "coffre n'est pas installé (voir ~/code/coffre/README.md, « Installer »)." >&2; exit 1; }
[ -n "${COFFRE_FICHIER:-}" ] || { echo "COFFRE_FICHIER n'est pas posée : export COFFRE_FICHIER=$PWD/secrets/coffre.chiffre" >&2; exit 1; }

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
