#!/usr/bin/env bash
# Sauvegarde du homelab dans backups/<date>/ : la config locale (.env et secrets/, absents du dépôt) et les
# volumes (journal AOF de kv-go, mesures de Prometheus, base de Grafana, et depuis la V1.2 la base et les
# pièces jointes de l'app Candidatures), avec un fichier SHA256SUMS.
# Utilisé par : moi, à la main (section 4 du README), avant une mise à jour ou une reconstruction.
# Arrête kv-go, Prometheus et Grafana pendant la copie (quelques secondes) : une base copiée pendant qu'elle
# écrit peut être incohérente. Il relance ensuite ceux qui tournaient. Ne touche à rien d'autre.
# Attention : une sauvegarde contient les mots de passe. backups/ est ignoré par Git et fermé aux autres
# comptes (700). Elle reste sur ce PC : scripts/copier-dehors.sh en fait une copie
# chiffrée ailleurs (clé USB, autre disque).
set -euo pipefail
cd "$(dirname "$0")/.."

# Le conteneur jetable qui lit les volumes : Alpine, pour son tar. Épinglée par digest, comme les autres images.
ALPINE=alpine:3.24.4@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf
# Les services qui écrivent dans un volume, et leurs volumes (les clés de « volumes: » dans compose.yaml).
SERVICES=(kv-go prometheus grafana)
VOLUMES=(kv-go-data prometheus-data grafana-data)

# Les vrais noms des volumes sont préfixés par le nom du projet (« name: homelab » en tête de compose.yaml).
# V1.5 : --no-env-resolution, pour sauvegarder même coffre verrouillé (sans lui, Compose exige l'env_file de
# ntfy, qui n'existe qu'après « coffre deverrouiller »).
projet=$(docker compose config --no-env-resolution | sed -n '1s/^name: //p')
[ -n "$projet" ] || { echo "Nom du projet introuvable dans compose.yaml."; exit 1; }

# umask 077 : le dossier et les archives ne sont lisibles que par moi. Pas d'effet sur le contenu des
# archives : les droits des fichiers (644 pour les secrets lus par nobody) y sont gardés tels quels.
umask 077
mkdir -p backups
dossier="backups/$(date +%Y-%m-%d_%H%M%S)"
mkdir "$dossier"

# 1. La config locale, sans laquelle rien ne redémarre : le chemin du dossier partagé, l'adresse de Grafana,
#    les mots de passe (depuis la V1.5, le coffre chiffré secrets/coffre.chiffre ; les anciens fichiers en clair
#    tant qu'ils sont là). tar garde les droits de chaque fichier.
tar -czf "$dossier/config.tar.gz" .env secrets

# 2. Les volumes. On arrête d'abord ceux qui écrivent, et on note lesquels tournaient pour ne relancer
#    qu'eux. Le « trap » les relance même si une copie échoue en route.
actifs=$(docker compose ps --status running --services)
relancer=()
for s in "${SERVICES[@]}"; do grep -qx "$s" <<<"$actifs" && relancer+=("$s"); done
# V1.5 (relecture) : grafana monte un secret du coffre. Si son fichier n'est pas déverrouillé, l'arrêter
# pour la copie l'empêcherait de repartir (« no such file or directory ») : on refuse AVANT tout arrêt.
for s in "${relancer[@]}"; do
  if [ "$s" = grafana ] && [ ! -f "${XDG_RUNTIME_DIR:-/absent}/coffre/grafana_admin_password" ]; then
    echo "grafana tourne mais son secret n'est pas déverrouillé : lance scripts/demarrer.sh, puis sauvegarde." >&2
    exit 1
  fi
done
trap '[ ${#relancer[@]} -gt 0 ] && docker compose --progress quiet start "${relancer[@]}"' EXIT
docker compose --progress quiet stop "${SERVICES[@]}"

for v in "${VOLUMES[@]}"; do
  # Le conteneur jetable : volume monté en lecture seule, aucun réseau, système de fichiers en lecture seule.
  # Une seule capacité : DAC_READ_SEARCH, lire les fichiers de « nobody » même s'ils sont fermés (0700).
  # Son root est mon utilisateur sur le PC (rootless) : l'archive m'appartient.
  docker run --rm --network none --read-only --cap-drop ALL --cap-add DAC_READ_SEARCH \
    --security-opt no-new-privileges \
    -v "${projet}_$v:/volume:ro" -v "$PWD/$dossier:/sauvegarde" \
    "$ALPINE" tar -czf "/sauvegarde/$v.tar.gz" -C /volume .
done

# 3. L'app Candidatures (V1.2), qui continue de tourner. Sa base est copiée par l'app elle-même (-copie-vers :
#    VACUUM INTO, une copie cohérente même pendant une écriture), dans son volume. Puis on archive cette copie
#    et les pièces jointes, sans la base vivante ni ses fichiers -wal et -shm, et on efface la copie.
#    Les conteneurs jetables tournent en nobody, le propriétaire des fichiers : aucune capacité, aucun réseau.
#    L'archive sort sur la sortie standard, écrite par ce script (donc à moi, en 600).
vol_cand="${projet}_candidatures-data"
if docker volume inspect "$vol_cand" >/dev/null 2>&1; then
  image_cand=$(docker compose config --no-env-resolution --images candidatures) # V1.5 : voir « projet » plus haut
  jetable=(docker run --rm --network none --read-only --cap-drop ALL --security-opt no-new-privileges)
  # Une copie restée d'une sauvegarde interrompue empêcherait la nouvelle (l'app n'écrase jamais un fichier).
  "${jetable[@]}" --user 65534:65534 -v "$vol_cand:/volume" "$ALPINE" rm -f /volume/sauvegarde.db
  "${jetable[@]}" -v "$vol_cand:/data" "$image_cand" -db /data/candidatures.db -copie-vers /data/sauvegarde.db
  "${jetable[@]}" --user 65534:65534 -v "$vol_cand:/volume" "$ALPINE" sh -c \
    'tar -czf - -C /volume --exclude=./candidatures.db --exclude=./candidatures.db-wal --exclude=./candidatures.db-shm . && rm /volume/sauvegarde.db' \
    > "$dossier/candidatures-data.tar.gz"
fi

# 4. Les empreintes, pour que la restauration refuse une archive abîmée. Et un contrôle immédiat : chaque
#    archive doit se relire en entier.
(cd "$dossier" && sha256sum -- *.tar.gz > SHA256SUMS)
for f in "$dossier"/*.tar.gz; do tar -tzf "$f" >/dev/null; done

echo "Sauvegarde : $dossier"
du -h "$dossier"/* | sed 's/^/  /'
