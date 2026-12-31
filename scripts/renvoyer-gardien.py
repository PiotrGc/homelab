"""V1.37 : redonne à Sonde les changements que le Gardien a écrits depuis le démarrage du PC, avant « lab ».

Pourquoi : au démarrage, le Gardien dit ce qui a changé PC éteint, mais personne ne l'entend. Le relais
(systemd/sonde-gardien.service) attend que Sonde ouvre le tube, puis part de la fin du journal. Et même détectée,
l'alerte ne dure que 5 minutes : elle est souvent finie avant que « lab » lance Alertmanager.

Utilisé par : scripts/demarrer.sh, et scripts/verifier-v1.37.sh avec de faux fichiers.
    python3 -I scripts/renvoyer-gardien.py [JOURNAL TUBE MEMOIRE]

- Un changement déjà renvoyé ne l'est plus, sauf si le fichier a encore bougé depuis (sa date de changement, ctime).
  La mémoire contient des chemins de mes fichiers : elle est à moi seul (0600), hors du dépôt.
- Le signe de vie (« en_vie ») n'est jamais renvoyé : il doit venir du Gardien, au moment où il vit.
"""

import errno
import json
import os
import sys
import time

ETAT = os.path.expanduser("~/.local/state")
DEFAUT = [
    f"{ETAT}/gardien/gardien.log",
    f"{os.environ.get('XDG_RUNTIME_DIR', '')}/sonde/gardien",
    f"{ETAT}/homelab/gardien-renvoye.json",
]


def heure_du_demarrage():
    """L'heure du démarrage du PC, écrite comme dans le journal du Gardien (UTC) : les textes se comparent."""
    with open("/proc/stat") as f:
        secondes = next(int(l.split()[1]) for l in f if l.startswith("btime"))
    return time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(secondes))


def changements(journal, depuis):
    """Les changements écrits depuis cette heure : { ce qui le reconnaît d'un « lab » à l'autre : la ligne à envoyer }."""
    trouves = {}
    for fichier in (journal + ".1", journal):  # « .1 » : le journal vient peut-être de tourner
        if not os.path.exists(fichier):
            continue
        with open(fichier, encoding="utf-8", errors="replace") as f:
            for ligne in f:
                try:
                    d = json.loads(ligne)
                    if d["ts"] < depuis or d["action"] == "en_vie":
                        continue
                    chemin = d["chemin"]
                except (ValueError, KeyError, TypeError):
                    continue  # une ligne coupée au milieu : rien à en tirer
                try:
                    bouge = os.lstat(chemin).st_ctime_ns
                except OSError:
                    bouge = None  # supprimé, ou dans un dossier que je ne peux pas lire
                identite = json.dumps([{c: v for c, v in d.items() if c != "ts"}, bouge], sort_keys=True)
                trouves[identite] = ligne.rstrip("\n") + "\n"
    return trouves


def ouvrir(tube):
    """Ouvre le tube sans rester bloqué : 30 secondes au plus pour que Sonde soit là pour lire."""
    for _ in range(30):
        try:
            sortie = os.open(tube, os.O_WRONLY | os.O_NONBLOCK)
            os.set_blocking(sortie, True)
            return sortie
        except OSError as e:
            if e.errno not in (errno.ENXIO, errno.ENOENT):
                raise
            time.sleep(1)
    sys.exit("Sonde ne lit pas le tube du Gardien : rien n'est renvoyé. Voir « docker compose logs sonde ».")


def main():
    journal, tube, memoire = sys.argv[1:] or DEFAUT
    trouves = changements(journal, heure_du_demarrage())
    try:
        with open(memoire) as f:
            deja = set(json.load(f))
    except (OSError, ValueError):
        deja = set()  # première fois, ou mémoire abîmée : mieux vaut redire que taire
    a_dire = [ligne for identite, ligne in trouves.items() if identite not in deja]
    if a_dire:
        sortie = ouvrir(tube)
        for ligne in a_dire:
            os.write(sortie, ligne.encode())  # une ligne à la fois : elle ne se mélange pas à celles du relais
        os.close(sortie)
        print(f"Gardien : {len(a_dire)} changement(s) d'avant « lab » redonné(s) à Sonde.")

    # Écrite à côté puis renommée : une coupure ne laisse pas une mémoire à moitié écrite.
    os.makedirs(os.path.dirname(memoire), mode=0o700, exist_ok=True)
    neuf = os.open(memoire + ".neuf", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(neuf, "w") as f:
        json.dump(sorted(trouves), f)
    os.replace(memoire + ".neuf", memoire)


main()
