#!/usr/bin/env bash
# V1.5 : met les 6 secrets de secrets/ dans le coffre chiffré (secrets/coffre.chiffre). À lancer UNE fois.
#   export COFFRE_FICHIER=~/code/homelab/secrets/coffre.chiffre
#   bash scripts/migrer-vers-coffre.sh
# S'il n'existe pas, le coffre est créé (coffre init : je choisis son mot de passe, 12 caractères au moins).
# Les fichiers sont copiés dans un dossier en mémoire (tmpfs, 700), importés, puis écrasés et supprimés, même
# en cas d'erreur ou de Ctrl-C (pas après un kill -9 ou une coupure : la copie reste alors en mémoire, en 700,
# jusqu'au redémarrage). Les originaux de secrets/ ne sont PAS supprimés : ce sera la V1.0 du coffre, avec le
# changement de ces mots de passe (ils ont été en clair sur le disque et dans les sauvegardes).
set -euo pipefail
cd "$(dirname "$0")/.."

# Les noms dans secrets/ ; ntfy.env devient ntfy_env dans le coffre (noms [a-z0-9_] : le point est refusé).
NOMS=(candidatures_password gmail_mot_de_passe grafana_admin_password serveur_http_password ntfy_jeton_alertmanager ntfy.env)

command -v coffre >/dev/null || { echo "coffre n'est pas installé (voir ~/code/coffre/README.md, « Installer »)." >&2; exit 1; }
attendu=$(realpath -m secrets/coffre.chiffre)
# Ailleurs que dans secrets/, le coffre ne serait pas dans les sauvegardes (scripts/sauvegarder.sh).
[ -n "${COFFRE_FICHIER:-}" ] && [ "$(realpath -m -- "$COFFRE_FICHIER")" = "$attendu" ] \
  || { echo "COFFRE_FICHIER doit être $attendu : export COFFRE_FICHIER=$attendu" >&2; exit 1; }
for nom in "${NOMS[@]}"; do
  [ -f "secrets/$nom" ] || { echo "secrets/$nom manque : rien n'est fait." >&2; exit 1; }
done

# Le dossier temporaire : dans $XDG_RUNTIME_DIR (un tmpfs, en mémoire), fermé aux autres comptes.
umask 077
copie=""
effacer_copie() {
  # Zéros sur chaque fichier puis suppression (shred -u), puis le dossier. Sans effet s'il n'existe pas.
  if [ -n "$copie" ] && [ -d "$copie" ]; then
    # Si shred échoue, on supprime quand même (sur un tmpfs, rm suffit), et on le dit.
    find "$copie" -type f -exec shred -u -z -- {} + && rmdir -- "$copie" \
      || { rm -rf -- "$copie"; echo "Effacement par shred raté : copie supprimée par rm." >&2; }
  fi
}
trap effacer_copie EXIT
# Ctrl-C ou kill : on sort normalement, pour que le trap EXIT efface la copie.
trap 'exit 130' INT TERM HUP
copie=$(mktemp -d -p "${XDG_RUNTIME_DIR:?absente : ouvrir une session systemd}" coffre-migration.XXXXXX)
[ "$(stat -f -c %T "$copie")" = tmpfs ] || { echo "$copie n'est pas un tmpfs : arrêt (jamais de copie en clair sur le disque)." >&2; exit 1; }

if [ ! -e "$COFFRE_FICHIER" ]; then
  echo "Pas encore de coffre : création. Choisis son mot de passe maître (12 caractères au moins)."
  coffre init
fi

for nom in "${NOMS[@]}"; do
  cp -- "secrets/$nom" "$copie/${nom//./_}"
done

echo "Import de ${#NOMS[@]} secrets. Tape le mot de passe du coffre."
# Trois lignes : sous set -e, chacune arrête le script si elle échoue (le trap EXIT efface la copie).
coffre importer "$copie"
effacer_copie
coffre lister
