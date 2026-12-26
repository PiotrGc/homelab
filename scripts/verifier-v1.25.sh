#!/usr/bin/env bash
# Tests de passage de la V1.25 : la liste de blocage de Racine se met à jour toute seule, chaque semaine.
#   bash scripts/verifier-v1.25.sh   ne modifie rien : la minuterie, l'alerte, et une mise à jour d'essai avec de fausses
#                                    listes, un dossier temporaire et une Racine jetable sans réseau.
# À lancer sous Arch, sans sudo, une fois la minuterie installée (systemd/racine-liste.timer). Le code de sortie est le
# nombre d'échecs. La vraie liste n'est ni lue ni remplacée.
set -u
cd "$(dirname "$0")/.." || exit 1
echecs=0
tmp=$(mktemp -d)
essai=verifier-v1.25-racine
nettoyer() {
  docker rm -f "$essai" >/dev/null 2>&1
  rm -rf "$tmp"
}
trap nettoyer EXIT

# verifier NOM CODE : affiche le résultat d'un test (CODE = le $? du test, 0 = réussi) et compte les échecs.
# Attention : aucun $(…) dans les arguments, il remettrait $? à 0 avant qu'on le lise.
verifier() {
  if [ "$2" = "0" ]; then echo "OK     $1"; else echo "ÉCHEC  $1"; echecs=$((echecs + 1)); fi
}
# journal_dit SECONDES TEXTE : attend que la Racine jetable écrive TEXTE.
journal_dit() {
  local fin=$((SECONDS + $1))
  until docker logs "$essai" 2>&1 | grep -qF "$2"; do
    [ "$SECONDS" -ge "$fin" ] && return 1
    sleep 1
  done
}
# fausses_listes NOMBRE : NOMBRE domaines inventés dans chacune des deux listes « à télécharger ».
fausses_listes() {
  for l in pro tif; do seq "$1" | sed "s/.*/$l&.invalid/" >"$tmp/source/$l-onlydomains.txt"; done
}
# mettre_a_jour : le vrai script, mais avec les fausses listes et le dossier temporaire.
mettre_a_jour() {
  LISTES_URL="file://$tmp/source" LISTES_MINIMUM=5 bash "$HOME/code/racine/scripts/mettre-a-jour-liste.sh" "$tmp/listes" >/dev/null 2>&1
}

# ---------- La minuterie et l'alerte ----------
systemd-analyze --user verify systemd/racine-liste.service systemd/racine-liste.timer >/dev/null 2>&1
verifier "Les deux unités systemd sont valides" $?
[ "$(systemctl --user is-active racine-liste.timer)" = active ] && [ "$(systemctl --user is-enabled racine-liste.timer)" = enabled ]
verifier "La minuterie est en marche, et repartira au boot" $?
[ "$(systemctl --user show -P LoadState racine-liste.service)" = loaded ] && [ "$(systemctl --user show -P Result racine-liste.service)" = success ]
verifier "Le service est installé, et sa dernière mise à jour n'a pas échoué" $?
docker compose exec -T prometheus wget -qO- http://127.0.0.1:9090/api/v1/rules 2>/dev/null | grep -q ListeRacineVieille
verifier "Prometheus a chargé l'alerte ListeRacineVieille" $?
image_prom=$(sed -n 's/^ *image: \(prom\/prometheus:.*\)$/\1/p' compose.yaml)
docker run --rm --network none -v "$PWD/prometheus:/alertes:ro" -w /alertes --entrypoint promtool "$image_prom" test rules alertes_longues_test.yml >/dev/null 2>&1
verifier "Elle part après 10 jours sans changement, jamais avec une mise à jour par semaine (promtool)" $?

# ---------- Une mise à jour d'essai, avec le même montage que compose.yaml ----------
chmod 755 "$tmp" # « nobody » du conteneur doit pouvoir le traverser
mkdir "$tmp/source" "$tmp/listes"
fausses_listes 10
mettre_a_jour
verifier "Le script écrit une première liste" $?
image=$(sed -n 's/^ *image: \(ghcr\.io\/piotrgc\/racine:.*\)$/\1/p' compose.yaml)
docker run -d --name "$essai" --network none --read-only --cap-drop ALL --security-opt no-new-privileges \
  -v "$tmp/listes:/listes:ro" "$image" -ecouter 127.0.0.1:5300 -mode resoudre -bloquer /listes/refuses.txt >/dev/null 2>&1
journal_dit 10 "20 domaines bloqués"
verifier "Une Racine jetable la charge" $?
fausses_listes 15
mettre_a_jour && journal_dit 20 "liste rechargée : 30 domaines"
verifier "La liste suivante est rechargée seule, à travers le montage" $?
avant=$(sha256sum <"$tmp/listes/refuses.txt")
# Trois mauvaises listes : vide, trop courte, une page d'erreur à la place ; puis plus de liste du tout.
gardees=0
for cas in vide courte page absente; do
  fausses_listes 15
  case $cas in
    vide) : >"$tmp/source/tif-onlydomains.txt" ;;
    courte) echo "seul.invalid" >"$tmp/source/tif-onlydomains.txt" ;;
    page) seq 20 | sed 's/.*/<p>Erreur & du serveur<\/p>/' >>"$tmp/source/tif-onlydomains.txt" ;;
    absente) rm "$tmp/source/tif-onlydomains.txt" ;;
  esac
  ! mettre_a_jour && [ "$(sha256sum <"$tmp/listes/refuses.txt")" = "$avant" ] && gardees=$((gardees + 1))
done
[ "$gardees" = 4 ]
verifier "Une liste vide, trop courte, abîmée ou absente est refusée, et l'ancienne reste ($gardees sur 4)" $?

echo
echo "$echecs échec(s)."
exit "$echecs"
