#!/usr/bin/env bash
# Tests de passage de la V1.29 : les exceptions de Racine (scripts/autoriser.sh).
#   bash scripts/verifier-v1.29.sh   ne modifie rien : la Racine du homelab, puis une Racine jetable avec de fausses listes.
# À lancer sous Arch, sans sudo, après scripts/demarrer.sh. Le code de sortie est le nombre d'échecs.
# Aucun nom de mes exceptions n'est affiché.
set -u
cd "$(dirname "$0")/.." || exit 1
echecs=0
tmp=$(mktemp -d)
essai=verifier-v1.29-racine
nettoyer() {
  docker rm -f "$essai" >/dev/null 2>&1
  docker network rm "$essai" >/dev/null 2>&1
  rm -f "$tmp/refuses.txt" "$tmp/exceptions.txt"
  rmdir "$tmp"
}
trap nettoyer EXIT

# verifier NOM CODE : affiche le résultat d'un test (CODE = le $? du test, 0 = réussi) et compte les échecs.
# Attention : aucun $(…) dans les arguments, il remettrait $? à 0 avant qu'on le lise.
verifier() {
  if [ "$2" = "0" ]; then echo "OK     $1"; else echo "ÉCHEC  $1"; echecs=$((echecs + 1)); fi
}
# repond NOM CODE : la Racine jetable répond CODE pour ce nom, dans les 20 secondes.
repond() {
  local fin=$((SECONDS + 20))
  until python3 -I scripts/demander.py "$1" --a 127.0.0.1:15329 | grep -q "^$2"; do
    [ "$SECONDS" -ge "$fin" ] && return 1
    sleep 2
  done
}

# ---------- La Racine du homelab ----------
docker inspect --format '{{.State.Running}} {{join .Config.Cmd " "}}' homelab-racine-1 2>/dev/null | grep -q '^true .*-autoriser /listes/exceptions.txt'
verifier "Racine tourne avec le fichier d'exceptions" $?
[ -r "$HOME/.local/share/homelab/racine/exceptions.txt" ]
verifier "Le fichier d'exceptions existe" $?
[ -z "$(git ls-files | grep -i exceptions)" ]
verifier "Il n'est pas dans le dépôt : il dit quels sites je visite" $?

# ---------- Une Racine jetable : pub.example.org est bloqué, son serveur d'amont n'existe pas ----------
# Un nom bloqué donne NXDOMAIN ; un nom autorisé part vers l'amont, qui ne répond pas : SERVFAIL. Rien ne sort du PC.
echo "pub.example.org" >"$tmp/refuses.txt"
: >"$tmp/exceptions.txt"
chmod 755 "$tmp"
chmod 644 "$tmp"/*.txt
image=$(sed -n 's/^ *image: \(ghcr\.io\/piotrgc\/racine:.*\)$/\1/p' compose.yaml)
docker network create --subnet 10.213.251.0/24 "$essai" >/dev/null 2>&1
docker run -d --name "$essai" --network "$essai" --ip 10.213.251.2 -p 127.0.0.1:15329:5300/udp --read-only --cap-drop ALL \
  --security-opt no-new-privileges -v "$tmp:/listes:ro" "$image" -ecouter 10.213.251.2:5300 -reseau-prive \
  -mode transmettre -amont 127.0.0.1:9 -bloquer /listes/refuses.txt -autoriser /listes/exceptions.txt >/dev/null 2>&1
repond bon.pub.example.org NXDOMAIN
verifier "Avec un fichier d'exceptions vide, Racine démarre et bloque" $?
bash scripts/autoriser.sh Bon.pub.example.org. "$tmp" >/dev/null && repond bon.pub.example.org SERVFAIL
verifier "autoriser.sh débloque un nom, sans relancer Racine" $?
repond www.bon.pub.example.org SERVFAIL && repond autre.pub.example.org NXDOMAIN
verifier "Ses sous-domaines aussi, mais pas ses voisins" $?

# ---------- Ce que autoriser.sh refuse ----------
avant=$(sha256sum <"$tmp/exceptions.txt")
acceptes=""
for faux in "" org https://example.org/ "a b.org" "exemple..org" "-a.org" "é.org"; do
  bash scripts/autoriser.sh "$faux" "$tmp" >/dev/null 2>&1 && acceptes="$acceptes [$faux]"
done
bash scripts/autoriser.sh bon.pub.example.org "$tmp" >/dev/null # déjà là : pas écrit deux fois
[ -z "$acceptes" ] && [ "$(sha256sum <"$tmp/exceptions.txt")" = "$avant" ]
verifier "Un nom mal écrit est refusé, et un nom déjà là n'est pas doublé (acceptés :${acceptes:- aucun})" $?

echo
echo "$echecs échec(s)."
exit "$echecs"
