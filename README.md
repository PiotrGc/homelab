# homelab

Mon homelab sous Arch Linux : Docker rootless, Caddy, Prometheus et Grafana, des alertes ntfy sur mon téléphone, et un accès par Tailscale sans aucun port ouvert sur la box. Les sauvegardes sont testées par une reconstruction complète depuis zéro.

```mermaid
flowchart LR
    phone["Téléphone (4G/5G)"] -- "Tailscale (WireGuard)" --> caddy["Caddy<br/>seule porte d'entrée"]
    caddy --> apps["serveur-http<br/>Candidatures"]
    caddy --> grafana["Grafana"]
    caddy --> ntfy["ntfy"]
    grafana --> prom["Prometheus"]
    prom --> apps
    prom --> kv["kv-go"]
    caddy -. "journal d'accès" .-> sonde["Sonde<br/>mini-SIEM"]
    prom --> sonde
    pc["le PC"] -- "DNS" --> racine["Racine<br/>résolveur DNS filtrant"]
    gardien["Gardien<br/>fichiers sensibles du PC"] -.-> sonde
    racine -.-> sonde
    prom --> racine
    prom --> am["Alertmanager"]
    am --> ntfy
    coffre["coffre<br/>secrets en mémoire"] -.-> apps
    coffre -.-> grafana
```

Le schéma complet, avec les réseaux Docker et les ports, est dans la section « Architecture ».

## Ce qui tourne
Mes projets, codés from scratch, chacun dans son dépôt avec son `Dockerfile` :

