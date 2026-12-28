#!/usr/bin/env bash
# V1.29 : débloque un domaine bloqué à tort par Racine, et tous ses sous-domaines. Racine relit le fichier en 10 s environ.
#   bash scripts/autoriser.sh exemple.org [DOSSIER]     (par défaut : le dossier des listes de Racine)
# Utilisé par : moi, à la main (section 11 du README), et scripts/verifier-v1.29.sh.
# Pour rebloquer : effacer la ligne dans exceptions.txt.
# Pourquoi un script et pas « echo >> » : Racine refuse un fichier où plus d'une ligne sur cent est illisible. En marche,
# elle garde l'ancien ; mais au redémarrage du PC, elle ne démarrerait plus, et un PC branché dessus n'aurait plus de DNS.
set -euo pipefail
fichier=${2:-$HOME/.local/share/homelab/racine}/exceptions.txt
nom=${1:-}
nom=${nom,,}
nom=${nom%.}
# Au moins deux morceaux (« com » seul débloquerait la moitié de la liste), 63 caractères au plus par morceau, 253 en tout.
morceau='[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?'
if ! [[ $nom =~ ^($morceau\.)+$morceau$ ]] || [ ${#nom} -gt 253 ]; then
  echo "Usage : bash scripts/autoriser.sh exemple.org   (un nom de domaine, sans https:// ni chemin)" >&2
  exit 2
fi
if grep -qxF -- "$nom" "$fichier" 2>/dev/null; then echo "$nom est déjà autorisé."; exit 0; fi
# Un fichier fini sans retour à la ligne, après une modification à la main : les deux noms n'en feraient qu'un.
if [ -s "$fichier" ] && [ -n "$(tail -c 1 "$fichier")" ]; then echo >>"$fichier"; fi
echo "$nom" >>"$fichier"
chmod 644 "$fichier" # lu par « nobody » dans le conteneur
echo "$nom est autorisé, sous-domaines compris. Racine le prend en compte en 10 s environ."
