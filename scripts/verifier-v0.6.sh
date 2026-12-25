#!/usr/bin/env bash
# Tests de passage de la V0.6, côté PC : Tailscale relaie le homelab en HTTPS sur le tailnet seulement (pas de
# Funnel), kv-go n'y est pas joignable, et rien n'écoute sur le Wi-Fi.
# À lancer sous Arch, sans sudo, après « docker compose up -d » et « tailscale serve » : bash scripts/verifier-v0.6.sh
# Les tests du téléphone (4G, puis Wi-Fi sans Tailscale) se font à la main : liste dans le rapport V0.6.
# Ne relance ni n'arrête aucun service.
set -u
cd "$(dirname "$0")/.." || exit 1
# V1.6 : les mots de passe sont lus dans le coffre déverrouillé (scripts/demarrer.sh), plus dans secrets/,
# qui ne garde que le coffre chiffré.
coffre="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/coffre"

echecs=0

# verifier NOM CODE : affiche le résultat d'un test (CODE = le $? du test, 0 = réussi) et compte les échecs.
# Attention : aucun $(…) dans les arguments, il remettrait $? à 0 avant qu'on le lise.
verifier() {
  if [ "$2" = "0" ]; then echo "OK     $1"; else echo "ÉCHEC  $1"; echecs=$((echecs + 1)); fi
}

# Le nom du PC sur le tailnet (archlinux.<tailnet>.ts.net), son IP Tailscale et son IP sur le Wi-Fi.
statut=$(tailscale status --json 2>/dev/null)
hote=$(python3 -I -c 'import json,sys; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))' <<<"$statut" 2>/dev/null)
ip_ts=$(tailscale ip -4 2>/dev/null)
ip_lan=$(ip -4 -o addr show scope global | awk '$2 !~ /^(tailscale|docker|br-|veth)/ {print $4}' | cut -d/ -f1 | head -1)

