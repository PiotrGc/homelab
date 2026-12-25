#!/usr/bin/env python3
"""V1.21 : pose une question DNS (type A) à Racine et affiche le code de la réponse, puis les adresses.

python3 -I scripts/demander.py NOM [--tcp] [--a IP:PORT]      (par défaut : 127.0.0.1:5300, en UDP)

Utilisé par : scripts/brancher.sh et scripts/verifier-v1.21.sh. Le PC n'a ni dig ni drill, et resolvectl ne sait pas
interroger un autre port que 53. Code de sortie : 0 si le nom a au moins une adresse, 1 sinon.
"""
import argparse, os, socket, struct, sys

CODES = {0: "NOERROR", 2: "SERVFAIL", 3: "NXDOMAIN", 5: "REFUSED"}


def recevoir(prise, taille):
    """Lit exactement taille octets : en TCP, une réponse peut arriver en plusieurs morceaux."""
    donnees = b""
    while len(donnees) < taille:
        morceau = prise.recv(taille - len(donnees))
        if not morceau:
            raise OSError("connexion fermée trop tôt")
        donnees += morceau
    return donnees


def apres_nom(message, i):
    """La position qui suit le nom commençant en i (un pointeur de compression, 0xC0…, termine le nom)."""
    while message[i]:
        if message[i] >= 0xC0:
            return i + 2
        i += message[i] + 1
    return i + 1


options = argparse.ArgumentParser()
options.add_argument("nom")
options.add_argument("--tcp", action="store_true")
options.add_argument("--a", default="127.0.0.1:5300")
o = options.parse_args()
ip, port = o.a.rsplit(":", 1)

# En-tête : identifiant au hasard, « recherche récursive demandée », une question. Puis le nom, type A, classe Internet.
nom = b"".join(bytes([len(p)]) + p.encode() for p in o.nom.rstrip(".").split(".")) + b"\0"
question = os.urandom(2) + b"\1\0" + struct.pack(">HHHH", 1, 0, 0, 0) + nom + b"\0\1\0\1"
try:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM if o.tcp else socket.SOCK_DGRAM) as prise:
        prise.settimeout(10)
        prise.connect((ip, int(port)))
        # En TCP, chaque message est précédé de sa longueur sur deux octets.
        prise.sendall((struct.pack(">H", len(question)) if o.tcp else b"") + question)
        reponse = recevoir(prise, struct.unpack(">H", recevoir(prise, 2))[0]) if o.tcp else prise.recv(4096)
except OSError as erreur:
    print("PAS DE RÉPONSE :", erreur)
    sys.exit(1)
if reponse[:2] != question[:2]:
    print("RÉPONSE À UNE AUTRE QUESTION")
    sys.exit(1)

adresses, i = [], apres_nom(reponse, 12) + 4
for _ in range(struct.unpack(">H", reponse[6:8])[0]):
    i = apres_nom(reponse, i)
    genre, _, _, longueur = struct.unpack(">HHIH", reponse[i : i + 10])
    i += 10
    if genre == 1:
        adresses.append(".".join(map(str, reponse[i : i + 4])))
    i += longueur
print(CODES.get(reponse[3] & 15, reponse[3] & 15), *adresses)
sys.exit(0 if adresses else 1)
