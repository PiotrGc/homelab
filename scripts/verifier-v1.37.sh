#!/usr/bin/env bash
# Tests de passage de la V1.37 : ce que le Gardien écrit au démarrage du PC arrive à Sonde (scripts/renvoyer-gardien.py).
#   bash scripts/verifier-v1.37.sh   ne modifie rien : un faux journal, un faux tube, une Sonde jetable. Ni le vrai Gardien,
#                                    ni sa référence, ni la Sonde du homelab ne sont touchés.
# À lancer sous Arch, sans sudo. Le code de sortie est le nombre d'échecs.
set -u
cd "$(dirname "$0")/.." || exit 1
echecs=0
tmp=$(mktemp -d)
essai=verifier-v1.37-sonde
relais=""
nettoyer() {
  [ -n "$relais" ] && kill "$relais" 2>/dev/null
  docker rm -f "$essai" >/dev/null 2>&1
  docker network rm "$essai" >/dev/null 2>&1
  rm -f "$tmp"/etat/* "$tmp"/systemd/user/* "$tmp/gardien.log" "$tmp/tube"
  rmdir "$tmp/etat" "$tmp/systemd/user" "$tmp/systemd" "$tmp"
}
trap nettoyer EXIT

# verifier NOM CODE : affiche le résultat d'un test (CODE = le $? du test, 0 = réussi) et compte les échecs.
# Attention : aucun $(…) dans les arguments, il remettrait $? à 0 avant qu'on le lise.
verifier() {
  if [ "$2" = "0" ]; then echo "OK     $1"; else echo "ÉCHEC  $1"; echecs=$((echecs + 1)); fi
}
# dire ACTION FICHIER [HEURE] : une ligne du Gardien dans le faux journal, pour un faux service.
dire() {
  printf '{"ts":"%s","action":"%s","chemin":"%s","type":"fichier","droits":"0644"}\n' \
    "${3:-$(date -u +%FT%T.000Z)}" "$1" "$2" >>"$tmp/gardien.log"
}
en_vie() { printf '{"ts":"%s","action":"en_vie"}\n' "$(date -u +%FT%T.000Z)" >>"$tmp/gardien.log"; }
renvoyer() { python3 -I scripts/renvoyer-gardien.py "$tmp/gardien.log" "$tmp/tube" "$tmp/etat/memoire.json"; }
# compteurs : « lignes lues, services détectés » de la Sonde jetable.
image_prom=$(sed -n 's|^ *image: \(prom/prometheus:.*\)$|\1|p' compose.yaml)
compteurs() {
  sleep 1.5
  docker run --rm --network "$essai" --entrypoint wget "$image_prom" -qO- http://10.213.247.2:9102/metrics |
    awk '/^sonde_lignes_total.*source="gardien",resultat="lue"/ {l=$NF} /^sonde_detections_total.*"service-systemd-modifie"/ {d=$NF} END {print l "," d}'
}

chmod 755 "$tmp"
mkfifo -m 644 "$tmp/tube"
faux="$tmp/systemd/user"
mkdir -p "$faux"
touch "$faux/eteint.service" "$faux/ancien.service"

# ---------- Le démarrage du PC : le Gardien parle, le vrai relais attend encore Sonde ----------
dire ajoute "$faux/ancien.service" 2020-01-01T00:00:00.000Z # d'avant ce démarrage : déjà dit en son temps
commande=$(sed -n "s#^ExecStart=/bin/sh -c '\(.*\)'\$#\1#p" systemd/sonde-gardien.service)
commande=${commande//%S\/gardien\/gardien.log/$tmp/gardien.log}
setsid sh -c "${commande//%t\/sonde\/gardien/$tmp/tube}" 2>/dev/null &
relais=$!
sleep 1
dire ajoute "$faux/eteint.service"
en_vie
image=$(sed -n 's|^ *image: \(ghcr\.io/piotrgc/sonde:.*\)$|\1|p' compose.yaml)
docker network create --subnet 10.213.247.0/24 "$essai" >/dev/null 2>&1
docker run -d --name "$essai" --network "$essai" --ip 10.213.247.2 --read-only --cap-drop ALL --user 65534:65534 \
  --security-opt no-new-privileges -v "$tmp:/j:ro" "$image" -gardien /j/tube -suivre -regles /regles -metriques 10.213.247.2:9102 >/dev/null 2>&1
sleep 2
[ "$(compteurs)" = "0,0" ]
verifier "Témoin : sans renvoi, un changement écrit avant l'arrivée de Sonde est perdu" $?

# ---------- Le renvoi ----------
renvoyer >/dev/null
[ "$(compteurs)" = "1,1" ]
verifier "Renvoyé, il est détecté ; ni le signe de vie ni les lignes d'avant le démarrage ne partent" $?
renvoyer >/dev/null
[ "$(compteurs)" = "1,1" ]
verifier "Un second « lab » ne le répète pas" $?
dire ajoute "$faux/eteint.service"
sleep 1.5 # le relais, lui, transmet cette ligne : 2 lues, 2 détectées
renvoyer >/dev/null
[ "$(compteurs)" = "2,2" ]
verifier "Au démarrage suivant, le même écart avec la référence n'est pas répété non plus" $?
chmod 600 "$faux/eteint.service"
renvoyer >/dev/null
[ "$(compteurs)" = "3,3" ]
verifier "Mais si le fichier a encore changé, il est redit" $?
[ "$(stat -c %a "$tmp/etat/memoire.json")" = 600 ]
verifier "La mémoire des changements n'est lisible que par moi" $?

# ---------- Sonde absente : ne pas perdre le changement ----------
docker rm -f "$essai" >/dev/null 2>&1
kill "$relais" 2>/dev/null
avant=$(sha256sum <"$tmp/etat/memoire.json")
dire ajoute "$faux/autre.service"
! renvoyer >/dev/null 2>&1 && [ "$(sha256sum <"$tmp/etat/memoire.json")" = "$avant" ]
verifier "Sans Sonde, le renvoi échoue et le dit, sans noter le changement comme déjà dit" $?

echo
echo "$echecs échec(s)."
exit "$echecs"
