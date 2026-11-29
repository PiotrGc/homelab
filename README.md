# homelab

Mon homelab Docker, sur mon PC sous Arch Linux. Il héberge mes projets d'infrastructure codés from scratch, [serveur-http](https://github.com/PiotrGc/serveur-http) (un serveur HTTP/1.1 en Go sans `net/http`) et [kv-go](https://github.com/PiotrGc/kv-go) (un serveur clé-valeur compatible avec le protocole Redis). Il les surveille, et je peux les joindre depuis mon téléphone sans ouvrir aucun port sur ma box.

Ce dépôt ne contient que la configuration : `compose.yaml`, `Caddyfile`, la config de Prometheus et de Grafana. Le code et le `Dockerfile` de chaque app vivent dans leur propre dépôt.

Projet d'apprentissage, pour maîtriser les outils du cloud : conteneurs, réseau, reverse proxy, CI/CD, monitoring, VPN.

## État
Le cadrage est fait et le plan est validé. La mise en place commence quand kv-go sera terminé.

- [ ] **V0.0** : Docker en mode rootless sur Arch
- [ ] **V0.1** : serveur-http dans une image `scratch` durcie (non root, système de fichiers en lecture seule, aucune capacité Linux)
- [ ] **V0.2** : GitHub Actions construit l'image et la publie sur GHCR à chaque tag
- [ ] **V0.3** : Docker Compose rassemble serveur-http et kv-go, avec un volume pour le journal AOF de kv-go
- [ ] **V0.4** : Caddy en reverse proxy, seule porte d'entrée HTTP
- [ ] **V0.5** : monitoring avec Prometheus, node-exporter et Grafana (configurés en fichiers)
- [ ] **V0.6** : accès depuis le téléphone par Tailscale
- [ ] **V1.0** : sauvegardes testées, et une reconstruction complète depuis zéro avec ce README

## Architecture prévue
```mermaid
flowchart LR
    phone["Téléphone (4G/5G)"] -- "Tailscale (WireGuard)" --> serve["tailscale serve (HTTPS)"]
    serve -- "127.0.0.1" --> caddy["Caddy"]
    caddy -- "/" --> http["serveur-http"]
    caddy -- "/grafana/" --> grafana["Grafana"]
    grafana --> prom["Prometheus"]
    prom --> node["node-exporter"]
    prom --> caddy
    cli["valkey-cli (sur le PC)"] -- "127.0.0.1:6380" --> kv["kv-go"]
    kv --- aof[("volume AOF")]
    gha["GitHub Actions"] --> ghcr[("GHCR")]
    ghcr -- "version épinglée" --> http
    ghcr -- "version épinglée" --> kv
```

## Choix de sécurité
- **Docker rootless** : le démon tourne avec mon utilisateur, pas en root. Un conteneur qui s'échappe n'obtient pas les droits root.
- **Le socket Docker n'est jamais exposé**, ni monté dans un conteneur ni sur le réseau. Aucun conteneur `privileged`, aucun `network_mode: host`.
- **Tous les ports sont publiés sur `127.0.0.1`.** Sous Linux, un port publié sur toutes les interfaces passe par les règles de Docker, avant celles du pare-feu de l'hôte.
- **Accès à distance par Tailscale seulement**, qui relaie vers `127.0.0.1`. Aucune redirection de port sur la box, et Tailscale Funnel n'est pas activé.
- **kv-go n'a pas de mot de passe**, donc il reste sur `127.0.0.1` et n'est jamais relayé par Tailscale.
- **Aucun secret dans le dépôt** : ils vivent dans `secrets/` et `.env`, que Git ignore. Compose les lit avec ses `secrets:`.
- **Images épinglées par version**, jamais `latest`. Les actions GitHub sont épinglées par leur SHA.
