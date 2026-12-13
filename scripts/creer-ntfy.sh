#!/usr/bin/env bash
# DEPUIS LA V1.6, NE PLUS L'UTILISER : il écrit en clair dans secrets/. Pour renouveler les secrets de ntfy,
# bash scripts/renouveler-ntfy.sh (tout en mémoire, puis dans le coffre).
# V1.4 : crée les secrets de ntfy, une fois. Le mot de passe de mon compte (celui que l'app ntfy du téléphone
# demandera), je le tape moi-même ; il n'est gardé que haché (bcrypt). Le compte « alertmanager » reçoit un
# mot de passe et un jeton tirés au hasard : Alertmanager se sert du jeton.
#   bash scripts/creer-ntfy.sh
# Écrit secrets/ntfy.env (lu par Compose, 600) et secrets/ntfy_jeton_alertmanager (lu par nobody, 644).
set -euo pipefail
cd "$(dirname "$0")/.."
image=$(sed -n 's/^ *image: \(binwiederhier\/ntfy:.*\)$/\1/p' compose.yaml)
if [ -e secrets/ntfy.env ]; then
  echo "secrets/ntfy.env existe déjà : efface-le d'abord pour tout recréer." >&2
  exit 1
fi
read -rsp "Mot de passe de ton compte ntfy (piotr), 12 caractères au moins : " mdp; echo
read -rsp "Encore une fois : " mdp2; echo
[ "$mdp" = "$mdp2" ] || { echo "Les deux ne sont pas pareils." >&2; exit 1; }
[ ${#mdp} -ge 12 ] || { echo "Trop court." >&2; exit 1; }
hacher() { printf '%s\n%s\n' "$1" "$1" | docker run --rm -i "$image" user hash 2>/dev/null | grep -o '\$2[aby]\$[^ ]*'; }
hache_piotr=$(hacher "$mdp")
hache_am=$(hacher "$(openssl rand -hex 24)")
jeton=$(docker run --rm "$image" token generate | tr -d '[:space:]')
[[ $hache_piotr == \$2* && $hache_am == \$2* && $jeton == tk_* ]] || { echo "Hachage ou jeton raté." >&2; exit 1; }
umask 077
# Les apostrophes : Compose ne touche pas aux « $ » des hachages.
printf "NTFY_AUTH_USERS='piotr:%s:admin,alertmanager:%s:user'\nNTFY_AUTH_TOKENS='alertmanager:%s:Alertmanager'\n" \
  "$hache_piotr" "$hache_am" "$jeton" > secrets/ntfy.env
printf '%s' "$jeton" > secrets/ntfy_jeton_alertmanager
chmod 600 secrets/ntfy.env
chmod 644 secrets/ntfy_jeton_alertmanager
echo "Fait : secrets/ntfy.env et secrets/ntfy_jeton_alertmanager. Ton identifiant dans l'app ntfy : piotr."
