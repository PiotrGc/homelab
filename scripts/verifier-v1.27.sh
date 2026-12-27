#!/usr/bin/env bash
# Tests de passage de la V1.27 : Sonde lit le journal du Gardien (les fichiers sensibles qui changent sur le PC).
#   bash scripts/verifier-v1.27.sh            ne modifie rien ;
#   bash scripts/verifier-v1.27.sh --temoin   en plus, pose un faux service systemd, jamais lancé ni activé, puis le retire :
#                                             l'alerte arrive sur le téléphone.
# À lancer sous Arch, sans sudo, après scripts/demarrer.sh. Le code de sortie est le nombre d'échecs.
# Aucun chemin du journal du Gardien n'est affiché.
set -u
cd "$(dirname "$0")/.." || exit 1
coffre="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/coffre"
tube="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/sonde/gardien"
journal="$HOME/.local/state/gardien/gardien.log"
temoin="$HOME/.config/systemd/user/verifier-v1.27-temoin.service"
echecs=0
trap 'rm -f "$temoin"' EXIT

# verifier NOM CODE : affiche le résultat d'un test (CODE = le $? du test, 0 = réussi) et compte les échecs.
# Attention : aucun $(…) dans les arguments, il remettrait $? à 0 avant qu'on le lise.
verifier() {
  if [ "$2" = "0" ]; then echo "OK     $1"; else echo "ÉCHEC  $1"; echecs=$((echecs + 1)); fi
}
# attendre SECONDES COMMANDE… : relance la commande toutes les 3 s jusqu'à ce qu'elle réussisse, ou échoue au bout du délai.
attendre() {
  local fin=$((SECONDS + $1))
  shift
  until "$@" >/dev/null 2>&1; do
    [ "$SECONDS" -ge "$fin" ] && return 1
    sleep 3
  done
}
# page : la page /metrics de Sonde, lue par Prometheus, le seul qui la joint. detections : celles de service-systemd-modifie.
page() { docker compose exec -T prometheus wget -qO- http://sonde:9102/metrics 2>/dev/null; }
detections() { page | sed -n 's/^sonde_detections_total{regle="service-systemd-modifie",.*} //p'; }

[ "$(systemctl --user is-active gardien)" = active ]
verifier "Le Gardien tourne" $?
[ "$(stat -c '%a %U' "$journal" 2>/dev/null)" = "600 $USER" ]
verifier "Son journal n'est lisible que par mon compte" $?
[ "$(systemctl --user is-active sonde-gardien)" = active ] && [ "$(systemctl --user is-enabled sonde-gardien)" = enabled ] && [ -p "$tube" ]
verifier "Le relais sonde-gardien tourne, et repartira au boot" $?
contenu=$(page)
grep -q '^sonde_source_ouverte{source="gardien"} 1$' <<<"$contenu"
verifier "Sonde reçoit le journal du Gardien" $?
[ "$(grep -cE '^sonde_detections_total\{regle="(cle-ssh-autorisee|service-systemd-modifie|config-shell-modifiee)"' <<<"$contenu")" = 3 ]
verifier "Ses trois règles sont chargées" $?
[ -n "$contenu" ] && ! grep -v '^#' <<<"$contenu" | grep -qE '/home|\.ssh|\.config'
verifier "Aucun chemin de fichier dans les métriques de Sonde" $?

# ---------- Le faux service ----------
if [ "${1:-}" = "--temoin" ]; then
  debut=$(date +%s)
  avant=$(detections)
  printf '# Témoin de verifier-v1.27.sh : ne fait rien, jamais lancé.\n[Service]\nExecStart=/bin/true\n' >"$temoin"
  un_de_plus() { [ "$(detections)" -gt "$1" ]; }
  attendre 20 un_de_plus "${avant:-0}"
  verifier "Un service ajouté est vu par le Gardien, puis détecté par Sonde (service-systemd-modifie)" $?
  rm -f "$temoin"
  recu() {
    printf 'header = "Authorization: Bearer %s"\n' "$(cat "$coffre/ntfy_jeton_alertmanager" 2>/dev/null)" \
      | curl -s --max-time 5 -K - "http://127.0.0.1:8002/homelab/json?poll=1&since=$debut" | grep -q 'Règle service-systemd-modifie'
  }
  echo "       (l'alerte arrive en 1 min environ, aussi sur le téléphone ; 6 min si une autre alerte de Sonde vient de partir)"
  attendre 400 recu
  verifier "L'alerte « service-systemd-modifie » est arrivée dans ntfy" $?
fi

echo
echo "$echecs échec(s)."
exit "$echecs"