| Service | Version | Rôle |
|---|---|---|
| [serveur-http](https://github.com/PiotrGc/serveur-http) | `v1.2.1` | serveur HTTP/1.1 en Go, sans `net/http` : partage un dossier |
| [kv-go](https://github.com/PiotrGc/kv-go) | `v1.8` | serveur clé-valeur en Go, compatible avec le protocole Redis |
| [candidatures](https://github.com/PiotrGc/candidatures) | `v1.12.0` | app web en Go et SQLite : le suivi de mes candidatures |
| [racine](https://github.com/PiotrGc/racine) | `v0.11.0` | résolveur DNS filtrant en Go : celui de mon PC depuis le 27/12/2026 |
| [sonde](https://github.com/PiotrGc/sonde) | `v1.5.0` | mini-SIEM en Go : règles Sigma sur les journaux, alerte sur le téléphone |
| [portier](https://github.com/PiotrGc/portier) | `v0.4.0` | reverse proxy en Go, à l'essai à côté de Caddy, sur un port local |

Autour d'eux :

| Service | Version | Rôle |
|---|---|---|
| caddy | `2.11.9-alpine` | reverse proxy, seule porte d'entrée HTTP |
| prometheus | `v3.17.0` | mesures et règles d'alerte |
| node-exporter | `v1.13.1` | mesures du PC |
| grafana | `13.3.4` | tableaux de bord |
| alertmanager | `v0.35.1-distroless` | regroupe les alertes et les envoie à ntfy |
| ntfy | `v2.39.0` | notifications sur le téléphone |

Sur le PC, hors de Docker : [coffre](https://github.com/PiotrGc/coffre) (les secrets, en Rust), [Gardien](https://github.com/PiotrGc/gardien) (les fichiers sensibles qui changent) et [vigie](https://github.com/PiotrGc/vigie) (le tableau de bord du terminal).

Ce dépôt ne contient que la configuration. GitHub Actions la vérifie à chaque push : scripts, `compose.yaml`, Caddy, Prometheus et ses alertes, Alertmanager.

## Ce que j'ai appris
- Faire tourner Docker sans root, séparer les services sur des réseaux internes, et épingler chaque image par version ou par digest.
- Joindre mes services depuis le téléphone avec un reverse proxy et un VPN, sans exposer quoi que ce soit sur Internet.
- Superviser : Prometheus, Grafana, puis Alertmanager et ntfy pour être prévenu. Aucune donnée des clients n'entre dans les étiquettes des métriques, sinon un client pourrait faire tomber Prometheus.
- Une sauvegarde ne vaut que si on a testé la restauration. La reconstruction depuis zéro a trouvé un vrai bug : node-exporter prenait parfois l'adresse fixe de Caddy. Je l'ai corrigé avec `ip_range`.

## État
En service sur mon PC depuis le 04/12/2026, date de la première reconstruction complète depuis une sauvegarde (section 5). `scripts/verifier-tout.sh` contrôle ce qui tourne : 18 vérificateurs, 0 échec le 31/12/2026.

<details>
<summary>L'historique, version par version</summary>

- [x] **V0.0** : Docker en mode rootless sur Arch
- [x] **V0.1** : serveur-http dans une image `scratch` durcie (non root, système de fichiers en lecture seule, aucune capacité Linux)
- [x] **V0.2** : GitHub Actions construit l'image et la publie sur GHCR à chaque tag
- [x] **V0.3** : Docker Compose rassemble serveur-http et kv-go, avec un volume pour le journal AOF de kv-go
- [x] **V0.4** : Caddy en reverse proxy, seule porte d'entrée HTTP
- [x] **V0.5** : monitoring avec Prometheus, node-exporter et Grafana (configurés en fichiers)
- [x] **V0.6** : accès depuis le téléphone par Tailscale
- [x] **V1.0** : sauvegardes testées, et une reconstruction complète depuis zéro avec ce README
- [x] **V1.1** : les métriques de serveur-http et de kv-go dans Prometheus, et le tableau de bord « Apps » (validée le 05/12/2026, redémarrage compris)
- [x] **V1.2** : l'app [Candidatures](https://github.com/PiotrGc/candidatures), sur son propre site (Tailscale, port 8443), avec ses métriques et sa sauvegarde (validée le 09/12/2026 : téléphone en 5G, redémarrage compris)
- [x] **V1.3** : l'app Candidatures (v1.1) cherche des entreprises et range des brouillons Gmail, par une sortie Internet à elle seule (section 7)
- [x] **V1.4** : les alertes sur mon téléphone : un service tombé, un disque presque plein, une candidature à relancer (Alertmanager et ntfy, section 8 ; déployée le 12/12/2026)
- [x] **V1.5** : les secrets lus dans un coffre chiffré, déposés en mémoire au démarrage (`scripts/demarrer.sh`, section 9 ; validée le 13/12/2026, redémarrage du PC compris)
- [x] **V1.6** : les vérificateurs lisent les mots de passe dans le coffre, et `scripts/renouveler-ntfy.sh` change le compte et le jeton de ntfy (13/12/2026)
- [x] **V1.7** : devant Grafana, Caddy ne retire plus que le mot de passe du navigateur (« Basic ») : un jeton « Bearer » passe, pour [vigie](https://github.com/PiotrGc/vigie), le tableau de bord du terminal (17/12/2026)
- [x] **V1.8** : l'app Candidatures v1.4.0 (recherche rapide, 450 brouillons par jour, menu des Réglages, La bonne alternance), sa clé d'API dans le coffre (`coffre ajouter lba_cle`) (18/12/2026)
- [x] **V1.9** : l'app Candidatures v1.6.0, une seule recherche dans ses deux sources (La bonne alternance, puis l'annuaire) (testée par Piotr le 18/12/2026)
- [x] **V1.10** : l'app Candidatures v1.5.0 et son API pour [vigie](https://github.com/PiotrGc/vigie) (le jeton `candidatures_vigie_jeton`, dans le coffre) ; `scripts/creer-jeton-vigie.sh` recrée tout seul le compte de service Grafana de vigie quand son jeton est refusé
- [x] **V1.11** : maintenance : Grafana 13.3.3, serveur-http et kv-go v1.2.1 (Go 1.27.5), le jeton d'Alertmanager plus sur le disque (secret `ntfy_env`), et `verifier-v0.5.sh` et `verifier-v1.1.sh` n'effacent plus le volume de Grafana (donc le jeton de vigie) sans `--effacer-grafana` (verifier-v1.11.sh : 0 échec le 19/12/2026)
- [x] **V1.12** : l'app Candidatures v1.7.1 (Go 1.27.5 : les failles de Go 1.27.4 atteintes par le code sont corrigées) ; `verifier-v1.12.sh` (20/12/2026)
- [x] **V1.13** : maintenance : `restaurer.sh` lit la liste des secrets dans `compose.yaml` (il oubliait `candidatures_vigie_jeton`) et refuse avant de toucher aux volumes s'il en manque un ; `verifier-v1.3.sh`, `verifier-v1.8.sh` et `verifier-v1.10.sh` lisent la version attendue de Candidatures dans `compose.yaml`
- [x] **V1.14** : maintenance : `scripts/verifier-tout.sh` lance les vérificateurs encore valables et donne un résumé (ceux qui arrêtent ou modifient quelque chose : seulement avec `--avec-effets`) ; `verifier-v1.12.sh` lit la version de Candidatures dans `compose.yaml`, et `verifier-v1.5.sh` connaît le secret ajouté en V1.10
- [x] **V1.15** : kv-go v1.3 : si son journal ne s'écrit plus (disque plein), il refuse les écritures au lieu de perdre des données en silence ; `verifier-v1.1.sh` et `verifier-v1.11.sh` lisent sa version dans `compose.yaml` (`verifier-tout.sh` : 0 échec le 22/12/2026, après redémarrage du PC)
- [x] **V1.16** : l'app Candidatures v1.7.2 (la recherche de pistes repropose la page qui n'a pas été finie) ; `verifier-tout.sh --avec-effets` : 14 vérificateurs, 0 échec le 24/12/2026
- [x] **V1.17** : [Sonde](https://github.com/PiotrGc/sonde), mon mini-SIEM : il lit le journal d'accès de Caddy et le journal système, et une attaque fait sonner le téléphone (section 10) ; Caddy voit la vraie adresse des clients de Tailscale
- [x] **V1.18** : l'app Candidatures v1.8.0, installable sur l'iPhone et le PC ; kv-go v1.4, dont le journal en panne se voit dans Prometheus et alerte (`JournalKvGoEnPanne`) ; Sonde v1.0.0 (`verifier-v1.18.sh`)
- [x] **V1.19** : maintenance : ntfy v2.39.0, version de sécurité (un modèle de message pouvait faire tomber le serveur ; Go 1.27.5) ; aucun réglage à changer (`verifier-tout.sh` : 0 échec le 25/12/2026)
- [x] **V1.20** : maintenance : Grafana 13.3.4 et Prometheus v3.17.0, versions de sécurité ; Grafana n'essaie plus de télécharger des plugins au démarrage ; `verifier-v1.11.sh` lit toutes les versions dans `compose.yaml` ; `verifier-v1.2.sh`, `verifier-v1.4.sh` et `verifier-v1.8.sh` ne passent plus de secret en argument d'une commande ; `restaurer.sh` montre l'erreur de Compose au lieu de s'arrêter sans rien dire (déployée le 25/12/2026)
- [x] **V1.21** : [Racine](https://github.com/PiotrGc/racine) v0.7.0, mon résolveur DNS filtrant, sur `127.0.0.1:5300`, avec ses alertes, son tableau et son journal en mémoire (section 11) ; `scripts/brancher.sh` et `scripts/debrancher.sh` (le PC est branché dessus depuis le 27/12/2026) ; les vérificateurs v0.5, v1.1 et v1.4 lisent les cibles et les règles attendues dans les fichiers du dépôt
- [x] **V1.22** : Sonde v1.1.0 lit le journal de Racine : une fuite de données cachée dans des questions DNS fait sonner le téléphone (`verifier-v1.22.sh`)
- [x] **V1.23** : l'app Candidatures v1.10.0 : le texte d'une réponse s'affiche sur la fiche, lu dans Gmail à l'ouverture et jamais gardé (la v1.9.0, entre-temps, avait apporté le suivi automatique des mails)
- [x] **V1.24** : maintenance : GitHub Actions vérifie à chaque push les scripts, `compose.yaml`, la config de Caddy, de Prometheus et d'Alertmanager, et le test des alertes (`.github/workflows/verifier.yml`) ; `verifier-v1.2.sh` encode le mot de passe avant de l'envoyer
- [x] **V1.25** : la liste de blocage de Racine se met à jour seule chaque semaine (`systemd/racine-liste.timer`), et une alerte prévient si elle ne bouge plus depuis 10 jours (`verifier-v1.25.sh`) (installée le 27/12/2026)
- [x] **V1.26** : kv-go v1.5, qui réécrit son journal (`BGREWRITEAOF`, ou seul à partir de 64 Mio) : 1000 modifications d'une clé n'en prennent plus qu'une. Le mien est passé de 4,8 Mo à 71 octets, avec les mêmes données
- [x] **V1.27** : Sonde v1.2.0 lit le journal du [Gardien](https://github.com/PiotrGc/gardien) : une clé SSH, un service systemd ou un fichier du shell qui change fait sonner le téléphone (`verifier-v1.27.sh`) ; kv-go v1.6, où une petite valeur ne prend plus 1 Kio de mémoire
- [ ] **V1.28** : `scripts/essai-grenier.sh` essaie [Grenier](https://github.com/PiotrGc/grenier), mon outil de sauvegarde, à côté de la sauvegarde actuelle, sans la remplacer (section 4)
- [x] **V1.29** : `scripts/autoriser.sh` débloque un site bloqué à tort par Racine, sans la relancer (`verifier-v1.29.sh`, section 11)
- [x] **V1.30** : `autoriser.sh` refuse les noms accentués (en français, `[a-z]` les acceptait, et Racine n'aurait plus démarré) et dit combien de domaines il débloque ; les vérificateurs lisent de nouveau les métriques après un démarrage du PC (`dns_search`)
- [x] **V1.31** : kv-go v1.8, Candidatures v1.12.0 (le suivi des mails voit aussi les candidatures saisies à la main et les réponses venues d'un autre domaine) et Sonde v1.4.0 (Gardien arrêté, cron, autostart, PAM, `~/.ssh/rc`)
- [x] **V1.32** : Racine v0.11.0 : aucune ligne de son journal ne reste plus de 7 jours, et elle joint en IPv6 les serveurs sans IPv4 (si le réseau en a) ; cache de 16 Mo ; le fichier d'exceptions de la V1.29 est en service
- [x] **V1.33** : ce README remis à jour (services, versions, schémas) ; GitHub Actions refuse un tableau des versions différent de `compose.yaml`
- [x] **V1.34** : l'essai de Grenier (v0.8.0) range toutes les sauvegardes sous le même nom, et montre celles qui seraient en trop
- [x] **V1.35** : Sonde v1.5.0 comprend le signe de vie du Gardien, et une alerte part s'il se tait (`SondeGardienMuet`)
- [x] **V1.36** : [Portier](https://github.com/PiotrGc/portier) v0.4.0, mon reverse proxy, à l'essai à côté de Caddy sur `127.0.0.1:8003` ; `verifier-v1.36.sh` compare leurs réponses, service par service (section 12)
- [x] **V1.37** : un fichier sensible changé PC éteint fait enfin sonner le téléphone, au premier `demarrer.sh` (`scripts/renvoyer-gardien.py`, `verifier-v1.37.sh`)

</details>

## 1. Installer Docker en mode rootless (Arch Linux)
Le démon Docker tourne avec mon utilisateur, pas en root. Je ne m'ajoute **pas** au groupe `docker` : y être revient à être root sans mot de passe.

```sh
# Paquets officiels : le moteur, RootlessKit (le faux root du démon) et slirp4netns (le réseau des conteneurs).
sudo pacman -S --needed docker rootlesskit slirp4netns base-devel git

# Le démon root doit rester éteint. pacman ne l'active pas : cette ligne le garantit.
sudo systemctl disable --now docker.service docker.socket

# Le paquet AUR qui fournit les unités systemd « utilisateur ». Lire le PKGBUILD AVANT makepkg.
git clone https://aur.archlinux.org/docker-rootless-extras.git ~/aur/docker-rootless-extras
cd ~/aur/docker-rootless-extras && less PKGBUILD && makepkg -si && cd -

# Une plage de 65 536 UID et GID « subordonnés » : root dans un conteneur sera l'un d'eux sur l'hôte.
grep "^$USER:" /etc/subuid /etc/subgid \
  || sudo usermod --add-subuids 231072-296607 --add-subgids 231072-296607 "$USER"

# Le démon démarre avec ma session, et le « linger » lance cette session dès le boot.
systemctl --user enable --now docker.service
sudo loginctl enable-linger "$USER"

# Le client parle au démon rootless (le contexte est gardé dans ~/.docker, quel que soit le shell).
docker context create rootless --docker "host=unix://$XDG_RUNTIME_DIR/docker.sock"
docker context use rootless

# Les tests de passage : 0 échec attendu.
bash scripts/verifier-v0.0.sh
```

## 2. Lancer les services
`compose.yaml` lance les 11 services, tous durcis. Seuls Caddy, kv-go et Racine (V1.21) ont un port, publié sur `127.0.0.1` ; les autres ne sont joignables que par Caddy ou entre eux.

```sh
# Compose, et valkey pour son client valkey-cli (le service valkey reste éteint).
sudo pacman -S --needed docker-compose valkey

# Le dossier à partager : mettre son chemin absolu dans .env.
cp .env.example .env && nano .env

# Le mot de passe de serveur-http. Le fichier est lisible par « nobody » dans le conteneur (644), mais le
# dossier secrets/ est fermé aux autres comptes du PC (700).
mkdir -p secrets && chmod 700 secrets
openssl rand -hex 16 > secrets/serveur_http_password && chmod 644 secrets/serveur_http_password

# Le mot de passe du compte admin de Grafana, SANS retour à la ligne final (tr -d), pour qu'il n'en fasse pas partie.
openssl rand -hex 16 | tr -d '\n' > secrets/grafana_admin_password && chmod 644 secrets/grafana_admin_password

# Depuis la V1.5, ces fichiers vont ensuite dans le coffre (section 9), et « docker compose up -d » devient :
# bash scripts/demarrer.sh
docker compose up -d

# Les tests de passage de la version en cours : 0 échec attendu. Ils arrêtent puis relancent serveur-http.
# Le volume de Grafana n'est effacé puis recréé qu'avec --effacer-grafana (V1.11).
# (Chaque scripts/verifier-v*.sh vérifie l'état de SA version : verifier-v0.3.sh, d'avant Caddy, échoue depuis la V0.4.)
bash scripts/verifier-v0.5.sh
bash scripts/verifier-v1.1.sh                  # les métriques des apps et l'isolation de leurs réseaux

# Depuis la V1.14, tous les vérificateurs encore valables d'un coup, sans rien arrêter ni modifier (environ 20 s) :
bash scripts/verifier-tout.sh
```

- serveur-http, par Caddy : <http://127.0.0.1:8000> (n'importe quel nom d'utilisateur, le mot de passe de `secrets/serveur_http_password`).
- Grafana, par Caddy : <http://127.0.0.1:8000/grafana/> (compte `admin`, le mot de passe de `secrets/grafana_admin_password`). Le tableau de bord « Homelab » montre le processeur, la mémoire, le disque et le trafic de Caddy ; « Apps » montre l'intérieur de serveur-http (requêtes, durées, connexions, mots de passe) et de kv-go (commandes, clients, clés, mémoire face à `maxmemory`).
- kv-go : `valkey-cli -p 6380`.
- Les requêtes de Caddy : `docker compose logs -f caddy`.

`docker compose down` garde les données (kv-go, mesures de Prometheus, base de Grafana). **`docker compose down -v` les efface.**

Le tableau de bord et la source de données de Grafana sont des fichiers du dépôt (`grafana/`) : une modification faite dans l'interface est refusée. On change le JSON, puis `docker compose restart grafana`.

## 3. Accès depuis le téléphone (Tailscale)
Tailscale relaie Caddy en HTTPS sur mon tailnet, et seulement là : aucun port ouvert sur la box, pas de Funnel (qui publierait sur Internet).

```sh
# Le paquet officiel, son service au démarrage, et la connexion du PC à mon compte. --operator : mon
# utilisateur peut ensuite régler « tailscale serve » sans sudo.
sudo pacman -S --needed tailscale
sudo systemctl enable --now tailscaled
sudo tailscale up --operator="$USER"
# Dans la console Tailscale, onglet DNS : activer MagicDNS, puis HTTPS Certificates.

# L'adresse de Grafana : https://<nom du PC>.<tailnet>.ts.net/grafana/ dans .env (GRAFANA_ROOT_URL).
tailscale status --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["Self"]["DNSName"])'
docker compose up -d

# Le relais HTTPS vers Caddy, gardé par tailscaled après un redémarrage.
tailscale serve --bg http://127.0.0.1:8000

# Les tests côté PC : 0 échec attendu. Ceux du téléphone se font à la main (voir plus bas).
bash scripts/verifier-v0.6.sh
```

Depuis le téléphone, avec l'app Tailscale connectée au même compte : `https://<nom du PC>.<tailnet>.ts.net/` (le dossier partagé) et `/grafana/`. kv-go et Prometheus ne sont pas relayés.

Pour couper l'accès distant : `tailscale serve --https=443 off`.

Les tests du téléphone :
- en 4G, Wi-Fi coupé : le dossier s'ouvre (après le mot de passe), et `/grafana/` ouvre Grafana ;
- sur le Wi-Fi, **Tailscale coupé** : un scan de l'IP locale du PC (Fing, ou `nmap` depuis un autre appareil) ne trouve aucun port ouvert ;
- l'interface de la box : aucune redirection de port.

## 4. Sauvegarder et restaurer
`scripts/sauvegarder.sh` copie dans `backups/<date>/` la config locale (`.env` et `secrets/`, absents du dépôt) et les volumes : le journal AOF de kv-go, les mesures de Prometheus, la base de Grafana, et depuis la V1.2 la base et les pièces jointes de l'app Candidatures (copiées sans arrêter l'app, voir la section 7). Un fichier `SHA256SUMS` permet de vérifier les archives.

```sh
bash scripts/sauvegarder.sh                    # quelques secondes ; kv-go, Prometheus et Grafana s'arrêtent pendant la copie
bash scripts/restaurer.sh backups/<date>       # VIDE les volumes sauvegardés (celui de Candidatures aussi), les remplit avec la sauvegarde, puis relance tout
```

- La copie passe par un conteneur Alpine jetable, sans réseau et avec le seul droit utile (`DAC_READ_SEARCH` pour lire, `CHOWN`, `DAC_OVERRIDE` et `FOWNER` pour restaurer), car les fichiers des volumes appartiennent à `nobody`.
- La restauration vérifie d'abord les empreintes : une archive abîmée est refusée avant de toucher à quoi que ce soit. Elle ne remplace jamais un `.env` ou un secret déjà présent.
- **Depuis la V1.5**, la sauvegarde contient le coffre chiffré (`secrets/coffre.chiffre`), sans aucun secret en clair depuis le 13/12/2026, et la restauration demande le coffre déverrouillé (section 9).
- **Une sauvegarde contient les mots de passe.** `backups/` est ignoré par Git et fermé aux autres comptes (700). Elle reste sur ce PC : pour survivre à une panne du disque, en faire une copie chiffrée ailleurs, ci-dessous.

### La copie hors du PC
`scripts/copier-dehors.sh` chiffre une sauvegarde avec [age](https://age-encryption.org) et la pose sur une clé USB ou un disque externe, en un seul fichier `homelab-<date>.tar.age`.

```sh
sudo pacman -S --needed age
bash scripts/sauvegarder.sh
bash scripts/copier-dehors.sh /run/media/$USER/<clé>     # la dernière sauvegarde ; age demande la phrase de passe
```

- **La phrase de passe ne doit pas être seulement dans le coffre** : le coffre est dans la sauvegarde. La garder aussi hors du PC, avec le mot de passe maître du coffre (sur papier, par exemple). Sans elle, la copie est perdue.
- Le script redemande la phrase, relit la copie sur la clé, la déchiffre et la compare à la sauvegarde. Si elle diffère, il la supprime.
- Il refuse une destination sur le même disque que la sauvegarde (une clé pas montée, par exemple).
- Il n'efface jamais les vieilles copies. Sur une clé en FAT32, un fichier ne peut pas dépasser 4 Go : la formater en exFAT ou ext4.
- Vérifier une copie plus tard, sans rien restaurer : `age -d homelab-<date>.tar.age | tar -tf -` (une copie abîmée ou coupée donne une erreur).

### L'essai de Grenier (V1.28)
[Grenier](https://github.com/PiotrGc/grenier) coupe les fichiers en blocs, ne range chaque bloc qu'une fois et chiffre tout. Le script lui donne la dernière sauvegarde, relit son dépôt, restaure la copie à côté et la compare à l'originale. Il montre enfin, sans rien effacer, les sauvegardes qui seraient en trop en gardant les 7 dernières.

```sh
cd ~/code/grenier && bash scripts/conteneur.sh cargo build --release --locked   # construit le programme (v0.8.0 au moins)
cd ~/code/homelab && bash scripts/essai-grenier.sh                              # demande le mot de passe du dépôt
```

- **C'est un essai** : `backups/` et `copier-dehors.sh` restent les vraies sauvegardes. Rien n'y est modifié, et la copie restaurée est effacée à la fin.
- Le dépôt vit dans `~/.local/share/homelab/grenier`, sur le même disque : il ne protège pas d'une panne de ce disque. Mot de passe perdu, dépôt perdu.
- **Les archives sont des `.tar.gz`** : un petit changement au début change presque tout le reste du fichier compressé, donc deux sauvegardes partagent peu de blocs. L'essai donne les vrais chiffres.
- Il faut 2 Gio de mémoire libre, et la place d'une copie de plus dans `backups/` le temps de l'essai.

## 5. Reconstruire depuis zéro
Sur un PC neuf ou après une panne, avec une sauvegarde de la section 4. L'ordre compte : les dossiers et le tube de l'étape 5 doivent exister **avant** que Compose lance les conteneurs qui les montent.

Ce que la sauvegarde **ne contient pas**, à récupérer ailleurs : le mot de passe maître du coffre, la phrase de passe de la copie hors du PC et le contenu du dossier partagé (`DOSSIER_PARTAGE`).

```sh
# 1. Le dépôt, à cet endroit précis (l'étape 5 et COFFRE_FICHIER s'en servent), puis Compose, valkey et Python
#    (les scripts lisent du JSON avec python3).
sudo pacman -S --needed git docker-compose valkey python age
git clone https://github.com/PiotrGc/homelab ~/code/homelab && cd ~/code/homelab

# 2. Docker rootless : la section 1 en entier, depuis ~/code/homelab.

# 3. Le coffre : installer « coffre » (son README, « Installer »), puis dire où est son fichier.
#    Rien d'autre de la section 9 : ni coffre init, ni migrer-vers-coffre.sh. Les secrets reviennent à l'étape 6.
git clone https://github.com/PiotrGc/coffre ~/code/coffre && less ~/code/coffre/README.md
echo 'export COFFRE_FICHIER=$HOME/code/homelab/secrets/coffre.chiffre' >> ~/.zshrc
export COFFRE_FICHIER=$HOME/code/homelab/secrets/coffre.chiffre

# 4. La sauvegarde, déchiffrée depuis la clé USB ou l'autre disque dans backups/ (section 4, « La copie hors du PC »).
#    age demande la phrase de passe. S'il affiche une erreur, ne pas continuer avec ce dossier.
mkdir -p -m 700 backups
age -d /run/media/$USER/<clé>/homelab-<date>.tar.age | tar -xpf - -C backups

# 5. Ce que les conteneurs montent depuis le PC, et qui n'est ni dans le dépôt ni dans la sauvegarde :
#    - les deux dossiers vides par lesquels node-exporter mesure « / » et « /home » (V1.4) ;
sudo mkdir -p /srv/home && mkdir -p ~/.local/share/homelab/disque-home
#    - le journal système pour Sonde (V1.17). Mon compte doit être dans le groupe wheel, pour lire tout le journal.
systemctl --user enable --now ~/code/homelab/systemd/sonde-journal.service
systemctl --user enable --now ~/code/homelab/systemd/sonde-gardien.service   # et celui du Gardien (V1.27)
test -p "$XDG_RUNTIME_DIR/sonde/journald" && test -p "$XDG_RUNTIME_DIR/sonde/gardien" && echo "tubes prêts"
#    - la liste de blocage de Racine (V1.21), hors du dépôt. Sans elle, Racine refuse de démarrer.
git clone https://github.com/PiotrGc/racine ~/code/racine
bash ~/code/racine/scripts/mettre-a-jour-liste.sh ~/.local/share/homelab/racine
touch ~/.local/share/homelab/racine/exceptions.txt   # les sites débloqués (V1.29) : absent, elle refuse aussi
#      et sa mise à jour chaque semaine (V1.25).
systemctl --user link ~/code/homelab/systemd/racine-liste.service
systemctl --user enable --now ~/code/homelab/systemd/racine-liste.timer

# 6. La restauration, en deux passages. Le premier remet .env et le coffre, puis s'arrête (« Secret … absent »),
#    sans toucher aux volumes.
bash scripts/restaurer.sh backups/<date>
#    Si le dossier partagé n'est plus au même endroit : corriger DOSSIER_PARTAGE maintenant.
nano .env
coffre deverrouiller                           # je tape le mot de passe du coffre
bash scripts/restaurer.sh backups/<date>       # le second remplit les volumes et lance tout

# 7. Tailscale : la section 3, jusqu'à la commande qui affiche le nom du PC. Si ce nom a changé, corriger dans .env
#    GRAFANA_ROOT_URL et NTFY_BASE_URL (puis, sur l'iPhone, l'adresse du serveur : section 8).
nano .env

# 8. Les trois relais : serveur-http et Grafana, Candidatures, ntfy. Tailscale les garde après un redémarrage.
tailscale serve --bg http://127.0.0.1:8000
tailscale serve --bg --https=8443 http://127.0.0.1:8001
tailscale serve --bg --https=8444 http://127.0.0.1:8002

# 9. Relancer avec le .env corrigé. Le script vérifie aussi le jeton de vigie dans le Grafana restauré, et le recrée
#    s'il est refusé (section 9).
bash scripts/demarrer.sh

# 10. Les tests : 0 échec attendu. Avant, fermer les onglets du homelab. Avec --avec-effets, une alerte d'essai et une
#     fausse attaque arrivent sur le téléphone, et une sauvegarde est faite.
bash scripts/verifier-tout.sh --avec-effets
valkey-cli -p 6380 DBSIZE                      # les clés de kv-go sont revenues
```

- **À ne pas relancer** : les `openssl rand` des sections 2 et 7, et `scripts/creer-ntfy.sh` (section 8). Tous les secrets, comptes de ntfy compris, sont dans le coffre restauré.
- **À la main, pour finir** : les tests du téléphone (sections 3 et 7), puis un redémarrage du PC, suivi de `bash scripts/demarrer.sh` et de `bash scripts/verifier-tout.sh`.

## 6. Mettre à jour une image
Chaque image est épinglée par version et par digest : rien ne change tant que je ne change pas `compose.yaml`.

```sh
bash scripts/sauvegarder.sh                    # d'abord une sauvegarde, pour pouvoir revenir en arrière
# La nouvelle version, et son digest (l'empreinte à mettre après « @ » dans compose.yaml) :
docker pull caddy:2.11.10-alpine && docker image inspect caddy:2.11.10-alpine --format '{{index .RepoDigests 0}}'
# Changer la ligne « image: » de compose.yaml, puis relancer ce seul service :
docker compose up -d caddy
bash scripts/verifier-v0.6.sh && bash scripts/verifier-v0.5.sh && bash scripts/verifier-v1.1.sh && bash scripts/verifier-v1.2.sh
```

- Pour serveur-http, kv-go et Candidatures : un tag `v*` dans leur dépôt fait publier l'image par la CI sur GHCR, puis on change leur version ici.
- En cas de problème : remettre l'ancienne version dans `compose.yaml`, `docker compose up -d`, et si les données ont changé de format, `bash scripts/restaurer.sh` avec la sauvegarde d'avant.

## 7. L'app Candidatures (V1.2)
Mon suivi de candidatures ([dépôt](https://github.com/PiotrGc/candidatures)). Elle a ses propres données (mes candidatures, mes CV) : elle est sur un site à part, une autre origine que serveur-http et Grafana.

```sh
# Son mot de passe : lisible par nobody dans le conteneur (644), dans secrets/ (700). Pour le lire : cat.
openssl rand -hex 16 > secrets/candidatures_password && chmod 644 secrets/candidatures_password
docker compose up -d

# Le relais HTTPS de son site, sur le port 8443, à côté de celui du 443 (gardé par tailscaled au redémarrage).
tailscale serve --bg --https=8443 http://127.0.0.1:8001

# Les tests côté PC : 0 échec attendu. Il crée puis supprime une candidature fictive, et fait une sauvegarde.
bash scripts/verifier-v1.2.sh
```

- L'app, depuis le PC : <http://localhost:8001> (`localhost` et pas `127.0.0.1` : son cookie de session est `Secure`, que les navigateurs n'acceptent en HTTP que pour `localhost`). Depuis le téléphone : `https://<nom du PC>.<tailnet>.ts.net:8443/`.
- Ses données (la base SQLite et les pièces jointes) sont dans le volume `candidatures-data`. `scripts/sauvegarder.sh` les copie **sans arrêter l'app** : l'app écrit elle-même une copie cohérente de sa base (`-copie-vers`, un `VACUUM INTO`), puis un conteneur jetable archive cette copie et les fichiers.
- Pour couper son accès distant : `tailscale serve --https=8443 off`.

### Les brouillons Gmail (V1.3)
L'app cherche des entreprises (l'API officielle `recherche-entreprises.api.gouv.fr`) et range des brouillons de candidature dans une adresse Gmail **dédiée**. **Elle n'envoie jamais de mail** : je relis et j'envoie depuis Gmail. Elle a pour ça une sortie Internet, par un réseau à elle seule (`sortie-candidatures`).

```sh
# 1. Créer l'adresse Gmail dédiée, activer sa validation en deux étapes, puis créer un mot de passe
#    d'application (myaccount.google.com/apppasswords). Le coller ici, à la main (16 lettres) :
nano secrets/gmail_mot_de_passe && chmod 644 secrets/gmail_mot_de_passe
# 2. L'adresse, dans .env (GMAIL_ADRESSE=…), puis relancer l'app.
nano .env && docker compose up -d candidatures
bash scripts/verifier-v1.3.sh
```

Dans l'app : Réglages, « Modèle de mail » (l'objet, le texte avec `{entreprise}`, le CV en PDF, 20 brouillons par jour au plus pour une adresse neuve), puis Candidatures, « Chercher des entreprises ».

Les tests du téléphone (à la main) :
- en 4G, Wi-Fi coupé : la connexion, l'ajout d'une candidature avec un PDF, puis le téléchargement de ce PDF ;
- `https://<nom du PC>.<tailnet>.ts.net/` (port 443) ne mène jamais à l'app ;
- après un redémarrage d'Arch : l'app et ses deux relais reviennent seuls, et `verifier-v1.2.sh` passe toujours.

## 8. Les alertes sur le téléphone (V1.4)
Prometheus évalue 7 règles (`prometheus/alertes.yml`), plus celles de Sonde (section 10) :
- **un service tombé** depuis 2 minutes ;
- **Racine tombée** depuis 1 minute, avec la commande pour rendre Internet au PC, et **sa liste de blocage absente** (V1.21) ou **vieille de 10 jours** (V1.25) ;
- **un disque presque plein** (« / » ou « /home » à 85 %) ;
- **le journal de kv-go en panne** : il refuse les écritures (V1.18) ;
- **des candidatures à relancer** (une notification par jour, de 9 h à 21 h).

Alertmanager les regroupe et les envoie à **ntfy**, qui les pousse sur mon iPhone. Le texte reste chez moi. ntfy.sh ne reçoit qu'un « réveil » avec l'identifiant du message : l'app vient chercher le vrai texte sur mon serveur, par Tailscale.

```sh
# 1. Une fois : le point de montage du disque /home pour node-exporter (deux dossiers vides), puis les comptes
#    de ntfy (je tape mon mot de passe ; le jeton d'Alertmanager est tiré au hasard).
sudo mkdir /srv/home && mkdir -p ~/.local/share/homelab/disque-home
bash scripts/creer-ntfy.sh
# 2. L'adresse de ntfy vue par le téléphone, dans .env : NTFY_BASE_URL=https://<pc>.<tailnet>.ts.net:8444
nano .env && docker compose up -d
# 3. Le relais HTTPS de ntfy, sur le port 8444 (gardé par tailscaled au redémarrage).
tailscale serve --bg --https=8444 http://127.0.0.1:8002
# 4. Les tests : 0 échec attendu. Ils envoient une alerte d'essai, qui arrive aussi sur le téléphone.
bash scripts/verifier-v1.4.sh
```

Sur l'iPhone :
1. Installer l'app **ntfy**.
2. Dans ses réglages, ajouter mon serveur (`NTFY_BASE_URL`) avec l'identifiant `piotr` et mon mot de passe, puis m'abonner au sujet `homelab`.
3. Pour des notifications sans son, comme mes autres apps : Réglages > Notifications > ntfy > Sons, coupé.

## 9. Coffre de secrets (V1.5)
Depuis la V1.5, les mots de passe ne sont plus lus en clair dans `secrets/`. Ils sont dans un coffre chiffré, `secrets/coffre.chiffre` (mon outil `coffre`, dépôt `~/code/coffre`). `coffre deverrouiller` les dépose **en mémoire** (un tmpfs) dans `/run/user/1000/coffre/` : dossier en 700, un fichier en 644 par secret, lisible par `nobody` dans les conteneurs. Compose les monte de là (`${XDG_RUNTIME_DIR}/coffre/<nom>` dans `compose.yaml`).

### Démarrer après un redémarrage du PC
```sh
bash scripts/demarrer.sh        # je tape le mot de passe du coffre
```
Au boot, Docker relance seul Caddy, kv-go, Prometheus, node-exporter, Sonde et Racine. **serveur-http, l'app Candidatures, Alertmanager, ntfy (depuis la V1.11) et Grafana attendent**, arrêtés : leur secret n'existe pas encore (essai V1.5 : `docker restart` refuse, « no such file or directory », et le conteneur reste arrêté ; confirmé après de vrais redémarrages du PC, le 25/12/2026). Pendant ce temps, **aucune alerte ne part** (Alertmanager est arrêté). `demarrer.sh` déverrouille le coffre, recrée ces cinq services (`--force-recreate`, voir plus bas), puis lance le reste.

### La migration (une fois)
```sh
# coffre installé : ~/code/coffre/README.md, « Installer » (TOUJOURS le binaire --release).
echo 'export COFFRE_FICHIER=$HOME/code/homelab/secrets/coffre.chiffre' >> ~/.zshrc && exec zsh
bash scripts/migrer-vers-coffre.sh   # crée le coffre s'il manque (mot de passe maître : 12 caractères au moins),
                                     # importe les 6 fichiers de secrets/ (ntfy.env devient ntfy_env)
bash scripts/demarrer.sh             # bascule les conteneurs sur le coffre
bash scripts/sauvegarder.sh          # une sauvegarde qui contient le coffre
bash scripts/verifier-v1.5.sh --deploye
```
`migrer-vers-coffre.sh` copie les fichiers dans un dossier temporaire en mémoire (700), les importe, puis les écrase et les supprime, même en cas d'erreur. **Il ne supprime pas les originaux de `secrets/`.** Je les ai supprimés à la main le 13/12/2026, avec les anciennes sauvegardes, après avoir changé tous ces mots de passe (ils avaient été en clair sur le disque).

### Ce qui change
- **`docker compose up -d` seul, coffre verrouillé, est refusé pour tout le projet** (« env file …/coffre/ntfy_env not found ») : passer par `scripts/demarrer.sh`. `docker compose ps`, `logs`, `exec`, `stop` et `start` marchent toujours.
- **Changer un secret** : `coffre ajouter <nom> --remplacer` (ou `coffre generer`), puis `bash scripts/demarrer.sh`.
- **Pourquoi `--force-recreate`** (essais V1.5) : `deverrouiller` pose chaque secret sous un nouveau fichier et écrase l'ancien de zéros ; un conteneur en marche, qui garde l'ancien fichier monté, y lit des zéros. Un simple `up -d` ne recrée rien (rien n'a changé dans `compose.yaml`), et `restart` remonte le chemin enregistré à la création (avant la migration : `./secrets/…`).
- **Sauvegarde** : `config.tar.gz` contient `secrets/coffre.chiffre`, et `sauvegarder.sh` marche aussi coffre verrouillé, sauf si Grafana tourne : il refuse alors (Grafana ne pourrait pas repartir sans son secret). **Restauration** : le coffre doit être déverrouillé ; sinon `restaurer.sh` s'arrête avant de toucher aux volumes (il a déjà remis `secrets/coffre.chiffre` s'il manquait) : `coffre deverrouiller`, puis le relancer.
- **Renouveler les secrets de ntfy** (V1.6) : `bash scripts/renouveler-ntfy.sh` fabrique un compte et un jeton neufs en mémoire et les remplace dans le coffre (jamais en clair sur le disque), puis `bash scripts/demarrer.sh`. `scripts/creer-ntfy.sh` (V1.4) ne sert plus : il écrit en clair dans `secrets/`.
- **V1.6 : les anciens `verifier-v*.sh` lisent les mots de passe dans le coffre déverrouillé** (`$XDG_RUNTIME_DIR/coffre/`), plus dans `secrets/`, qui ne garde que `coffre.chiffre` après la rotation. `verifier-v0.3.sh` et `verifier-v0.4.sh` ont des contrôles périmés depuis la V0.4 (ancien port de serveur-http, ports 8001 et 8002 ajoutés depuis) : ils échouaient déjà avant.

### Limites
- **Corrigé en V1.11 : les variables de ntfy étaient sur le disque.** En V1.5, Compose recopiait le contenu de `ntfy_env` (les hachages bcrypt des comptes, et **le jeton d'Alertmanager en clair**) dans la config du conteneur (`~/.local/share/docker/containers/<id>/config.v2.json`, et `docker inspect`). Depuis la V1.11, `ntfy_env` est un secret que ntfy lit à son démarrage (`entrypoint` dans `compose.yaml`) : rien sur le disque, mais ntfy attend `demarrer.sh` au boot.
- **`docker compose config` affiche ces variables**, jeton compris, dans le terminal (et son historique de défilement) : utiliser `docker compose config --no-env-resolution`.
- **Un conteneur garde l'ancien secret jusqu'à sa recréation**, et y lit des zéros si le secret a été remplacé : toujours `scripts/demarrer.sh` après un changement.
- **`coffre verrouiller` pendant que le homelab tourne casse le redémarrage automatique** : une app à secret qui plante ne revient plus seule (fichier absent), et celles qui relisent leur fichier y lisent des zéros. Ne verrouiller qu'après `docker compose down`.
- **Un swap sur disque** recevrait des pages du tmpfs : ce PC n'a que zram (`coffre deverrouiller` avertit sinon).

### Les jetons de vigie (V1.10)
[vigie](https://github.com/PiotrGc/vigie), le tableau de bord du terminal, lit deux jetons dans le coffre :

```sh
coffre generer candidatures_vigie_jeton   # une fois : 64 caractères au hasard, que l'app attend sur GET /api/relances
bash scripts/demarrer.sh                  # dépose les secrets, démarre ; recrée le jeton Grafana de vigie s'il est refusé
```

`scripts/creer-jeton-vigie.sh` (appelé par `demarrer.sh` quand Grafana refuse le jeton, ou à la main) se connecte à Grafana en admin, réutilise ou crée le compte de service `vigie` (rôle Viewer), révoque ses anciens jetons, en crée un, et le range dans le coffre sous `grafana_vigie_jeton`. Le jeton n'est jamais affiché ni écrit sur le disque. Il redemande le mot de passe du coffre une fois, et le vérifie avant de toucher aux jetons. Utile après tout volume Grafana recréé (`restaurer.sh`, un vérificateur qui l'efface).

## 10. Sonde, la détection d'attaques (V1.17)
[Sonde](https://github.com/PiotrGc/sonde) lit quatre journaux, y applique des règles au format Sigma (taguées ATT&CK), et compte ses détections pour Prometheus, qui alerte par ntfy. Le tableau « Sonde » est dans Grafana. Il est en lecture seule : il n'agit jamais.

| Journal | Comment il arrive |
|---|---|
| accès de Caddy | un fichier dans le volume `journal-caddy`, **en mémoire** (tmpfs, 64 Mo, trois fichiers de 10 Mo au plus) |
| journal système | un tube nommé, `$XDG_RUNTIME_DIR/sonde/journald`, rempli par `journalctl` sur le PC |
| questions DNS de Racine (V1.22) | le volume `journal-racine`, **en mémoire** (section 11) |
| fichiers sensibles qui changent, vus par le Gardien (V1.27) | un second tube, `$XDG_RUNTIME_DIR/sonde/gardien`, rempli par `tail` sur le PC |

En Docker rootless, aucun compte d'un conteneur n'a le droit de lire `/var/log/journal`. Le journal du Gardien, lui, n'est lisible que par mon compte. `journalctl` et `tail` tournent donc dans ma session, par deux petits services à installer une fois, sans sudo :
```sh
systemctl --user enable --now ~/code/homelab/systemd/sonde-journal.service
systemctl --user enable --now ~/code/homelab/systemd/sonde-gardien.service
docker compose up -d
bash scripts/verifier-v1.17.sh             # ne modifie rien
bash scripts/verifier-v1.17.sh --attaque   # une fausse attaque : l'alerte arrive sur le téléphone
bash scripts/verifier-v1.22.sh --tunnel    # une fausse fuite de données par DNS : pareil
bash scripts/verifier-v1.27.sh --temoin    # un faux service systemd, jamais lancé, posé puis retiré : pareil
```
Voir ce qui a été détecté, avec l'adresse et la page : `docker compose logs sonde`.

- **Si `sonde-journal` s'arrête**, Sonde ne voit plus le système : l'alerte « Sonde ne voit plus journald » part au bout de 2 minutes.
- **Un tunnel DNS** (V1.22) : 20 longs noms différents sous un même domaine en 5 minutes, comme un programme qui sort un fichier par morceaux. Le nom qui déclenche va dans la sortie de Sonde, donc sur le disque (`docker compose logs`) ; les autres noms, jamais.
- **Si le Gardien se tait** (V1.35) : il écrit un signe de vie toutes les 5 minutes. Après 11 minutes de silence, l'alerte « Le Gardien ne dit plus rien » part.
- **Si Racine s'arrête**, Sonde continue et l'attend. L'alerte `RacineTombee` prévient, pas `SondeAveugle` : le fichier est toujours là.
- **Un fichier changé pendant que Sonde ou le relais est arrêté n'alerte pas** (essayé) : le tube ne garde rien. Rien n'est perdu pour autant : le Gardien l'a dans son journal, et `systemctl --user restart gardien` renvoie à Sonde tout ce qui diffère encore de sa référence.
- **Un fichier changé PC éteint** (depuis Windows, par exemple) alerte au premier `demarrer.sh` (V1.37). Le Gardien le dit dès le démarrage, avant que la chaîne d'alerte marche : `scripts/renvoyer-gardien.py` redonne alors ses lignes à Sonde, une seule fois par changement. Sans `demarrer.sh`, pas d'alerte.
- **Après un changement voulu** (un service installé, `.zshrc` modifié), l'alerte part aussi. Refaire ensuite la référence : `bash ~/code/gardien/scripts/reference.sh` montre ce qui a changé et demande un « oui ».
- **Enlever le relais du Gardien** : retirer `-gardien` et son chemin de `compose.yaml`, puis `docker compose up -d sonde`, puis `systemctl --user disable --now sonde-gardien.service`. Dans l'autre ordre, l'alerte « Sonde ne voit plus gardien » part.
- **Mes propres gestes alertent aussi** : `sudo -s` ou trois mots de passe faux envoient une notification. C'est voulu.
- **`prometheus/sonde.yml` et `grafana/dashboards/sonde.json`** sont recopiés du dépôt de Sonde : les recopier à chaque nouvelle version.
- **Pas surveillé** : les accès à ntfy (port 8444). Son client peut mettre son mot de passe dans l'adresse (`?auth=`), qui finirait dans le journal.

## 11. Racine, le résolveur DNS (V1.21)
[Racine](https://github.com/PiotrGc/racine) trouve les adresses elle-même, en partant des serveurs racine, et répond « ce nom n'existe pas » pour les domaines malveillants ou publicitaires d'une liste. Elle écoute sur `127.0.0.1:5300`, en UDP et en TCP. Le tableau « Racine » est dans Grafana : des nombres seulement, jamais un nom de domaine.

```sh
# La liste de blocage (hagezi, GPL-3.0) : une fois à la main. Racine la recharge seule en 10 s environ.
bash ~/code/racine/scripts/mettre-a-jour-liste.sh ~/.local/share/homelab/racine
docker compose up -d
bash scripts/verifier-v1.21.sh             # ne modifie rien
bash scripts/verifier-v1.21.sh --panne     # arrête Racine 2 min environ : l'alerte arrive sur le téléphone
python3 -I scripts/demander.py example.org # une question à la main (ajouter --tcp pour l'autre chemin)
```

### La liste se met à jour seule (V1.25)
Une minuterie systemd de mon compte, sans sudo, lance le même script chaque lundi. PC éteint : elle rattrape à la prochaine ouverture de session.
```sh
systemctl --user link ~/code/homelab/systemd/racine-liste.service
systemctl --user enable --now ~/code/homelab/systemd/racine-liste.timer
systemctl --user start racine-liste.service                                # une première mise à jour, tout de suite
bash scripts/verifier-v1.25.sh                                             # ne modifie rien
systemctl --user disable --now racine-liste.timer racine-liste.service     # pour l'enlever
```
- **Une mauvaise liste ne remplace jamais la bonne** : vide, trop courte ou abîmée, elle est refusée et l'ancienne reste.
- **En cas d'échec** (pas de réseau), elle réessaie toutes les 15 minutes, quatre essais par jour au plus. Si le nombre de domaines ne change pas pendant 10 jours, l'alerte « La liste de Racine ne se met plus à jour » part. Détail : `journalctl --user -u racine-liste`.

### Un site bloqué à tort (V1.29)
```sh
touch ~/.local/share/homelab/racine/exceptions.txt   # une fois, avant le premier « up -d » (demarrer.sh le fait aussi)
docker compose up -d racine
bash scripts/autoriser.sh exemple.org                # exemple.org et ses sous-domaines, pris en compte en 10 s environ
bash scripts/verifier-v1.29.sh                       # ne modifie rien
```
- **Le fichier passe avant la liste de blocage**, et la mise à jour de chaque lundi n'y touche pas. Pour rebloquer un site, effacer sa ligne.
- **Le script dit combien de domaines de la liste il débloque** : `co.uk` en débloquerait plus de 4 000. Si c'est trop, effacer la ligne.
- **Passer par le script** : avec une ligne illisible, Racine garde l'ancien fichier tant qu'elle tourne, mais ne démarre plus ensuite.
- **Le site reste bloqué ?** Il mène peut-être à un autre domaine bloqué (un CNAME) : c'est celui-là qu'il faut autoriser. Et le navigateur garde parfois l'ancienne réponse quelques minutes.
- Le fichier dit quels sites je visite : il reste hors du dépôt. `sauvegarder.sh` ne le copie pas.

### Brancher le PC, et revenir en arrière
```sh
bash scripts/debrancher.sh --a-blanc   # le retour en arrière d'abord : lire ce qu'il ferait
bash scripts/brancher.sh --a-blanc     # les contrôles de départ, et les commandes, sans rien changer
bash scripts/brancher.sh               # demande le mot de passe sudo
bash scripts/debrancher.sh             # rend le DNS de la box, même sans Internet ou Docker arrêté
```
`brancher.sh` allume `systemd-resolved`, qui reçoit les questions des programmes et les pose à Racine (`systemd/racine-resolved.conf`). Il vérifie ensuite que les adresses se trouvent, que les questions passent bien par Racine, et que le tailnet, Candidatures et ntfy marchent encore. Si un contrôle échoue, il lance `debrancher.sh` tout seul.

- **Racine arrêtée = plus de DNS.** C'est voulu : aucune question ne part ailleurs en silence. L'alerte part au bout d'une minute et donne la commande de retour.
- **Les conteneurs ne passent pas par Racine** : Docker leur donne le DNS de la box, car `systemd-resolved` ne sait pas leur transmettre un serveur sur un autre port que 53.
- **Sans la liste, Racine refuse de démarrer.** `demarrer.sh` lui en donne alors une d'attente, d'un seul domaine : elle répond, et l'alerte « Racine ne bloque plus rien » réclame la vraie.
- **Son journal est mon historique de navigation** : il vit dans le volume `journal-racine`, en mémoire (32 Mo, deux fichiers de 10 Mo au plus, 7 jours au plus), et un redémarrage du PC l'efface. Sonde le lit (section 10).
- **Contre les fausses réponses**, Racine tire au hasard l'identifiant et le port source de chaque question. En Docker rootless, le paquet ressort par une autre socket : `scripts/port-source.py` mesure que son port reste imprévisible, et `verifier-v1.21.sh` le refait à chaque passage.

## 12. Portier, mon reverse proxy, à l'essai (V1.36)
[Portier](https://github.com/PiotrGc/portier) joint les mêmes services que Caddy, sur un port à lui : `http://notes.localhost:8003/` (et `/grafana/`), `http://candidatures.localhost:8003/` et `http://alertes.localhost:8003/`. **Caddy reste la vraie porte d'entrée** : Tailscale ne passe que par lui.

```sh
docker compose up -d --no-deps portier
bash scripts/verifier-v1.36.sh   # pose les mêmes questions à Caddy et à Portier ; n'envoie aucun mot de passe
docker compose rm -sf portier    # pour l'enlever ; puis retirer sa cible de prometheus/prometheus.yml, sinon une alerte part
```

- **Pas de WebSocket** : Grafana marche, mais ses mises à jour en direct (« Live ») échouent et laissent des 400 dans le journal de Portier.
- **Sonde ne lit pas son journal** (volume `journal-portier`, en mémoire). Seuls les programmes du PC peuvent le joindre.

## Architecture
```mermaid
flowchart LR
    phone["Téléphone (4G/5G)"] -- "Tailscale (WireGuard)" --> serve["tailscale serve (HTTPS)"]
    serve -- "127.0.0.1" --> caddy["Caddy"]
    caddy -- "/" --> http["serveur-http"]
    caddy -- "/grafana/" --> grafana["Grafana"]
    grafana --> prom["Prometheus"]
    prom --> node["node-exporter"]
    prom --> caddy
    prom -- "metrics-http :9101" --> http
    prom -- "metrics-kv :9121" --> kv
    cli["valkey-cli (sur le PC)"] -- "127.0.0.1:6380" --> kv["kv-go"]
    kv --- aof[("volume AOF")]
    serve -- ":8443 → 127.0.0.1:8001" --> caddy
    caddy -- "site :8081" --> cand["Candidatures"]
    prom -- "metrics-candidatures :9090" --> cand
    cand --- cdata[("volume candidatures-data")]
    prom -- "metrics-sonde :9102" --> sonde["Sonde"]
    caddy -. "journal-caddy (mémoire)" .-> sonde
    jctl["journalctl (sur le PC)"] -. "tube nommé" .-> sonde
    gardien["Gardien (sur le PC)"] -. "tube nommé" .-> sonde
    pc["le PC, par systemd-resolved"] -- "127.0.0.1:5300" --> racine["Racine"]
    racine -- "sortie-racine" --> dns["serveurs DNS, depuis la racine"]
    prom -- "metrics-racine :9153" --> racine
    nav["navigateur du PC"] -- "127.0.0.1:8003" --> portier["Portier (à l'essai)"]
    portier -. "les mêmes services que Caddy" .-> http
    racine -. "journal-racine (mémoire)" .-> sonde
    prom -- "alertes" --> am["Alertmanager"]
    am -- "notifications" --> ntfy["ntfy"]
    serve -- ":8444 → 127.0.0.1:8002" --> caddy
    caddy -- "site :8082" --> ntfy
    ntfy -. "réveil (identifiant seul)" .-> ntfysh["ntfy.sh → Apple"]
    backup -. "VACUUM INTO + tar" .-> cdata
    backup["scripts/sauvegarder.sh"] -. "tar" .-> aof
    gha["GitHub Actions"] --> ghcr[("GHCR")]
    ghcr -- "version épinglée" --> http
    ghcr -- "version épinglée" --> kv
```

Réseaux Docker : `front` (Caddy seul, pour publier son port), `back` (Caddy et serveur-http, interne), `monitoring` (Caddy, Prometheus, node-exporter, Grafana, interne), `default` (kv-go seul), et depuis la V1.1 un réseau interne par app pour ses métriques : `metrics-http` (Prometheus et serveur-http) et `metrics-kv` (Prometheus et kv-go). Depuis la V1.2, l'app Candidatures a les deux siens, internes : `web-candidatures` (avec Caddy) et `metrics-candidatures` (avec Prometheus). ntfy et Alertmanager (V1.4) ont `alertes`, `notifications` et `web-ntfy`, internes, et ntfy seul `sortie-ntfy`. Sonde (V1.17) n'a que `metrics-sonde`, interne. Racine (V1.21) a sa sortie à elle, `sortie-racine`, et `metrics-racine`, interne. Portier (V1.36) a son entrée, `web-portier`, et rejoint les réseaux des services que Caddy sert. Tout ce qui est publié l'est sur `127.0.0.1`.

## Choix de sécurité
- **Caddy croit l'en-tête `X-Forwarded-For`** (V1.17), mais seulement s'il vient d'une adresse privée. Ses ports ne sont que sur `127.0.0.1` : seuls Tailscale et les programmes du PC le joignent. Un programme du PC pourrait donc mentir sur son adresse dans le journal ; un client du téléphone, non.
- **Docker rootless** : le démon tourne avec mon utilisateur, pas en root. Un conteneur qui s'échappe n'obtient pas les droits root.
- **Le socket Docker n'est jamais exposé**, ni monté dans un conteneur ni sur le réseau. Aucun conteneur `privileged`, aucun `network_mode: host`.
- **Tous les ports sont publiés sur `127.0.0.1`.** Sous Linux, un port publié sur toutes les interfaces passe par les règles de Docker, avant celles du pare-feu de l'hôte.
- **Accès à distance par Tailscale seulement**, qui relaie vers `127.0.0.1`. Aucune redirection de port sur la box, et Tailscale Funnel n'est pas activé.
- **kv-go n'a pas de mot de passe**, donc il reste sur `127.0.0.1` et n'est jamais relayé par Tailscale.
- **Racine n'est jamais un résolveur ouvert** (V1.21) : son port n'est publié que sur `127.0.0.1`, en UDP comme en TCP, et jamais relayé par Tailscale. Un résolveur ouvert sert à attaquer d'autres gens.
- **Le nom de mon tailnet n'est pas dans le dépôt** : l'adresse de Grafana vient de `.env` (`GRAFANA_ROOT_URL`).
- **Aucun secret dans le dépôt** : ils vivent dans `secrets/` et `.env`, que Git ignore. Compose les lit avec ses `secrets:`. Depuis la V1.5, ils sont chiffrés (`secrets/coffre.chiffre`) et ne sont plus lus en clair que depuis la mémoire, `/run/user/1000/coffre/` (section 9). (Jusqu'à la V1.10, une exception : les variables de ntfy, recopiées sur le disque par Docker ; corrigé en V1.11.)
- **Images épinglées par version**, jamais `latest`. Les actions GitHub sont épinglées par leur SHA.
- **Réseaux séparés** : serveur-http est seul avec Caddy sur un réseau `internal` (aucune sortie vers Internet), le monitoring (Prometheus, node-exporter, Grafana) sur un autre réseau `internal` avec Caddy, et kv-go sur un troisième, que Caddy ne voit pas.
- **node-exporter sans privilège** : pas de `pid: host` ni de réseau de l'hôte. Il lit `/proc` et `/sys` du PC en lecture seule, et pour la taille du disque « / », seulement `/srv` (vide) : ni `/etc`, ni `/home`, ni `/run`, où vit le socket de Docker. Un montage non récursif de `/` est refusé par le noyau en rootless.
- **Grafana** : pas d'inscription ni d'accès anonyme, mot de passe admin lu dans un secret. Caddy retire l'en-tête `Authorization` (le mot de passe de serveur-http, renvoyé par le navigateur) avant Grafana.
- **Grafana et les fichiers partagés ont la même origine** (`/grafana/` et `/`). Un fichier HTML piégé dans le dossier partagé pourrait donc, en théorie, appeler l'API de Grafana avec ma session. serveur-http l'empêche : `nosniff` sur tout, `Content-Security-Policy: sandbox` sur les `.html` et `.svg` (les seuls types servis qui exécutent du script), et tout type inconnu est proposé au téléchargement. Séparer les origines (un port à part pour Grafana) reste possible plus tard.
- **Les métriques de Caddy** (`:2020`) n'écoutent que sur son adresse du réseau `monitoring` : serveur-http, sur `back`, ne peut pas les lire.
- **Les métriques des apps** (V1.1) n'ont pas de mot de passe. Chacune n'écoute que sur l'adresse de l'app dans son réseau de métriques (`-metrics-addr 10.213.38.2:9101` et `10.213.39.2:9121`) : ni le PC, ni Caddy (sur `back`), ni l'autre app ne les joignent. Prometheus, lui, n'écoute que sur son localhost et sur `monitoring` (`--web.listen-address`) : les apps, qui partagent un réseau avec lui, ne peuvent ni interroger son API ni joindre Grafana. Et kv-go n'écoute son port RESP que sur son adresse de `default` (`-bind 10.213.36.2`) : Prometheus ne lit que `/metrics`. Tout ça est vérifié par `scripts/verifier-v1.1.sh`, chaque essai « injoignable » avec un témoin qui, lui, doit passer.
- **L'app Candidatures a une origine à elle** (V1.2) : le port 8443 de Tailscale, et un site à part dans Caddy. Elle refuse tout formulaire venu d'une autre origine, Grafana compris. Son site n'écoute que sur son adresse de `web-candidatures` (Caddy), ses métriques que sur celle de `metrics-candidatures` (Prometheus) : ni serveur-http, ni kv-go, ni Grafana ne la joignent, et elle ne joint personne. Ses métriques ne contiennent que des motifs de routes, des codes, des durées et un nombre de candidatures.
- **Les alertes restent chez moi** (V1.4) : ntfy est privé (`deny-all`, un compte pour moi, un jeton pour Alertmanager, mots de passe hachés en bcrypt dans `secrets/`). Il n'est joint que par Caddy, sur `127.0.0.1:8002`, relayé par Tailscale. Sa seule sortie (`sortie-ntfy`, à lui seul) sert au réveil de l'iPhone : ntfy.sh ne reçoit que l'identifiant du message et l'empreinte de l'adresse du sujet, jamais son texte. Alertmanager n'a aucune sortie.
- **Aucune donnée des clients dans les étiquettes des métriques** (ni chemin, ni IP, ni clé) : une méthode HTTP ou une commande inconnue compte dans `OTHER` ou `unknown`. Sinon, un client pourrait créer des milliers de séries et faire tomber Prometheus.

## Limites connues
- **Derrière Caddy, serveur-http voit une seule IP : celle de Caddy.** Ses protections par IP valent donc pour tout le monde à la fois : 10 mauvais mots de passe en une minute bloquent aussi le bon pendant une minute (429), et Caddy garde au plus 8 connexions vers lui (la limite de serveur-http est de 10 par IP). Sans gravité tant que seuls mes appareils peuvent joindre Caddy.
- **node-exporter ne mesure ni le réseau ni les autres disques.** Sans le réseau de l'hôte, `/proc/net` décrit le réseau du conteneur : ces collecteurs sont coupés. Et seul « / » est mesuré, puisque node-exporter ne voit que `/srv`.
- **Prometheus joint encore le port principal de serveur-http** (8080, sur `metrics-http`) : serveur-http n'a pas d'option pour choisir son adresse d'écoute. Ce port demande le mot de passe.
- **La sortie Internet de l'app Candidatures joint aussi le réseau local** (la box, le PC par le Wi-Fi ou par Tailscale). Seule la règle de l'app l'en empêche : toute adresse privée est refusée au moment de chaque connexion. Un pare-feu réseau demanderait un service root : sans root, le noyau interdit d'entrer dans l'espace réseau de Docker rootless.
- **Sur l'iPhone, les alertes n'apparaissent qu'en ouvrant l'app ntfy** (constaté le 12/12/2026, app 1.7.0). Le serveur envoie bien le réveil à ntfy.sh, qui l'accepte, avec la bonne empreinte du sujet. Mais l'app n'affiche rien sur l'écran verrouillé, même réinstallée. Choix du 25/12/2026 : en rester là, et garder le sujet protégé par un mot de passe. Pour voir les alertes, ouvrir l'app.
- **Après un ajout au coffre, Alertmanager peut garder un jeton mal lu** (vu le 18/12/2026, après `coffre ajouter lba_cle` puis `demarrer.sh`) : chaque alerte échoue avec « invalid header field value for "Authorization" » dans ses journaux, et `verifier-v1.4.sh` le montre (l'alerte d'essai n'arrive pas). Le jeton du coffre était bon. Remède : `docker compose up -d --force-recreate alertmanager`.
- **Si Alertmanager ou ntfy tombent, aucune alerte ne part**, celle-là comprise : personne ne surveille le surveillant. Grafana et `verifier-v1.4.sh` le montrent.
- **Les heures de l'alerte de relance** sont en UTC (9 h-21 h à Paris en hiver, 10 h-22 h en été) : Prometheus n'a pas de fuseau horaire.
- **Les messages de ntfy vivent en mémoire** (12 h) : un redémarrage les efface. Les notifications déjà reçues restent sur le téléphone.
- **Le coffre de secrets** (V1.5) a ses propres limites : un redémarrage du PC qui demande mon mot de passe, `coffre verrouiller` à éviter pendant que le homelab tourne (section 9).
- **Racine ne vérifie pas les signatures DNSSEC**, et n'essaie l'IPv6 que si un serveur n'a pas d'IPv4 utilisable. Une app qui a son propre DNS chiffré, comme certains navigateurs, passe à côté d'elle.
- **Racine voit tout venir de la même adresse**, celle de Docker (`10.213.48.128`) : le port publié cache le vrai client. Sans gravité tant que seul le PC l'interroge, mais la règle « rafale de domaines bloqués », qui compte par client, compte donc tout le PC ensemble.
- **L'alerte « liste vieille » a besoin de mesures de plus de 10 jours**, et Prometheus n'en garde que 15. Après un PC éteint du 10e au 15e jour, elle se tait jusqu'à ce qu'il y en ait de nouveau.
- **Pas de métriques par conteneur** (cAdvisor) : il lui faudrait le socket de Docker, et souvent `privileged`.
