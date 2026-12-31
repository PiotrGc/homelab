#!/usr/bin/env bash
# V1.28 : essaie Grenier, mon outil de sauvegarde, sur la dernière sauvegarde de scripts/sauvegarder.sh : il la range dans
# son dépôt chiffré, relit tout le dépôt, la restaure à côté et compare les deux.
#   bash scripts/essai-grenier.sh
# Utilisé par : moi, à la main, après sauvegarder.sh (section 4 du README). C'est un ESSAI : backups/ et
# copier-dehors.sh restent mes seules vraies sauvegardes, et rien n'y est modifié.
# - Le mot de passe du dépôt est demandé une fois, puis donné à Grenier par l'entrée standard : jamais en argument, ni
#   sur le disque.
# - La copie restaurée contient les mêmes secrets que la sauvegarde : fermée aux autres comptes, et effacée à la fin.
# - Le dépôt reste, pour voir ce que coûte la sauvegarde suivante. Pour l'effacer : supprimer son dossier.
# - Il faut Grenier v0.8.0 ou plus récent (V1.34 : --nom, et le ménage à blanc).
set -euo pipefail
cd "$(dirname "$0")/.."
grenier=${GRENIER:-$HOME/code/grenier/target/release/grenier}
depot=${GRENIER_DEPOT:-$HOME/.local/share/homelab/grenier}
[ -x "$grenier" ] || {
  echo "Pas de programme $grenier : cd ~/code/grenier && bash scripts/conteneur.sh cargo build --release --locked" >&2
  exit 1
}

# La dernière sauvegarde terminée (SHA256SUMS est écrit à la fin), pas déjà abîmée. Les noms se trient par date.
source=""
for d in backups/*/; do [ -s "$d/SHA256SUMS" ] && source=$PWD/${d%/}; done
[ -n "$source" ] || { echo "Aucune sauvegarde complète : lance scripts/sauvegarder.sh." >&2; exit 1; }
(cd "$source" && sha256sum --check --quiet SHA256SUMS)

umask 077
# Un nom qui commence par un point : copier-dehors.sh et la boucle du dessus ne le prennent jamais pour une sauvegarde.
retour=$(mktemp -d "$PWD/backups/.essai-grenier.XXXXXX")
trap 'rm -rf "$retour"' EXIT

read -rsp "Mot de passe du dépôt de Grenier (12 caractères au moins) : " mot
echo
# printf est une commande interne de bash : le mot de passe n'apparaît pas dans la liste des processus.
lancer() { printf '%s\n' "$mot" | "$grenier" --mot-de-passe-stdin "$@"; }

if [ ! -e "$depot/config" ]; then
  read -rsp "Nouveau dépôt $depot. Le même mot de passe, encore une fois : " encore
  echo
  mkdir -p "$(dirname "$depot")"
  printf '%s\n' "$mot" "$encore" | "$grenier" --mot-de-passe-stdin creer "$depot"
fi

echo "Grenier travaille sur $source (le mot de passe lui est donné tout seul)."
# Un même nom pour toutes : chaque sauvegarde a son dossier daté, et le ménage les compterait sinon une par une.
lancer sauvegarder "$depot" "$source" --nom homelab
lancer verifier "$depot"
lancer restaurer "$depot" derniere "$retour/copie"
diff -r "$source" "$retour/copie" || { echo "La copie restaurée est DIFFÉRENTE de la sauvegarde." >&2; exit 1; }
# À blanc : montre ce qui serait en trop en gardant les 7 dernières. N'efface rien sans --effacer.
lancer menage "$depot" 7

echo "Essai réussi en $SECONDS s : la copie restaurée est identique. Sauvegarde : $(du -sh "$source" | cut -f1) ; dépôt entier : $(du -sh "$depot" | cut -f1)."
