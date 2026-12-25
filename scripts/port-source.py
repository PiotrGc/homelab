#!/usr/bin/env python3
"""V1.21 : mesure si le port source des questions de Racine reste imprévisible une fois sorti de Docker rootless.

python3 -I scripts/port-source.py IP      lancé par scripts/verifier-v1.21.sh, qui prépare une Racine jetable

Une fausse réponse DNS doit deviner l'identifiant de la question ET son port source. En rootless, chaque question ressort
par une autre socket, ouverte sur le PC : c'est ce port-là qui compte. Ce programme joue donc le serveur DNS (IP:15353, une
adresse du PC) à qui la Racine jetable (127.0.0.1:15300) transmet ses questions, et note les ports qu'il voit arriver.
Code de sortie : 0 si les ports ont l'air tirés au hasard, 1 sinon.
"""
import os, socket, struct, sys, threading

QUESTIONS = 300
ip, ports = sys.argv[1], []
serveur = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
serveur.bind((ip, 15353))


def repondre():
    """Répond 192.0.2.1 (une adresse de documentation) à chaque question venue du PC, et retient son port."""
    while True:
        q, source = serveur.recvfrom(2048)
        if source[0] != ip:  # rien ne répond aux voisins du réseau local
            continue
        ports.append(source[1])
        reponse = struct.pack(">HHHIH", 0xC00C, 1, 1, 60, 4) + bytes([192, 0, 2, 1])
        fin = q.index(b"\0", 12) + 5  # la fin de la question : le nom, le type et la classe
        serveur.sendto(q[:2] + b"\x81\x80" + struct.pack(">HHHH", 1, 1, 0, 0) + q[12:fin] + reponse, source)


threading.Thread(target=repondre, daemon=True).start()
for n in range(QUESTIONS):
    # Un nom neuf à chaque fois : le cache de Racine répondrait à la place du serveur.
    nom = b"\x04%04d\x07example\x03org\0" % n
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as client:
        client.settimeout(3)
        client.sendto(os.urandom(2) + b"\1\0" + struct.pack(">HHHH", 1, 0, 0, 0) + nom + b"\0\1\0\1", ("127.0.0.1", 15300))
        try:
            client.recv(2048)
        except socket.timeout:
            break

# Au hasard sur la plage de Linux (28 232 ports), 300 tirages donnent un ou deux doublons, et presque jamais deux ports
# voisins de suite. Un compteur, ou un port fixe, échoue à au moins un de ces trois contrôles.
differents = len(set(ports))
voisins = sum(abs(a - b) <= 2 for a, b in zip(ports, ports[1:]))
etendue = max(ports, default=0) - min(ports, default=0)
print(f"{len(ports)} questions, {differents} ports différents, {voisins} voisins de suite, étendue {etendue}")
sys.exit(0 if len(ports) >= QUESTIONS and differents >= 290 and voisins <= 3 and etendue > 20000 else 1)
