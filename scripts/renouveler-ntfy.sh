#!/usr/bin/env bash
# V1.6 : renouvelle les secrets de ntfy DANS LE COFFRE (rotation de la V1.0 du coffre, ou jeton compromis).
# Comme creer-ntfy.sh (V1.4), mais sans jamais écrire en clair sur le disque : tout est fabriqué dans un
# dossier en mémoire (tmpfs), importé dans le coffre, puis effacé.
#   bash scripts/renouveler-ntfy.sh
# Je tape le NOUVEAU mot de passe de mon compte ntfy (piotr, celui de l'app du téléphone), puis trois fois le
# mot de passe du coffre (supprimer les deux anciens secrets, importer les nouveaux). Le compte « alertmanager »
# reçoit un mot de passe et un jeton neufs, tirés au hasard. Ensuite : bash scripts/demarrer.sh, puis le
# nouveau mot de passe dans l'app ntfy du téléphone.
set -euo pipefail
cd "$(dirname "$0")/.."

command -v coffre >/dev/null || { echo "coffre n'est pas installé (voir ~/code/coffre/README.md, « Installer »)." >&2; exit 1; }
[ -n "${COFFRE_FICHIER:-}" ] || { echo "COFFRE_FICHIER n'est pas posée." >&2; exit 1; }
image=$(sed -n 's/^ *image: \(binwiederhier\/ntfy:.*\)$/\1/p' compose.yaml)
[ -n "$image" ] || { echo "Image de ntfy introuvable dans compose.yaml." >&2; exit 1; }

read -rsp "NOUVEAU mot de passe de ton compte ntfy (piotr), 12 caractères au moins : " mdp; echo
read -rsp "Encore une fois : " mdp2; echo
[ "$mdp" = "$mdp2" ] || { echo "Les deux ne sont pas pareils." >&2; exit 1; }
[ ${#mdp} -ge 12 ] || { echo "Trop court." >&2; exit 1; }
unset mdp2

# Le dossier temporaire : en mémoire (tmpfs), fermé aux autres comptes, effacé à la sortie quoi qu'il arrive
# (erreur, Ctrl-C ; pas un kill -9 : il resterait alors en mémoire, en 700, jusqu'au redémarrage).
umask 077
copie=""
effacer_copie() {
  if [ -n "$copie" ] && [ -d "$copie" ]; then
    find "$copie" -type f -exec shred -u -z -- {} + && rmdir -- "$copie" \
      || { rm -rf -- "$copie"; echo "Effacement par shred raté : copie supprimée par rm." >&2; }
  fi
}
trap effacer_copie EXIT
trap 'exit 130' INT TERM HUP
copie=$(mktemp -d -p "${XDG_RUNTIME_DIR:?absente : ouvrir une session systemd}" ntfy-renouvellement.XXXXXX)
[ "$(stat -f -c %T "$copie")" = tmpfs ] || { echo "$copie n'est pas un tmpfs : arrêt (jamais de secret en clair sur le disque)." >&2; exit 1; }

# Les hachages bcrypt et le jeton, par l'image de ntfy elle-même (comme creer-ntfy.sh). Le mot de passe passe
# par l'entrée standard du conteneur, jamais par ses arguments (visibles dans « ps »).
hacher() { printf '%s\n%s\n' "$1" "$1" | docker run --rm -i "$image" user hash 2>/dev/null | grep -o '\$2[aby]\$[^ ]*'; }
hache_piotr=$(hacher "$mdp")
unset mdp
hache_am=$(hacher "$(openssl rand -hex 24)")
jeton=$(docker run --rm "$image" token generate | tr -d '[:space:]')
[[ $hache_piotr == \$2* && $hache_am == \$2* && $jeton == tk_* ]] || { echo "Hachage ou jeton raté : rien n'est changé." >&2; exit 1; }

# Les apostrophes : Compose ne touche pas aux « $ » des hachages. Noms du coffre : ntfy_env (le point est
# refusé), ntfy_jeton_alertmanager.
printf "NTFY_AUTH_USERS='piotr:%s:admin,alertmanager:%s:user'\nNTFY_AUTH_TOKENS='alertmanager:%s:Alertmanager'\n" \
  "$hache_piotr" "$hache_am" "$jeton" > "$copie/ntfy_env"
printf '%s' "$jeton" > "$copie/ntfy_jeton_alertmanager"
unset hache_piotr hache_am jeton

# importer refuse un nom déjà présent : on retire d'abord les deux anciens. Si l'import échoue après ça, le
# coffre n'a plus de secrets ntfy : relancer ce script (il en refait de neufs).
echo "Mot de passe du coffre, trois fois : retirer l'ancien ntfy_env, l'ancien jeton, puis importer les neufs."
coffre supprimer ntfy_env
coffre supprimer ntfy_jeton_alertmanager
coffre importer "$copie"
effacer_copie
echo "Fait. Ensuite : bash scripts/demarrer.sh, puis le nouveau mot de passe dans l'app ntfy du téléphone (compte piotr)."
