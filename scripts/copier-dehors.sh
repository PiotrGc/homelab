#!/usr/bin/env bash
# Copie une sauvegarde de scripts/sauvegarder.sh hors de ce PC, chiffrée : un seul fichier homelab-<date>.tar.age.
#   bash scripts/copier-dehors.sh /run/media/piotr/CLE                 la dernière sauvegarde
#   bash scripts/copier-dehors.sh /run/media/piotr/CLE backups/<date>  celle-là
# Utilisé par : moi, à la main, après sauvegarder.sh (section 4 du README). Il faut age : sudo pacman -S age.
# - Chiffrée par une phrase de passe qu'age demande lui-même : elle n'est ni dans ce script, ni en argument, ni
#   sur le disque. Ne PAS la garder seulement dans le coffre : le coffre est dans la sauvegarde.
# - La copie est relue depuis la destination et déchiffrée (age redemande la phrase) avant d'être gardée.
# - Rien n'est effacé, ni ici ni là-bas : les vieilles copies sont à supprimer à la main.
set -euo pipefail

usage="Usage : bash scripts/copier-dehors.sh <dossier hors du PC> [backups/<date>]"
[ $# -ge 1 ] && [ $# -le 2 ] || { echo "$usage" >&2; exit 2; }
[ -d "$1" ] || { echo "Pas de dossier $1 : la clé est-elle montée ?" >&2; exit 1; }
# Chemins absolus AVANT de changer de dossier : ils sont donnés depuis là où je suis.
destination=$(cd "$1" && pwd)
source=${2:+$(cd "$2" && pwd)}
cd "$(dirname "$0")/.."
command -v age >/dev/null || { echo "age n'est pas installé : sudo pacman -S age" >&2; exit 1; }

# Sans date donnée : la dernière sauvegarde terminée (SHA256SUMS est écrit à la fin). Les noms se trient par date.
if [ -z "$source" ]; then
  for d in backups/*/; do [ -s "$d/SHA256SUMS" ] && source=$PWD/${d%/}; done
fi
[ -n "$source" ] && [ -s "$source/SHA256SUMS" ] || { echo "Aucune sauvegarde complète : lance scripts/sauvegarder.sh." >&2; exit 1; }

# Les disques physiques sous un dossier, à travers LUKS, LVM et les sous-volumes btrfs. Vide pour un dossier réseau.
disques() {
  local peripherique
  peripherique=$(findmnt -nvo SOURCE -T "$1")
  [ -b "$peripherique" ] || return 0
  lsblk -nrso NAME,TYPE "$peripherique" | awk '$2 == "disk" { print $1 }' | sort -u
}
# Une clé pas montée laisse parfois un dossier vide : la copie irait sur le disque du PC, sans rien dire.
communs=$(comm -12 <(disques "$source") <(disques "$destination"))
[ -z "$communs" ] || { echo "$destination est sur le même disque que la sauvegarde ($communs) : la clé est-elle montée ?" >&2; exit 1; }

nom=$(basename "$source")
fichier="$destination/homelab-$nom.tar.age"
[ ! -e "$fichier" ] || { echo "$fichier existe déjà : rien à faire." >&2; exit 1; }

# 1. Ne pas copier une sauvegarde déjà abîmée.
(cd "$source" && sha256sum --check --quiet SHA256SUMS)

# 2. Le chiffrement. Le nom « .partiel » disparaît à la fin : une copie interrompue ne passe pas pour une bonne.
archiver() { tar -cf - -C "$(dirname "$source")" "$nom"; }
umask 077
partiel="$fichier.partiel"
trap 'rm -f "$partiel"' EXIT
echo "Copie de $nom : choisis la phrase de passe."
empreinte=$(archiver | sha256sum)
archiver | age -p > "$partiel"

# 3. L'essai de restauration : sortir le fichier du cache pour le relire sur la clé, le déchiffrer, comparer.
sync "$partiel"
dd of="$partiel" oflag=nocache conv=notrunc,fdatasync count=0 status=none
echo "Relecture de la copie : redonne la phrase de passe."
relue=$(age -d "$partiel" | sha256sum)
[ "$relue" = "$empreinte" ] || { echo "La copie relue est différente de la sauvegarde : elle est supprimée." >&2; exit 1; }
mv "$partiel" "$fichier"
sync -f "$destination"

echo "Copie vérifiée : $fichier ($(du -h "$fichier" | cut -f1)). Démonter la clé avant de la retirer."
