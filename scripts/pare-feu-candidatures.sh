#!/usr/bin/env bash
# Le pare-feu de la sortie Internet de l'app Candidatures (V1.3). L'app ouvre des pages trouvées sur le web :
# son code refuse déjà toute adresse privée (internal/pistes, au moment de chaque connexion). Ce script ajoute
# une seconde barrière, dans le réseau lui-même : depuis son réseau de sortie (10.213.42.0/24), aucun paquet
# vers le réseau local (la box, le PC sur le Wi-Fi), les adresses privées ou Tailscale. Internet reste ouvert.
# Les règles vont dans la chaîne DOCKER-USER, celle que Docker réserve à l'utilisateur, DANS l'espace réseau
# de Docker rootless (là où passent les paquets des conteneurs), en tête, avant celles de Docker.
# Utilisé par : systemd/candidatures-pare-feu.service, à chaque démarrage de Docker (l'espace réseau est
# recréé, ses règles perdues). À la main : bash scripts/pare-feu-candidatures.sh [--retirer]
# Rejouable : une règle déjà là n'est pas ajoutée deux fois.
set -euo pipefail

SOURCE=10.213.42.0/24 # le réseau sortie-candidatures de compose.yaml
INTERDITS=(10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 169.254.0.0/16)

# Le processus de rootlesskit qui porte l'espace réseau de Docker. Au démarrage, on l'attend (30 s au plus).
fichier="${XDG_RUNTIME_DIR:?}/dockerd-rootless/child_pid"
for _ in $(seq 60); do [ -s "$fichier" ] && break; sleep 0.5; done
pid=$(cat "$fichier")
# nsenter : entrer dans les espaces de noms de ce processus (utilisateurs, réseau, montages). Dedans, on est
# « root », mais seulement pour cet espace réseau-là : rien ne change sur le PC lui-même.
dans() { nsenter -U --preserve-credentials -n -m -t "$pid" "$@"; }
# La chaîne DOCKER-USER, créée par Docker à son démarrage : on l'attend (30 s au plus), et sinon on dit
# pourquoi (le message de nsenter ou d'iptables), au lieu de s'arrêter en silence.
for _ in $(seq 60); do
  if erreur=$(dans iptables -S DOCKER-USER 2>&1 >/dev/null); then break; fi
  sleep 0.5
done
if [ -n "${erreur:-}" ] && ! dans iptables -S DOCKER-USER >/dev/null 2>&1; then
  echo "pare-feu : impossible de lire la chaîne DOCKER-USER (processus $pid) : $erreur" >&2
  exit 1
fi

for cible in "${INTERDITS[@]}"; do
  regle=(DOCKER-USER -s "$SOURCE" -d "$cible" -j DROP)
  if [ "${1:-}" = "--retirer" ]; then
    while dans iptables -C "${regle[@]}" 2>/dev/null; do dans iptables -D "${regle[@]}"; done
  elif ! dans iptables -C "${regle[@]}" 2>/dev/null; then
    dans iptables -I "${regle[@]}"
  fi
done
dans iptables -S DOCKER-USER | grep -- "-s $SOURCE" || echo "(aucune règle pour $SOURCE)"
