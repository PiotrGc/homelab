#!/usr/bin/env bash
# V1.21 : fait passer tout le DNS du PC par Racine (127.0.0.1:5300), avec systemd-resolved.
#   bash scripts/brancher.sh             demande le mot de passe sudo ; prévoir 10 minutes, Internet coupe quelques secondes
#   bash scripts/brancher.sh --a-blanc   fait les contrôles de départ et affiche les commandes, sans rien changer
# Retour en arrière : bash scripts/debrancher.sh. Lancé tout seul si un contrôle échoue, ou avec Ctrl+C.
set -u
cd "$(dirname "$0")/.." || exit 1
if [ $# -gt 1 ] || { [ $# = 1 ] && [ "$1" != "--a-blanc" ]; }; then
  echo "Usage : bash scripts/brancher.sh [--a-blanc]" >&2
  exit 2
fi
a_blanc=${1:-}

# faire COMMANDE… : l'affiche, puis la lance, sauf à blanc. Une commande qui rate annule tout.
faire() {
  echo "+ $*"
  [ -n "$a_blanc" ] || "$@" || annuler "la commande a échoué : $*"
}
# annuler RAISON : remet le DNS d'avant et s'arrête.
annuler() {
  trap - INT TERM
  echo "ÉCHEC  $1. Je remets le DNS d'avant." >&2
  bash scripts/debrancher.sh
  exit 1
}
# attendre SECONDES COMMANDE… : relance la commande chaque seconde, jusqu'à ce qu'elle réussisse ou que le délai passe.
attendre() {
  local fin=$((SECONDS + $1))
  shift
  until "$@" >/dev/null 2>&1; do
    [ "$SECONDS" -ge "$fin" ] && return 1
    sleep 1
  done
}
# refuser RAISON : s'arrête avant d'avoir changé quoi que ce soit.
refuser() {
  echo "$1 Rien n'a été changé." >&2
  exit 1
}

# ---------- Avant de toucher à quoi que ce soit ----------
[ -z "${SUDO_USER:-}" ] || refuser "À lancer sans sudo : le script le demande lui-même, et Docker tourne sous mon compte."
if systemctl is-active --quiet systemd-resolved; then refuser "systemd-resolved tourne déjà : le PC est sans doute déjà branché."; fi
python3 -I scripts/demander.py example.org >/dev/null || refuser "Racine ne répond pas sur 127.0.0.1:5300 (docker compose logs racine)."
# questions : le nombre de questions reçues par Racine depuis son démarrage.
questions() { docker compose exec -T prometheus wget -qO- http://racine:9153/metrics 2>/dev/null | awk '/^racine_questions_total/ {s += $2} END {print s + 0}'; }
[ "$(questions)" -gt 0 ] || refuser "Prometheus ne lit pas Racine : le dernier contrôle serait impossible."

# ---------- Le branchement ----------
trap 'annuler "interrompu"' INT TERM
faire sudo install -D -m 644 systemd/racine-resolved.conf /etc/systemd/resolved.conf.d/racine.conf
faire sudo systemctl enable --now systemd-resolved.service systemd-resolved-varlink.socket systemd-resolved-monitor.socket
# Un chemin absolu exprès : Docker rootless voit /etc à travers une copie, où un lien relatif serait cassé.
faire sudo ln -sfn /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf
# Tous deux voient alors systemd-resolved et lui confient leurs réglages, au lieu d'écrire /etc/resolv.conf.
faire sudo systemctl restart NetworkManager tailscaled
# Un conteneur garde le DNS lu à son démarrage : ces deux-là sortent sur Internet.
faire docker compose restart candidatures ntfy
if [ -n "$a_blanc" ]; then
  echo "À blanc : rien n'a été changé."
  exit 0
fi

# ---------- Est-ce que ça marche ? ----------
attendre 20 getent ahostsv4 example.org || annuler "le PC ne trouve plus les adresses"
# Un nom jamais demandé : ni resolved ni le navigateur ne l'ont en mémoire. Il n'existe pas, seule la question compte.
avant=$(questions)
getent ahostsv4 "essai-$RANDOM$RANDOM.example.org" >/dev/null
[ "$(questions)" -gt "$avant" ] || annuler "le PC trouve les adresses, mais sans passer par Racine"
nom=$(tailscale status --json 2>/dev/null | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))' 2>/dev/null)
if [ -z "$nom" ] || ! attendre 30 getent ahosts "$nom"; then annuler "les noms du tailnet ne marchent plus"; fi
# depuis SERVICE NOM : cherche NOM avec le DNS de ce conteneur (il n'a pas d'outil pour ça, l'image de Prometheus en a).
image_prom=$(docker compose config --images prometheus)
depuis() {
  docker run --rm --network "container:$(docker compose ps -q "$1")" --read-only --cap-drop ALL \
    --security-opt no-new-privileges:true --entrypoint nslookup "$image_prom" "$2"
}
attendre 30 depuis candidatures imap.gmail.com || annuler "l'app Candidatures ne trouve plus Gmail"
attendre 30 depuis ntfy ntfy.sh || annuler "ntfy ne trouve plus ntfy.sh : le téléphone ne sonnerait plus"

trap - INT TERM
echo "Branché : tout le DNS du PC passe par Racine. Retour en arrière : bash scripts/debrancher.sh"
