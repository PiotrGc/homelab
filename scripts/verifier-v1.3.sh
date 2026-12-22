#!/usr/bin/env bash
# Tests de passage de la V1.3 : l'app Candidatures (v1.1) a une sortie Internet, par un réseau à elle seule.
#   - elle est sur ses trois réseaux et aucun autre ; sortie-candidatures n'a qu'elle ;
#   - elle joint Internet (l'API des entreprises, l'IMAP de Gmail) ;
#   - les services qui ne sont que sur des réseaux internes (serveur-http, Prometheus, Grafana, node-exporter)
#     n'ont toujours aucune sortie ; ni elle ni eux ne joignent les autres (verifier-v1.2.sh) ;
#   - l'adresse Gmail et son mot de passe d'application ne sont dans aucun fichier suivi par Git.
# À lancer sous Arch, sans sudo, après « docker compose up -d » : bash scripts/verifier-v1.3.sh
# Puis verifier-v1.2.sh, v1.1, v0.6 et v0.5, qui doivent passer toujours.
# Note : kv-go et Caddy ont une sortie depuis la V0.3 et la V0.4 (leurs réseaux à port publié, « default »
# et « front », ne peuvent pas être internes) ; ce test ne les vise pas.
set -u
cd "$(dirname "$0")/.." || exit 1
# V1.6 : les mots de passe sont lus dans le coffre déverrouillé (scripts/demarrer.sh), plus dans secrets/,
# qui ne garde que le coffre chiffré.
coffre="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/coffre"
echecs=0

# verifier NOM CODE : affiche le résultat d'un test (CODE = le $? du test, 0 = réussi) et compte les échecs.
verifier() {
  if [ "$2" = "0" ]; then echo "OK     $1"; else echo "ÉCHEC  $1"; echecs=$((echecs + 1)); fi
}

# depuis SERVICE COMMANDE : COMMANDE dans un conteneur jetable qui partage le réseau de SERVICE (voir
# verifier-v1.1.sh). L'image de Prometheus fournit nc ; aucun droit.
image_prom=$(docker inspect --format '{{.Config.Image}}' "$(docker compose ps -q prometheus)" 2>/dev/null)
depuis() {
  docker run --rm --network "container:$(docker compose ps -q "$1")" --read-only --cap-drop ALL \
    --security-opt no-new-privileges:true --entrypoint sh "$image_prom" -c "$2" >/dev/null 2>&1
}

conteneur=$(docker compose ps -q candidatures)
reseaux=$(docker inspect --format '{{range $nom, $_ := .NetworkSettings.Networks}}{{$nom}} {{end}}' "$conteneur" 2>/dev/null | xargs)
[ "$reseaux" = "homelab_metrics-candidatures homelab_sortie-candidatures homelab_web-candidatures" ]
verifier "candidatures sur ses trois réseaux seulement (trouvé : $reseaux)" $?
membres=$(docker network inspect --format '{{range .Containers}}{{.Name}} {{end}}' homelab_sortie-candidatures 2>/dev/null | xargs)
[ "$membres" = "homelab-candidatures-1" ]
verifier "sortie-candidatures : l'app seule (trouvé : $membres)" $?
[ "$(docker network inspect --format '{{.Internal}}' homelab_sortie-candidatures 2>/dev/null)" = "false" ]
verifier "sortie-candidatures n'est pas interne (c'est sa sortie)" $?

# La sortie : l'API des entreprises (HTTPS) et l'IMAP de Gmail (993), en TCP.
depuis candidatures 'nc -z -w 5 recherche-entreprises.api.gouv.fr 443 && nc -z -w 5 imap.gmail.com 993'
verifier "l'app joint l'API des entreprises (443) et l'IMAP de Gmail (993)" $?
for service in serveur-http prometheus grafana node-exporter; do
  depuis "$service" '! nc -z -w 3 1.1.1.1 443 && ! nc -z -w 3 recherche-entreprises.api.gouv.fr 443'
  verifier "$service n'a toujours aucune sortie vers Internet" $?
done

# Ce que le réseau de sortie, lui, bloque : les autres réseaux Docker (kv-go, serveur-http, Prometheus) et les
# services du PC sur 127.0.0.1 (par la passerelle de slirp4netns). Témoin : la sortie elle-même marche (plus haut).
depuis candidatures '! nc -z -w 3 10.213.36.2 6380 && ! nc -z -w 3 10.213.38.2 9101 && ! nc -z -w 3 10.213.37.3 9090 && ! nc -z -w 3 10.0.2.2 8000'
verifier "l'app ne joint ni kv-go, ni les métriques de serveur-http, ni Prometheus, ni les ports du PC sur 127.0.0.1" $?
# Limite connue (V1.3, mesurée le 10/12/2026, choix de Piotr) : par sa sortie, l'app joindrait aussi le réseau
# local (la box, le PC par le Wi-Fi ou par Tailscale). Seule sa règle l'en empêche : internal/pistes refuse
# toute adresse privée au moment de chaque connexion (testé, avec mutations). Un pare-feu réseau demanderait
# un service root : le noyau (ptrace_scope) interdit d'entrer sans root dans l'espace réseau de Docker rootless.

image=$(docker inspect --format '{{.Config.Image}}' "$conteneur" 2>/dev/null)
# V1.13 : la version attendue est celle de compose.yaml, pour que ce test survive aux mises à jour de l'app.
attendue=$(sed -n 's/^ *image: \(ghcr\.io\/piotrgc\/candidatures:.*\)$/\1/p' compose.yaml)
[ "$image" = "$attendue" ] && [[ $image == *@sha256:* ]]
verifier "candidatures tourne dans la version de compose.yaml, épinglée par digest (trouvé : ${image:-pas lancé})" $?
docker compose logs candidatures 2>/dev/null | grep -q "prêt sur"
verifier "l'app a démarré avec son adresse Gmail et son secret" $?

adresse=$(sed -n 's/^GMAIL_ADRESSE=//p' .env)
git check-ignore -q secrets/gmail_mot_de_passe && git check-ignore -q .env && [ -n "$adresse" ] && ! git grep -q -F "$adresse" -- . 2>/dev/null
verifier "l'adresse Gmail et son mot de passe ne sont dans aucun fichier suivi par Git" $?
[ "$(stat -c '%a' "$coffre"/gmail_mot_de_passe 2>/dev/null)" = "644" ] && [ "$(stat -c '%a' "$coffre")" = "700" ]
verifier "secret lisible par nobody (644), dans le coffre déverrouillé, fermé aux autres comptes (700)" $?

echo
echo "$echecs échec(s)."
exit "$echecs"
