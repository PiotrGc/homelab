#!/usr/bin/env bash
# V1.10 : crée (ou recrée) le jeton de vigie dans Grafana et le range dans le coffre, sans jamais l'afficher ni
# l'écrire sur le disque. Idempotent : le compte de service « vigie » (rôle Viewer) est réutilisé s'il existe, ses
# anciens jetons sont révoqués, un seul jeton neuf est créé.
# Quand : Grafana refuse le jeton de vigie (401), par exemple après un volume Grafana recréé (restaurer.sh, un
# vérificateur qui l'efface) ; scripts/demarrer.sh l'appelle alors tout seul.
# À la main, coffre déverrouillé : bash scripts/creer-jeton-vigie.sh. Je tape le mot de passe du coffre une fois :
# le script le donne à « coffre ajouter » puis à « coffre deverrouiller ».
set -euo pipefail
cd "$(dirname "$0")/.." || exit 1
coffre_dir="$XDG_RUNTIME_DIR/coffre"
grafana=http://127.0.0.1:8000/grafana

command -v coffre >/dev/null || { echo "coffre n'est pas installé." >&2; exit 1; }
[ -n "${COFFRE_FICHIER:-}" ] || { echo "COFFRE_FICHIER n'est pas posée (voir scripts/demarrer.sh)." >&2; exit 1; }
[ -r "$coffre_dir/grafana_admin_password" ] || { echo "Coffre verrouillé : lancer d'abord coffre deverrouiller." >&2; exit 1; }

# Le cookie de session admin vit dans $XDG_RUNTIME_DIR (un tmpfs à moi seul, en mémoire) et disparaît à la fin.
cookies=$(mktemp -p "$XDG_RUNTIME_DIR" .grafana-cookies-XXXXXX)
trap 'rm -f "$cookies"' EXIT

# api CURL… : une requête à l'API de Grafana avec le cookie de session ; -f : échoue sur un code HTTP d'erreur.
api() { curl -sSf -b "$cookies" -H 'Content-Type: application/json' "$@"; }
# json CODE : lit du JSON sur l'entrée standard (dans x) et exécute CODE, qui affiche le résultat.
json() { python3 -I -c "import json,sys; x=json.load(sys.stdin); $1"; }

# 1. Connexion admin par cookie, comme le navigateur : devant Grafana, Caddy retire l'en-tête « Basic » (V1.7).
#    Python fabrique le JSON : un mot de passe avec " ou \ ne le casse pas ; seul le chemin passe en argument.
python3 -I -c 'import json,sys; print(json.dumps({"user": "admin", "password": open(sys.argv[1]).read().rstrip("\n")}))' \
  "$coffre_dir/grafana_admin_password" |
  curl -sSf -c "$cookies" -o /dev/null -H 'Content-Type: application/json' -d @- "$grafana/login" ||
  { echo "Connexion admin à Grafana refusée." >&2; exit 1; }

# 2. Le compte de service « vigie » : réutilisé s'il existe (et seulement s'il est Viewer), sinon créé.
compte=$(api "$grafana/api/serviceaccounts/search?query=vigie" |
  json 'c = [s for s in x["serviceAccounts"] if s["name"] == "vigie"]; print(*((c[0]["id"], c[0]["role"]) if c else ()))')
read -r id role <<<"$compte"
if [ -z "${id:-}" ]; then
  id=$(api -X POST -d '{"name":"vigie","role":"Viewer"}' "$grafana/api/serviceaccounts" | json 'print(x["id"])')
  echo "Compte de service vigie créé (Viewer)."
elif [ "$role" != "Viewer" ]; then
  echo "Le compte de service vigie a le rôle $role, pas Viewer : à corriger dans Grafana d'abord." >&2
  exit 1
fi

# 3. Le mot de passe du coffre, une seule fois, vérifié AVANT de toucher aux jetons : une faute de frappe ne doit pas
#    laisser vigie sans jeton. read -s : rien ne s'affiche ; /dev/tty : le terminal, même si l'entrée est redirigée.
read -rsp "Mot de passe du coffre : " mdp </dev/tty
echo >/dev/tty
printf '%s\n' "$mdp" | coffre --mot-de-passe-stdin lister >/dev/null 2>&1 ||
  { unset mdp; echo "Mot de passe du coffre refusé : rien n'a changé." >&2; exit 1; }

# 4. Les anciens jetons sont révoqués (leur valeur est perdue ou va être remplacée), puis un jeton neuf est créé.
for t in $(api "$grafana/api/serviceaccounts/$id/tokens" | json 'print(" ".join(str(t["id"]) for t in x))'); do
  api -X DELETE -o /dev/null "$grafana/api/serviceaccounts/$id/tokens/$t"
done
jeton=$(api -X POST -d "{\"name\":\"vigie-$(date +%Y%m%d-%H%M%S)\"}" "$grafana/api/serviceaccounts/$id/tokens" |
  json 'print(x["key"])')

# 5. Dans le coffre, puis en mémoire. --mot-de-passe-stdin : le coffre lit chaque réponse sur l'entrée standard, dans
#    l'ordre de ses questions (le mot de passe, puis la valeur). printf est intégré à bash : ni le mot de passe ni le
#    jeton n'apparaissent dans la liste des processus, et rien n'est écrit sur le disque.
printf '%s\n%s\n' "$mdp" "$jeton" | coffre --mot-de-passe-stdin ajouter grafana_vigie_jeton --remplacer
printf '%s\n' "$mdp" | coffre --mot-de-passe-stdin deverrouiller
unset mdp jeton

# 6. La preuve : le jeton rangé ouvre Prometheus à travers Caddy et Grafana (curl -K - : le jeton passe par l'entrée).
code=$(printf 'header = "Authorization: Bearer %s"\n' "$(cat "$coffre_dir/grafana_vigie_jeton")" |
  curl -s -K - -o /dev/null -w '%{http_code}' "$grafana/api/datasources/proxy/uid/prometheus/api/v1/query?query=up") || true
[ "$code" = "200" ] || { echo "Le jeton neuf ne marche pas (reçu : $code)." >&2; exit 1; }
echo "Jeton de vigie recréé et rangé dans le coffre (vérifié : 200)."
