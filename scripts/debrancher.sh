#!/usr/bin/env bash
# V1.21 : rend au PC son DNS d'avant Racine : celui de la box, par NetworkManager puis Tailscale.
# À lancer si les sites ne s'ouvrent plus, ou pour ne plus utiliser Racine. Marche sans Internet, même si Docker est arrêté,
# et peut être relancé sans risque.
#   bash scripts/debrancher.sh             demande le mot de passe sudo
#   bash scripts/debrancher.sh --a-blanc   affiche les commandes, sans rien changer
# Le code de sortie est 0 si le PC trouve de nouveau les adresses.
# Pas de « set -e » : si une étape rate, les suivantes sont encore plus utiles.
set -u
cd "$(dirname "$0")/.." || exit 1
if [ $# -gt 1 ] || { [ $# = 1 ] && [ "$1" != "--a-blanc" ]; }; then
  echo "Usage : bash scripts/debrancher.sh [--a-blanc]" >&2
  exit 2
fi
a_blanc=${1:-}

# faire COMMANDE… : l'affiche, puis la lance, sauf à blanc.
faire() {
  echo "+ $*"
  [ -n "$a_blanc" ] || "$@"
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

faire sudo rm -f /etc/systemd/resolved.conf.d/racine.conf
# Ses deux « sockets » aussi : actifs, ils relanceraient systemd-resolved à la première recherche de nom.
faire sudo systemctl disable --now systemd-resolved.service systemd-resolved-varlink.socket systemd-resolved-monitor.socket
# Le lien vers systemd-resolved. NetworkManager ne réécrit ce fichier que s'il n'est pas un lien.
if [ -n "$a_blanc" ] || [ -L /etc/resolv.conf ]; then faire sudo rm -f /etc/resolv.conf; fi
# systemd refuse de relancer un service plus de 5 fois en 10 s : après plusieurs essais rapprochés, NetworkManager resterait
# arrêté (vu dans le bac à sable). On remet son compteur à zéro.
faire sudo systemctl reset-failed NetworkManager tailscaled
# NetworkManager d'abord : il écrit le DNS de la box. Tailscale ensuite : il le lit, puis prend la place, comme avant.
faire sudo systemctl restart NetworkManager
[ -n "$a_blanc" ] || attendre 15 grep -q '^nameserver' /etc/resolv.conf || echo "NetworkManager n'a pas écrit /etc/resolv.conf." >&2
faire sudo systemctl restart tailscaled

if [ -n "$a_blanc" ]; then
  echo "+ docker compose restart candidatures ntfy"
  echo "À blanc : rien n'a été changé."
  exit 0
fi

code=0
if ! attendre 20 getent ahostsv4 example.org; then
  # Dernier recours : la box, écrite à la main. Les noms du tailnet attendront le prochain démarrage de tailscaled.
  box=$(ip -4 route show default | awk '{print $3; exit}')
  echo "Toujours pas de DNS : j'écris celui de la box (${box:-introuvable}) à la main." >&2
  [ -z "$box" ] || echo "nameserver $box" | sudo tee /etc/resolv.conf >/dev/null
  attendre 10 getent ahostsv4 example.org || code=1
fi
# Ces deux-là sortent sur Internet, et gardent le DNS lu à leur démarrage.
docker compose restart candidatures ntfy || echo "Conteneurs non relancés : bash scripts/demarrer.sh" >&2

if [ "$code" = 0 ]; then
  echo "Débranché : le PC utilise de nouveau le DNS de la box."
else
  echo "Aucune adresse trouvée. Vérifier d'abord la connexion : ping 1.1.1.1. Puis redémarrer le PC." >&2
fi
exit "$code"
