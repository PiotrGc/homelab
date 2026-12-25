#!/usr/bin/env bash
# Restauration du homelab depuis une sauvegarde de scripts/sauvegarder.sh : bash scripts/restaurer.sh backups/<date>
# Utilisé par : moi, après une panne ou sur un PC neuf (section 5 du README, « Reconstruire depuis zéro »).
# - La config (.env, secrets/) n'est remise que si elle manque : jamais écrasée.
# - Les volumes sont VIDÉS, puis remplis avec la sauvegarde : leurs données actuelles sont perdues. Celui de
#   l'app Candidatures (V1.2) aussi, si la sauvegarde le contient : la copie de sa base y redevient la base.
# À la fin, il lance tout le homelab (docker compose up -d). Depuis la V1.5, le coffre doit être déverrouillé.
set -euo pipefail
cd "$(dirname "$0")/.."

ALPINE=alpine:3.24.4@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf
SERVICES=(kv-go prometheus grafana)
VOLUMES=(kv-go-data prometheus-data grafana-data)

dossier=${1:?Usage : bash scripts/restaurer.sh backups/<date>}
[ -f "$dossier/SHA256SUMS" ] || { echo "Pas de SHA256SUMS dans $dossier : ce n'est pas une sauvegarde."; exit 1; }
dossier=$(cd "$dossier" && pwd) # chemin absolu, pour le monter dans le conteneur jetable
# V1.2 : l'app Candidatures, si la sauvegarde la contient (celles d'avant la V1.2 ne l'ont pas).
if [ -f "$dossier/candidatures-data.tar.gz" ]; then
  SERVICES+=(candidatures)
  VOLUMES+=(candidatures-data)
fi

# 1. Une archive abîmée ou modifiée est refusée avant de toucher à quoi que ce soit.
(cd "$dossier" && sha256sum --check --quiet SHA256SUMS)
echo "Empreintes : OK"

# 2. La config. --skip-old-files : un fichier déjà là n'est pas remplacé. -p : les droits de l'archive sont
#    gardés tels quels (644 pour que nobody lise les secrets), sans le masque du shell (umask).
tar -xzpf "$dossier/config.tar.gz" --skip-old-files
chmod 700 secrets

# V1.5 : les secrets viennent du coffre (secrets/coffre.chiffre, remis ci-dessus), déposés en mémoire par
# « coffre deverrouiller ». Verrouillé, Compose ne crée aucun conteneur : on s'arrête AVANT de vider les volumes.
docker compose config --quiet || {
  echo "Coffre verrouillé ? Lance « coffre deverrouiller » (COFFRE_FICHIER=$PWD/secrets/coffre.chiffre), puis relance ce script." >&2
  exit 1
}

# V1.5 (relecture) : « config » ne vérifie aucun secret « file: » (ntfy_env compris depuis la V1.11) : ils ne sont vus
# qu'au démarrage. On les vérifie tous AVANT de vider les volumes. V1.13 : la liste est lue dans compose.yaml, comme
# dans demarrer.sh ; écrite à la main, elle avait oublié candidatures_vigie_jeton (V1.10).
mapfile -t secrets_compose < <(docker compose config --format json \
  | python3 -I -c 'import json,sys; print("\n".join(sorted(s["file"] for s in json.load(sys.stdin)["secrets"].values())))')
[ -n "${secrets_compose[0]:-}" ] || { echo "Aucun secret trouvé dans compose.yaml : volumes non touchés." >&2; exit 1; }
for f in "${secrets_compose[@]}"; do
  [ -f "$f" ] || {
    echo "Secret ${f##*/} absent du coffre déverrouillé : volumes non touchés. Coffre attendu : $PWD/secrets/coffre.chiffre" >&2
    exit 1
  }
done

# 3. Les conteneurs et les volumes sont créés sans être lancés (« --no-start ») : Compose crée les volumes
#    avec ses étiquettes, et les services qui écrivent dedans restent arrêtés pendant la copie.
projet=$(docker compose config | sed -n '1s/^name: //p')
# Le détail n'est montré que si Compose échoue : sans lui, set -e arrêtait le script sans rien dire.
sortie=$(docker compose up --no-start 2>&1) || { echo "$sortie" >&2; echo "Compose a échoué : volumes non touchés." >&2; exit 1; }
docker compose --progress quiet stop "${SERVICES[@]}"

for v in "${VOLUMES[@]}"; do
  # Le conteneur jetable vide le volume, puis y extrait l'archive. Il garde les propriétaires (nobody) et les
  # droits de l'archive. Les capacités, rien de plus : CHOWN (rendre les fichiers à nobody), DAC_OVERRIDE et
  # FOWNER (écrire et régler les droits dans les dossiers de nobody). Ni réseau, ni nouveau privilège.
  docker run --rm --network none --read-only --cap-drop ALL \
    --cap-add CHOWN --cap-add DAC_OVERRIDE --cap-add FOWNER --security-opt no-new-privileges \
    -v "${projet}_$v:/volume" -v "$dossier:/sauvegarde:ro" \
    "$ALPINE" sh -c 'find /volume -mindepth 1 -delete && tar -xzf "/sauvegarde/$1.tar.gz" -C /volume &&
      { [ "$1" != candidatures-data ] || mv /volume/sauvegarde.db /volume/candidatures.db; }' sh "$v"
  echo "Volume ${projet}_$v : restauré"
done

# 4. Tout le homelab repart avec les données restaurées.
docker compose up -d >/dev/null
echo "Homelab relancé. Vérifier : bash scripts/verifier-v0.6.sh, puis le README, section 5."
