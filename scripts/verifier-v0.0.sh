#!/usr/bin/env bash
# Tests de passage de la V0.0 : Docker tourne en mode rootless, et aucun démon root ne tourne à côté.
# À lancer sous Arch, avec son utilisateur normal (jamais avec sudo) : bash scripts/verifier-v0.0.sh
# Chaque test affiche OK ou ÉCHEC. Le code de sortie est le nombre d'échecs : 0 veut dire que tout passe.
set -u

echecs=0
# Calculés une fois ici : un $(…) dans les arguments de « verifier » remettrait $? à 0 avant qu'on le lise.
moi_uid=$(id -u)
moi_nom=$(id -un)

# verifier NOM CODE : affiche le résultat d'un test (CODE = le $? du test, 0 = réussi) et compte les échecs.
verifier() {
  if [ "$2" = "0" ]; then
    echo "OK     $1"
  else
    echo "ÉCHEC  $1"
    echecs=$((echecs + 1))
  fi
}

# Lancé avec sudo, $USER vaudrait root et tous les tests mentiraient.
if [ "$moi_uid" = "0" ]; then
  echo "À lancer sans sudo : le but est justement de tout faire sans root."
  exit 1
fi

# 1. Le démon annonce lui-même le mode rootless dans ses options de sécurité.
docker info --format '{{.SecurityOptions}}' 2>/dev/null | grep -q rootless
verifier "docker info contient « rootless »" $?

# 2. Le processus dockerd appartient à mon utilisateur. « ps -C » cherche par nom de commande.
#    On compare des UID et pas des noms : ps tronque les noms de plus de 8 caractères.
proprietaires=$(ps -o uid= -C dockerd | tr -d ' ' | sort -u)
[ "$proprietaires" = "$moi_uid" ]
verifier "dockerd tourne avec mon UID $moi_uid (trouvé : ${proprietaires:-aucun})" $?

# 3. Les unités système (celles de root) sont éteintes. « is-active » affiche une ligne par unité.
etat_root=$(systemctl is-active docker.service docker.socket | sort -u)
[ "$etat_root" = "inactive" ]
verifier "aucun démon Docker root (docker.service et docker.socket système : inactive)" $?

# 4. Le service utilisateur démarre avec la session ; et le « linger » démarre cette session dès le
#    boot, sans attendre que je me connecte. Les deux ensemble remplacent le test du redémarrage
#    (à faire aussi une fois pour de vrai).
[ "$(systemctl --user is-enabled docker.service 2>/dev/null)" = "enabled" ]
verifier "docker.service utilisateur activé au démarrage" $?
[ "$(loginctl show-user "$moi_nom" -p Linger --value 2>/dev/null)" = "yes" ]
verifier "linger activé (la session démarre sans connexion)" $?

# 5. Un vrai conteneur : télécharge l'image de test, l'exécute, puis la supprime (--rm).
#    hello-world est un conteneur jetable de test, pas un service du homelab : pas besoin de l'épingler.
docker run --rm hello-world 2>/dev/null | grep -q "Hello from Docker!"
verifier "docker run --rm hello-world affiche son message" $?

echo
echo "$echecs échec(s)."
exit "$echecs"