# 1. Tailscale tourne, sans Tailscale SSH ni routes partagées : il ne donne accès qu'à ce qu'on relaie.
etat=$(python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(d["BackendState"])' <<<"$statut" 2>/dev/null)
[ "$etat" = "Running" ]
verifier "Tailscale connecté (état : ${etat:-inconnu}, nom : ${hote:-inconnu})" $?
prefs=$(tailscale debug prefs 2>/dev/null \
  | python3 -I -c 'import json,sys; p=json.load(sys.stdin); print(p.get("RunSSH"), p.get("AdvertiseRoutes"), p.get("ExitNodeID") or "")' 2>/dev/null)
[ "$prefs" = "False None " ]
verifier "ni Tailscale SSH, ni routes partagées, ni nœud de sortie (trouvé : $prefs)" $?

# 2. Les relais : HTTPS sur 443 vers Caddy (127.0.0.1:8000), et depuis la V1.2 HTTPS sur 8443 vers le site de
#    l'app Candidatures (127.0.0.1:8001). Rien d'autre. Et Funnel (publication sur Internet) coupé.
relais=$(tailscale serve status --json 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin)
cibles = [h.get("Proxy") for web in (d.get("Web") or {}).values() for h in (web.get("Handlers") or {}).values()]
print(sorted((d.get("TCP") or {}).keys()), cibles, bool(d.get("AllowFunnel")))' 2>/dev/null)
# Depuis la V1.4, 8444 : ntfy.
[ "$relais" = "['443', '8443', '8444'] ['http://127.0.0.1:8000', 'http://127.0.0.1:8001', 'http://127.0.0.1:8002'] False" ]
verifier "tailscale serve : 443 → 8000, 8443 → 8001 et 8444 → 8002 seulement, Funnel coupé (trouvé : $relais)" $?
tailscale funnel status 2>/dev/null | grep -q "(tailnet only)"
verifier "tailscale funnel status : « tailnet only », rien sur Internet" $?

# 3. Par le tailnet, en HTTPS avec un certificat valide (curl le vérifie, sans -k) : le mot de passe est exigé,
#    et Grafana répond sous /grafana/.
code=$(curl -s -o /dev/null --max-time 10 -w '%{http_code}' "https://$hote/")
[ "$code" = "401" ]
verifier "https://<pc>.ts.net/ sans mot de passe : 401, certificat valide (reçu : $code)" $?
code=$(printf 'user = "piotr:%s"\n' "$(cat "$coffre"/serveur_http_password)" \
  | curl -s -K - -o /dev/null --max-time 10 -w '%{http_code}' "https://$hote/")
[ "$code" = "200" ]
verifier "https://<pc>.ts.net/ avec le mot de passe : 200 (reçu : $code)" $?
code=$(curl -s -o /dev/null --max-time 10 -w '%{http_code}' "https://$hote/grafana/api/health")
[ "$code" = "200" ]
verifier "https://<pc>.ts.net/grafana/ : Grafana répond (reçu : $code)" $?
redir=$(curl -s -o /dev/null --max-time 10 -w '%{redirect_url}' "https://$hote/grafana/")
[ "$redir" = "https://$hote/grafana/login" ]
verifier "Grafana renvoie vers sa connexion à l'adresse Tailscale (GRAFANA_ROOT_URL de .env)" $?

# 4. Seul le 443 répond sur l'IP Tailscale. kv-go (6380, sans mot de passe), les métriques des apps (9101, 9121,
#    depuis la V1.1) et le reste : refusés.
ouverts=""
for port in 22 80 2019 2020 3000 6380 8000 8080 9090 9100 9101 9121; do
  curl -s -o /dev/null --max-time 2 "http://$ip_ts:$port/"
  r=$?
  [ "$r" = 7 ] || [ "$r" = 28 ] || ouverts="$ouverts $port"
done
[ -z "$ouverts" ]
verifier "IP Tailscale : 22, 80, 2019, 2020, 3000, 6380, 8000, 8080, 9090, 9100, 9101, 9121 fermés (ouverts :${ouverts:- aucun})" $?

# 5. Rien n'écoute sur le Wi-Fi : chaque port ouvert du PC est soit sur 127.0.0.1 / ::1, soit sur l'interface de
#    Tailscale. Un port sur 0.0.0.0, [::] ou l'IP du Wi-Fi serait visible pour tout le réseau local.
# V1.21 : systemd-resolved, quand le PC est branché sur Racine, écoute sur 127.0.0.53%lo et 127.0.0.54 : toujours le PC seul.
exposes=$(ss -tlnH | awk '{print $4}' | grep -vE '^(127\.0\.0\.[0-9]+(%lo)?|\[::1\]):|%tailscale0:' | xargs)
[ -z "$exposes" ]
verifier "aucun port en écoute sur le Wi-Fi ni sur toutes les interfaces (trouvés : ${exposes:-aucun})" $?
# V1.14 : après une mise à jour du noyau sans redémarrage, ses modules ont disparu et ss n'affiche plus
# « %tailscale0 » : les ports de Tailscale échouent ici à tort. Le test reste strict, on dit seulement pourquoi.
[ -z "$exposes" ] || [ -d "/usr/lib/modules/$(uname -r)" ] \
  || echo "       (noyau mis à jour depuis le démarrage : redémarrer le PC, puis relancer ce test)"
ouverts=""
for port in 443 6380 8000; do
  curl -s -o /dev/null --max-time 2 "http://$ip_lan:$port/"
  r=$?
  [ "$r" = 7 ] || [ "$r" = 28 ] || ouverts="$ouverts $port"
done
[ -z "$ouverts" ]
verifier "IP Wi-Fi ($ip_lan) : 443, 6380, 8000 fermés (ouverts :${ouverts:- aucun})" $?

# 6. Le nom du tailnet ne part pas dans le dépôt public : il n'est que dans .env, ignoré par Git.
git check-ignore -q .env && ! git grep -q -F "$hote" -- . 2>/dev/null
verifier "le nom du tailnet n'est dans aucun fichier suivi par Git" $?

echo
echo "$echecs échec(s)."
exit "$echecs"
