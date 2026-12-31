#!/usr/bin/env python3
#
# Auteur       : Julien Bierme
# Fichier      : web_controller.py
# Description  : Micro-serveur HTTP/JSON durci avec cookie HMAC persistant
# Usage        : ./web_controller.py [-h|--help] [-v|--version] [PORT]
# Dependances  : fcntl, hashlib, hmac, http.cookies, json, os, subprocess, sys
#
################################################################################

# ------------------------------------ #
#    DEBUT      web_controller         #
# ------------------------------------ #

import fcntl
import hashlib
import hmac
import http.cookies
import json
import os
import signal
import subprocess
import sys
import time
import urllib.parse
import wsgiref.simple_server


# ---------------------------------------------------------------------------- #
# Initialisation                                                               #
# ---------------------------------------------------------------------------- #

VERSION = "1.4.0"
HOTE_ECOUTE = "127.0.0.1"
PORT_ECOUTE = 8080

DOSSIER_BASE = "/home/ansible/pve-controller"
DOSSIER_SCRIPTS = "/home/ansible/pve-controller/scripts"
DOSSIER_PUBLIC = "/home/ansible/pve-controller/web/public"
DOSSIER_ETAT = "/home/ansible/pve-controller/state"

FICHIER_STATUT = "/home/ansible/pve-controller/state/cluster_status.json"
FICHIER_MODE = "/home/ansible/pve-controller/state/current_mode.json"
FICHIER_JOB = "/home/ansible/pve-controller/state/running_job.json"
FICHIER_PROBE = "/home/ansible/pve-controller/state/probe_running.json"
FICHIER_LOG = "/home/ansible/pve-controller/state/last_action.log"
FICHIER_RC = "/home/ansible/pve-controller/state/last_action.rc"
FICHIER_SECRET = "/home/ansible/pve-controller/state/auth_secret.key"
FICHIER_VERROU = "/tmp/pve_controller_action.lock"

NOM_COOKIE = "pve_ctrl_auth"
DUREE_COOKIE_SEC = 31536000

MODES_VALIDES = ["eco_plus", "eco", "pve1", "pve2", "replication", "ha", "ceph"]
NOEUDS_VALIDES = ["pve1", "pve2", "all"]

ERR_USAGE = 64
ERR_FICHIER = 66
ERR_LOGICIEL = 70


# ---------------------------------------------------------------------------- #
# Classe WSGI silencieuse sur /login                                           #
# ---------------------------------------------------------------------------- #

class HANDLER_SANS_SECRET(wsgiref.simple_server.WSGIRequestHandler):
  def log_message(self, format, *args):
    TEXTE = format % args
    if "/login" in TEXTE:
      sys.stderr.write("[AUTH] Tentative /login (parametres masques)\n")
      return
    super().log_message(format, *args)


# ---------------------------------------------------------------------------- #
# Fonctions                                                                    #
# ---------------------------------------------------------------------------- #

# @description Affiche l'aide du script et quitte proprement
# @noargs
# @stdout Syntaxe et options du script
# @exitcode 0 Toujours OK
# @example
#   FN_AIDE()
def FN_AIDE():
  print("Usage : ./web_controller.py [-h|--help] [-v|--version] [PORT]")
  print("")
  print("Demarre le micro-serveur Web de controle Proxmox VE.")
  sys.exit(0)


# @description Arrete le script sur une anomalie avec un code de sortie precis
# @arg $1 int Code d'erreur a retourner
# @arg $2 string Message expliquant l'anomalie
# @stderr Message d'erreur
# @exitcode >0 Code d'erreur passe en argument
# @example
#   FN_ANOMALIE(ERR_FICHIER, "Dossier introuvable")
def FN_ANOMALIE(ERREUR, MESSAGE):
  sys.stderr.write(MESSAGE + "\n")
  sys.stderr.write("Fin anormale du script.\n")
  sys.exit(ERREUR)


# @description Lit la cle secrete d'authentification depuis auth_secret.key
# @noargs
# @return string Cle secrete ou chaine vide si absente
# @example
#   CLE = FN_LIRE_SECRET()
def FN_LIRE_SECRET():
  if not os.path.isfile(FICHIER_SECRET):
    return ""
  try:
    with open(FICHIER_SECRET, "r", encoding="utf-8") as FIC_KEY:
      return FIC_KEY.read().strip()
  except Exception:
    return ""


# @description Calcule la valeur attendue du cookie HMAC a partir du secret
# @arg $1 string Cle secrete
# @return string Empreinte hexadecimale HMAC-SHA256
# @example
#   JETON = FN_JETON_COOKIE(SECRET)
def FN_JETON_COOKIE(CLE_SECRETE):
  if not CLE_SECRETE:
    return ""
  return hmac.new(
    CLE_SECRETE.encode("utf-8"),
    b"pve-controller-cookie-v1",
    hashlib.sha256
  ).hexdigest()


# @description Verifie si la requete contient un cookie d'authentification valide
# @arg $1 dict Environnement WSGI de la requete
# @return bool True si le cookie est valide
# @example
#   AUTH_OK = FN_COOKIE_VALIDE(ENVIRON)
def FN_COOKIE_VALIDE(ENVIRON):
  CLE_SECRETE = FN_LIRE_SECRET()
  JETON_ATTENDU = FN_JETON_COOKIE(CLE_SECRETE)
  if not JETON_ATTENDU:
    return False

  BRUT_COOKIE = ENVIRON.get("HTTP_COOKIE", "")
  if not BRUT_COOKIE:
    return False

  COOKIES = http.cookies.SimpleCookie()
  try:
    COOKIES.load(BRUT_COOKIE)
  except Exception:
    return False

  if NOM_COOKIE not in COOKIES:
    return False

  VALEUR_RECUE = COOKIES[NOM_COOKIE].value
  return hmac.compare_digest(VALEUR_RECUE, JETON_ATTENDU)


# @description Lit un fichier JSON sans jamais planter en cas d'erreur
# @arg $1 string Chemin du fichier JSON
# @arg $2 dict Valeur par defaut si le fichier est absent ou invalide
# @return dict Contenu JSON parse ou valeur par defaut
# @example
#   DONNEES = FN_LIRE_JSON(FICHIER_STATUT, {})
def FN_LIRE_JSON(CHEMIN_FIC, DEFAUT):
  if not os.path.isfile(CHEMIN_FIC):
    return DEFAUT
  try:
    with open(CHEMIN_FIC, "r", encoding="utf-8") as FIC:
      return json.load(FIC)
  except Exception:
    return DEFAUT


# @description Ecrit un dictionnaire dans un fichier JSON de maniere atomique
# @arg $1 string Chemin du fichier cible
# @arg $2 dict Donnees a serialiser
# @return bool True si l'ecriture a reussi
# @example
#   FN_ECRIRE_JSON(FICHIER_JOB, INFOS_JOB)
def FN_ECRIRE_JSON(CHEMIN_FIC, DONNEES):
  CHEMIN_TMP = CHEMIN_FIC + ".tmp"
  try:
    with open(CHEMIN_TMP, "w", encoding="utf-8") as FIC:
      json.dump(DONNEES, FIC, indent=2)
    os.replace(CHEMIN_TMP, CHEMIN_FIC)
    return True
  except Exception:
    return False


# @description Verifie si un PID est reellement actif (hors processus zombie)
# @arg $1 int Numero de PID a verifier
# @return bool True si le processus tourne encore
# @example
#   ACTIF = FN_PID_ACTIF(1234)
def FN_PID_ACTIF(PID_VAL):
  if PID_VAL <= 0:
    return False
  try:
    PID_FINI, _ = os.waitpid(PID_VAL, os.WNOHANG)
    if PID_FINI == PID_VAL:
      return False
  except ChildProcessError:
    pass
  except Exception:
    pass

  CHEMIN_STAT = f"/proc/{PID_VAL}/stat"
  if not os.path.isfile(CHEMIN_STAT):
    return False
  try:
    with open(CHEMIN_STAT, "r", encoding="utf-8") as FIC_S:
      CONTENU_STAT = FIC_S.read()
    ETAT_PROC = CONTENU_STAT.split(")")[1].split()[0]
    if ETAT_PROC in ["Z", "X", "x"]:
      return False
    return True
  except Exception:
    return False


# @description Verifie si le verrou noyau /tmp/pve_controller_action.lock est pris
# @noargs
# @return bool True si un processus detient actuellement le verrou
# @example
#   OCCUPE = FN_VERROU_ACTIF()
def FN_VERROU_ACTIF():
  try:
    FIC_V = open(FICHIER_VERROU, "a+")
    try:
      fcntl.flock(FIC_V.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
      fcntl.flock(FIC_V.fileno(), fcntl.LOCK_UN)
      FIC_V.close()
      return False
    except BlockingIOError:
      FIC_V.close()
      return True
  except Exception:
    return False


# @description Reinitialise running_job.json si aucun processus ne tourne
# @noargs
# @return bool True si nettoyage effectue
# @example
#   FN_NETTOYER_VERROUS()
def FN_NETTOYER_VERROUS():
  ETAT_ACTUEL = FN_ETAT_TACHE()
  PID_ACT = int(ETAT_ACTUEL.get("pid") or 0)
  if FN_VERROU_ACTIF():
    MSG = "Un job est toujours actif"
    if PID_ACT > 0:
      MSG = f"Job actif (PID {PID_ACT} : {ETAT_ACTUEL.get('label')}). Utilisez 'Arreter le job' si bloque."
    return False, MSG
  JOB_VIDE = {
    "running": False,
    "action": "none",
    "label": "Verrous purges",
    "pid": 0,
    "started_at": 0,
    "elapsed_sec": 0,
    "exit_code": 0
  }
  FN_ECRIRE_JSON(FICHIER_JOB, JOB_VIDE)
  FN_ECRIRE_JSON(FICHIER_PROBE, {"running": False, "pid": 0, "finished_at": 0})
  return True, "Verrous orphelins purges."


# @description Interrompt proprement le groupe de processus du job en cours
# @noargs
# @return tuple (bool succes, str message)
# @example
#   OK, MSG = FN_ARRETER_TACHE()
def FN_ARRETER_TACHE():
  ETAT_ACTUEL = FN_ETAT_TACHE()
  PID_CIBLE = int(ETAT_ACTUEL.get("pid") or 0)
  if PID_CIBLE <= 0 or not FN_PID_ACTIF(PID_CIBLE):
    OK_CLEAN, MSG_CLEAN = FN_NETTOYER_VERROUS()
    if OK_CLEAN:
      return True, "Aucun job actif ; verrous orphelins nettoyes."
    return False, "Verrou tenu par une tache hors dashboard (timer systemd)."

  try:
    PGID_CIBLE = os.getpgid(PID_CIBLE)
    os.killpg(PGID_CIBLE, signal.SIGTERM)
  except ProcessLookupError:
    pass
  except PermissionError:
    return False, f"Permission refusee pour arreter PID {PID_CIBLE}."

  for _ in range(10):
    if not FN_PID_ACTIF(PID_CIBLE):
      break
    time.sleep(0.5)

  if FN_PID_ACTIF(PID_CIBLE):
    try:
      os.killpg(os.getpgid(PID_CIBLE), signal.SIGKILL)
    except Exception:
      pass
    time.sleep(0.5)

  if not os.path.isfile(FICHIER_RC):
    try:
      with open(FICHIER_LOG, "a", encoding="utf-8") as FIC_L:
        FIC_L.write("\n=== ACTION INTERROMPUE MANUELLEMENT (SIGTERM) ===\n")
      with open(FICHIER_RC, "w", encoding="utf-8") as FIC_R:
        FIC_R.write("143\n")
    except Exception:
      pass

  FN_NETTOYER_VERROUS()
  return True, f"Job PID {PID_CIBLE} interrompu et verrous liberes."


# @description Retourne l'etat exact de la tache en arriere-plan
# @noargs
# @return dict Informations sur la tache en cours ou terminee
# @example
#   ETAT_JOB = FN_ETAT_TACHE()
def FN_ETAT_TACHE():
  DEFAUT_JOB = {
    "running": False,
    "action": "none",
    "label": "Aucune action en cours",
    "pid": 0,
    "started_at": 0,
    "elapsed_sec": 0,
    "exit_code": 0
  }
  JOB_COURANT = FN_LIRE_JSON(FICHIER_JOB, DEFAUT_JOB)
  PID_COURANT = int(JOB_COURANT.get("pid") or 0)
  MAINTENANT = int(time.time())
  DEBUT = int(JOB_COURANT.get("started_at") or MAINTENANT)

  if JOB_COURANT.get("running"):
    if not os.path.isfile(FICHIER_RC) and FN_PID_ACTIF(PID_COURANT):
      JOB_COURANT["elapsed_sec"] = max(0, MAINTENANT - DEBUT)
      return JOB_COURANT

    CODE_SORTIE = 1
    if os.path.isfile(FICHIER_RC):
      try:
        with open(FICHIER_RC, "r", encoding="utf-8") as FIC_CODE:
          CODE_SORTIE = int(FIC_CODE.read().strip())
      except Exception:
        CODE_SORTIE = 1

    JOB_COURANT["running"] = False
    JOB_COURANT["exit_code"] = CODE_SORTIE
    JOB_COURANT["elapsed_sec"] = max(0, MAINTENANT - DEBUT)
    FN_ECRIRE_JSON(FICHIER_JOB, JOB_COURANT)

  return JOB_COURANT


# @description Retourne l'etat de la sonde periodique de conformite
# @noargs
# @return dict Etat {running: bool, elapsed_sec: int}
# @example
#   ETAT_PRB = FN_ETAT_PROBE()
def FN_ETAT_PROBE():
  PRB = FN_LIRE_JSON(FICHIER_PROBE, {"running": False, "pid": 0, "started_at": 0})
  PID_P = int(PRB.get("pid") or 0)
  if PRB.get("running") and FN_PID_ACTIF(PID_P):
    DEBUT_P = int(PRB.get("started_at") or int(time.time()))
    return {
      "running": True,
      "elapsed_sec": max(0, int(time.time()) - DEBUT_P)
    }
  return {"running": False, "elapsed_sec": 0}


# @description Retourne l'explication claire des effets du mode actif
# @arg $1 string Nom du mode actif
# @return dict Description detaillee des regles du mode
# @example
#   RESUME_MODE = FN_DECRIRE_MODE("eco_plus")
def FN_DECRIRE_MODE(MODE_ACTIF):
  DESCRIPTIONS = {
    "eco_plus": {
      "title": "Mode Eco +",
      "nodes_policy": "PVE1 a la demande, PVE2 eteint",
      "guests_policy": "Tous les CT/VM consolides sur PVE1 (onboot=1 actifs)",
      "replication_policy": "Suspendue (pvesr.timer arrete)",
      "ha_policy": "Desarmee (Watchdogs LRM en standby)",
      "auto_off_policy": "Active : PVE1 et ses CT s'eteignent si inactifs"
    },
    "eco": {
      "title": "Mode Eco",
      "nodes_policy": "PVE1 et PVE2 allumes ensemble ou eteints ensemble",
      "guests_policy": "CT/VM repartis sur leur serveur nominal (home-pveX)",
      "replication_policy": "Synchronisation ZFS avant chaque extinction",
      "ha_policy": "Desarmee (Watchdogs LRM en standby)",
      "auto_off_policy": "Active : PVE1 + PVE2 s'eteignent ensemble si inactifs"
    },
    "pve1": {
      "title": "Mode PVE1 Seul (24/7)",
      "nodes_policy": "PVE1 allume en permanence, PVE2 eteint",
      "guests_policy": "Tous les CT/VM consolides sur PVE1 (onboot=1 actifs)",
      "replication_policy": "Suspendue (pvesr.timer arrete)",
      "ha_policy": "Desarmee (Watchdogs LRM en standby)",
      "auto_off_policy": "Desactivee (PVE1 reste allume 24/7)"
    },
    "pve2": {
      "title": "Mode PVE2 Seul (24/7)",
      "nodes_policy": "PVE2 allume en permanence, PVE1 eteint",
      "guests_policy": "Tous les CT/VM consolides sur PVE2 (onboot=1 actifs)",
      "replication_policy": "Suspendue (pvesr.timer arrete)",
      "ha_policy": "Desarmee (Watchdogs LRM en standby)",
      "auto_off_policy": "Desactivee (PVE2 reste allume 24/7)"
    },
    "replication": {
      "title": "Mode Replication ZFS (24/7)",
      "nodes_policy": "PVE1 et PVE2 allumes en permanence",
      "guests_policy": "CT/VM repartis sur leur serveur nominal (home-pveX)",
      "replication_policy": "Active (timers ZFS pvesr automatiques)",
      "ha_policy": "Desarmee (Watchdogs LRM en standby)",
      "auto_off_policy": "Desactivee (Serveurs allumes 24/7)"
    },
    "ha": {
      "title": "Mode Haute Disponibilite (HA 24/7)",
      "nodes_policy": "PVE1 et PVE2 allumes en permanence",
      "guests_policy": "CT/VM repartis sur leur serveur nominal avec bascule",
      "replication_policy": "Active (pre-requis ZFS pour bascule HA)",
      "ha_policy": "Active (CRM et Watchdogs LRM armes sur tes ressources)",
      "auto_off_policy": "Desactivee (Haute disponibilite permanente)"
    },
    "ceph": {
      "title": "Mode Stockage Distribue CEPH + HA (24/7)",
      "nodes_policy": "PVE1 et PVE2 allumes en permanence",
      "guests_policy": "Disques deplaces sur Ceph RBD (stockage partage)",
      "replication_policy": "Remplacee par la replication synchrone Ceph (pvesr desactive)",
      "ha_policy": "Active sur stockage partage Ceph (bascule sans perte)",
      "auto_off_policy": "Desactivee (Cluster Ceph permanent)"
    }
  }
  DEFAUT_DESC = {
    "title": "Mode Non Defini",
    "nodes_policy": "Etat manuel",
    "guests_policy": "Placement actuel conserve",
    "replication_policy": "Selon configuration Proxmox",
    "ha_policy": "Selon configuration Proxmox",
    "auto_off_policy": "Desactivee"
  }
  return DESCRIPTIONS.get(MODE_ACTIF, DEFAUT_DESC)


# @description Verifie si l'etat reel du cluster correspond au mode selectionne
# @arg $1 string Mode selectionne (active_mode)
# @arg $2 dict Rapport complet du cluster (cluster_status.json)
# @return dict Objet {compliant: bool, maintenance_active: bool, reasons: list}
# @example
#   CONF = FN_VERIFIER_CONFORMITE("eco", RAPPORT_CLUSTER)
def FN_VERIFIER_CONFORMITE(MODE_ACTIF, CLUSTER):
  if MODE_ACTIF not in MODES_VALIDES or not CLUSTER:
    return {
      "compliant": False,
      "maintenance_active": False,
      "reasons": ["Aucun mode selectionne ou etat du cluster non releve"]
    }

  GUESTS = CLUSTER.get("guests") or {}
  BACKUPS = CLUSTER.get("backups") or {}
  TACHES_ACTIVES = GUESTS.get("active_tasks") or []
  RUNS_BKP = BACKUPS.get("recent_runs") or []

  BKP_EN_COURS = any(
    t.get("type") == "vzdump" for t in TACHES_ACTIVES
  ) or any(
    r.get("status") == "RUNNING" for r in RUNS_BKP
  )
  if BKP_EN_COURS:
    return {
      "compliant": True,
      "maintenance_active": True,
      "reasons": ["Sauvegarde Proxmox (vzdump) en cours"]
    }

  REACH = CLUSTER.get("reachability") or {}
  NOEUDS = REACH.get("nodes") or {}
  N1 = NOEUDS.get("pve1") or {}
  N2 = NOEUDS.get("pve2") or {}
  P1_ON = bool(N1.get("online"))
  P2_ON = bool(N2.get("online"))
  P1_PWR = bool(N1.get("online") or N1.get("ping"))
  P2_PWR = bool(N2.get("online") or N2.get("ping"))
  NB_ON = int(REACH.get("online_count") or 0)

  QUORUM = CLUSTER.get("quorum") or {}
  HA = CLUSTER.get("ha") or {}
  REPL = CLUSTER.get("replication") or {}
  LISTE_G = GUESTS.get("guests") or []

  ECARTS = []

  if NB_ON > 0:
    if not QUORUM.get("quorate"):
      ECARTS.append("Perte de Quorum sur le cluster Proxmox")
    if not QUORUM.get("pmxcfs_writable"):
      ECARTS.append("/etc/pve est en lecture seule (pmxcfs bloque)")

  if MODE_ACTIF == "eco_plus":
    if P2_PWR:
      ECARTS.append(
        "Le serveur PVE2 est allume alors que le mode ECO+ impose PVE2 eteint"
      )
    if P1_ON:
      if not GUESTS.get("all_consolidated_on_pve1", True):
        ECARTS.append("Des CT/VM sont encore sur PVE2 au lieu d'etre sur PVE1")
      if int(REPL.get("jobs_enabled") or 0) > 0:
        ECARTS.append(
          "La replication ZFS (pvesr) est active alors qu'elle doit etre suspendue"
        )
      if not HA.get("safe_to_shutdown_nodes", True):
        ECARTS.append("La Haute Disponibilite (HA) est armee en mode ECO+")

  elif MODE_ACTIF == "eco":
    if P1_PWR != P2_PWR:
      ECARTS.append(
        "En mode ECO, PVE1 et PVE2 doivent etre allumes ensemble ou eteints ensemble"
      )
    if NB_ON > 0:
      if not GUESTS.get("all_on_home_node", True):
        ECARTS.append(
          "Des CT/VM ne sont pas sur leur serveur nominal (tag home-pveX)"
        )
      if not HA.get("safe_to_shutdown_nodes", True):
        ECARTS.append("La Haute Disponibilite (HA) est armee en mode ECO")

  elif MODE_ACTIF == "pve1":
    if not P1_ON:
      ECARTS.append(
        "Le serveur PVE1 est eteint alors qu'il doit rester allume 24/7"
      )
    if P2_PWR:
      ECARTS.append(
        "Le serveur PVE2 est allume alors qu'il doit etre eteint en mode PVE1"
      )
    if P1_ON:
      if not GUESTS.get("all_consolidated_on_pve1", True):
        ECARTS.append("Des CT/VM ne sont pas consolides sur PVE1")
      if int(REPL.get("jobs_enabled") or 0) > 0:
        ECARTS.append("La replication ZFS est active alors que PVE2 est eteint")
      if not HA.get("safe_to_shutdown_nodes", True):
        ECARTS.append("La Haute Disponibilite (HA) est armee en mode PVE1")

  elif MODE_ACTIF == "pve2":
    if not P2_ON:
      ECARTS.append(
        "Le serveur PVE2 est eteint alors qu'il doit rester allume 24/7"
      )
    if P1_PWR:
      ECARTS.append(
        "Le serveur PVE1 est allume alors qu'il doit etre eteint en mode PVE2"
      )
    if P2_ON:
      if not GUESTS.get("all_consolidated_on_pve2", True):
        ECARTS.append("Des CT/VM ne sont pas consolides sur PVE2")
      if int(REPL.get("jobs_enabled") or 0) > 0:
        ECARTS.append("La replication ZFS est active alors que PVE1 est eteint")
      if not HA.get("safe_to_shutdown_nodes", True):
        ECARTS.append("La Haute Disponibilite (HA) est armee en mode PVE2")

  elif MODE_ACTIF == "replication":
    if not P1_ON or not P2_ON:
      ECARTS.append(
        "PVE1 et PVE2 doivent etre tous les deux allumes en mode Replication"
      )
    if NB_ON == 2:
      if not GUESTS.get("all_on_home_node", True):
        ECARTS.append(
          "Des CT/VM ne sont pas sur leur serveur nominal (tag home-pveX)"
        )
      if (
        int(REPL.get("jobs_configured") or 0) > 0
        and int(REPL.get("jobs_disabled") or 0) > 0
      ):
        ECARTS.append("Des jobs de replication ZFS sont suspendus")
      if not HA.get("safe_to_shutdown_nodes", True):
        ECARTS.append(
          "La Haute Disponibilite (HA) est armee alors que le mode est sans HA"
        )

  elif MODE_ACTIF == "ha":
    if not P1_ON or not P2_ON:
      ECARTS.append(
        "PVE1 et PVE2 doivent etre tous les deux allumes en mode HA"
      )
    if NB_ON == 2:
      if not GUESTS.get("all_on_home_node", True):
        ECARTS.append(
          "Des CT/VM ne sont pas sur leur serveur nominal (tag home-pveX)"
        )
      if (
        int(REPL.get("jobs_configured") or 0) > 0
        and int(REPL.get("jobs_disabled") or 0) > 0
      ):
        ECARTS.append("Des jobs de replication ZFS sont suspendus en mode HA")
      if not HA.get("quorum_ok", False):
        ECARTS.append("Le Quorum HA Manager n'est pas OK")
      if (
        int(HA.get("resources_configured") or 0) > 0
        and int(HA.get("resources_active") or 0) == 0
      ):
        ECARTS.append("Les ressources HA sont desarmees (etat ignored/stopped)")

  CEPH = CLUSTER.get("ceph") or {}
  if MODE_ACTIF == "ceph":
    if not P1_ON or not P2_ON:
      ECARTS.append(
        "PVE1 et PVE2 doivent etre tous les deux allumes en mode CEPH"
      )
    if NB_ON == 2:
      if not CEPH.get("running"):
        ECARTS.append("Les services Ceph (MON/MGR/OSD) sont arretes en mode CEPH")
      elif not CEPH.get("healthy"):
        ECARTS.append(
          f"Etat Ceph degrade : {CEPH.get('health')} "
          f"({CEPH.get('up_osds')}/{CEPH.get('num_osds')} OSD up)"
        )
      if CEPH.get("noout_set"):
        ECARTS.append("Le flag de maintenance Ceph 'noout' est encore actif")
      if not GUESTS.get("all_on_home_node", True):
        ECARTS.append(
          "Des CT/VM ne sont pas sur leur serveur nominal (tag home-pveX)"
        )
      if not HA.get("quorum_ok", False):
        ECARTS.append("Le Quorum HA Manager n'est pas OK en mode CEPH")
  elif CEPH.get("enabled"):
    if CEPH.get("running"):
      ECARTS.append(
        "Les services Ceph tournent encore alors que le mode actif est hors-CEPH"
      )
    if int(CEPH.get("guests_on_ceph_count") or 0) > 0:
      ECARTS.append(
        "Des CT/VM ont encore des disques sur Ceph en mode hors-CEPH"
      )

  if MODE_ACTIF in ["pve1", "pve2", "replication", "ha"] and NB_ON > 0:
    for INV in LISTE_G:
      if int(INV.get("onboot") or 0) == 1 and INV.get("status") != "running":
        ECARTS.append(
          f"CT/VM {INV.get('vmid')} ({INV.get('name')}) est eteint (onboot=1)"
        )

  return {
    "compliant": (len(ECARTS) == 0),
    "maintenance_active": False,
    "reasons": ECARTS
  }


# @description Construit la reponse JSON complete pour GET /api/status
# @noargs
# @return dict Etat consolide du cluster, mode, conformite, job et sonde
# @example
#   STATUT = FN_CONSTRUIRE_STATUT()
def FN_CONSTRUIRE_STATUT():
  RAPPORT_CLUSTER = FN_LIRE_JSON(FICHIER_STATUT, {})
  INFOS_MODE = FN_LIRE_JSON(
    FICHIER_MODE,
    {"active_mode": "unknown", "auto_shutdown_idle_enabled": False}
  )
  MODE_NOM = str(INFOS_MODE.get("active_mode") or "unknown")
  ETAT_JOB = FN_ETAT_TACHE()
  ETAT_PRB = FN_ETAT_PROBE()
  CONFORMITE = FN_VERIFIER_CONFORMITE(MODE_NOM, RAPPORT_CLUSTER)

  return {
    "ok": True,
    "server_time": int(time.time()),
    "active_mode": MODE_NOM,
    "mode_info": INFOS_MODE,
    "mode_summary": FN_DECRIRE_MODE(MODE_NOM),
    "mode_compliance": CONFORMITE,
    "job": ETAT_JOB,
    "probe_status": ETAT_PRB,
    "cluster": RAPPORT_CLUSTER
  }


# @description Lance un script Bash valide en arriere-plan avec suivi de log
# @arg $1 string Identifiant de l'action
# @arg $2 string Libelle humain de l'action
# @arg $3 list Liste des arguments de la commande a executer
# @return tuple (int code_http, dict reponse_json)
# @example
#   CODE, REP = FN_LANCER_SCRIPT("probe", "Audit", ["/chemin/probe.bash"])
def FN_LANCER_SCRIPT(ID_ACTION, LIBELLE, LISTE_CMD):
  ETAT_ACTUEL = FN_ETAT_TACHE()
  if ETAT_ACTUEL.get("running"):
    return 409, {
      "ok": False,
      "error": f"Une action est deja en cours : {ETAT_ACTUEL.get('label')}"
    }

  if FN_VERROU_ACTIF():
    return 409, {
      "ok": False,
      "error": "Une tache systeme (sonde, backup ou extinction) est en cours."
    }

  if os.path.exists(FICHIER_RC):
    try:
      os.remove(FICHIER_RC)
    except Exception:
      pass

  ENTETE_LOG = (
    f"=== [{time.strftime('%Y-%m-%d %H:%M:%S')}] DEMARRAGE : {LIBELLE} ===\n"
    f"Commande : {' '.join(LISTE_CMD)}\n\n"
  )
  with open(FICHIER_LOG, "w", encoding="utf-8") as FIC_L:
    FIC_L.write(ENTETE_LOG)

  CMD_SHELL = (
    "export PVE_LAUNCHED_BY_WEB=1 PYTHONUNBUFFERED=1 ANSIBLE_FORCE_COLOR=0; "
    + " ".join(LISTE_CMD)
    + f" >> {FICHIER_LOG} 2>&1; "
    + f"RC=$?; echo \"\" >> {FICHIER_LOG}; "
    + f"echo \"=== FIN DE L'ACTION (Code retour : $RC) ===\" >> {FICHIER_LOG}; "
    + f"echo $RC > {FICHIER_RC}"
  )

  PROC = subprocess.Popen(
    ["/bin/bash", "-c", CMD_SHELL],
    cwd=DOSSIER_BASE,
    start_new_session=True
  )

  NOUVEAU_JOB = {
    "running": True,
    "action": ID_ACTION,
    "label": LIBELLE,
    "pid": PROC.pid,
    "started_at": int(time.time()),
    "elapsed_sec": 0,
    "exit_code": None
  }
  FN_ECRIRE_JSON(FICHIER_JOB, NOUVEAU_JOB)

  return 200, {"ok": True, "job": NOUVEAU_JOB}


# @description Valide et execute une demande d'action POST /api/action
# @arg $1 dict Charge utile JSON envoyee par le navigateur
# @return tuple (int code_http, dict reponse_json)
# @example
#   CODE, REP = FN_TRAITER_ACTION({"action": "probe"})
def FN_TRAITER_ACTION(CHARGE_JSON):
  TYPE_ACTION = str(CHARGE_JSON.get("action") or "")

  if TYPE_ACTION == "clear_locks":
    NETTOYE, MSG = FN_NETTOYER_VERROUS()
    if not NETTOYE:
      return 409, {"ok": False, "cleared": False, "error": MSG}
    return 200, {"ok": True, "cleared": True, "message": MSG}

  if TYPE_ACTION == "stop_job":
    ARRETE, MSG = FN_ARRETER_TACHE()
    if not ARRETE:
      return 409, {"ok": False, "stopped": False, "error": MSG}
    return 200, {"ok": True, "stopped": True, "message": MSG}

  if TYPE_ACTION == "probe":
    CMD = [os.path.join(DOSSIER_SCRIPTS, "probe_cluster.bash")]
    return FN_LANCER_SCRIPT("probe", "Rafraichissement de la sonde", CMD)

  if TYPE_ACTION == "switch_mode":
    CIBLE_MODE = str(CHARGE_JSON.get("mode") or "")
    if CIBLE_MODE not in MODES_VALIDES:
      return 400, {"ok": False, "error": f"Mode invalide : {CIBLE_MODE}"}

    CMD = [os.path.join(DOSSIER_SCRIPTS, "switch_mode.bash"), CIBLE_MODE]
    if CHARGE_JSON.get("keep_running"):
      CMD.append("--keep-running")
    if CHARGE_JSON.get("force"):
      CMD.append("--force")
    elif CHARGE_JSON.get("allow_quorum_loss"):
      CMD.append("--allow-quorum-loss")

    LIB = f"Application du mode {CIBLE_MODE.upper()}"
    return FN_LANCER_SCRIPT(f"mode_{CIBLE_MODE}", LIB, CMD)

  if TYPE_ACTION == "wake_node":
    NOEUD = str(CHARGE_JSON.get("node") or "")
    if NOEUD not in NOEUDS_VALIDES:
      return 400, {"ok": False, "error": f"Noeud invalide : {NOEUD}"}
    CMD = [os.path.join(DOSSIER_SCRIPTS, "wake_node.bash"), NOEUD]
    return FN_LANCER_SCRIPT(f"wake_{NOEUD}", f"Reveil WoL de {NOEUD}", CMD)

  if TYPE_ACTION == "shutdown_node":
    NOEUD = str(CHARGE_JSON.get("node") or "")
    if NOEUD not in ["pve1", "pve2"]:
      return 400, {"ok": False, "error": f"Noeud invalide : {NOEUD}"}
    CMD = [os.path.join(DOSSIER_SCRIPTS, "shutdown_node.bash"), NOEUD]
    if CHARGE_JSON.get("stop_guests"):
      CMD.append("--stop-guests")
    if CHARGE_JSON.get("allow_quorum_loss") or CHARGE_JSON.get("force"):
      CMD.append("--allow-quorum-loss")
    return FN_LANCER_SCRIPT(f"shutdown_{NOEUD}", f"Extinction de {NOEUD}", CMD)

  if TYPE_ACTION == "wake_guest":
    VMID = str(CHARGE_JSON.get("vmid") or "")
    if not VMID.isdigit():
      return 400, {"ok": False, "error": f"VMID invalide : {VMID}"}
    CMD = [os.path.join(DOSSIER_SCRIPTS, "wake_and_start_guest.bash"), VMID]
    LIB = f"Demarrage intelligent du CT/VM {VMID}"
    return FN_LANCER_SCRIPT(f"wake_guest_{VMID}", LIB, CMD)

  if TYPE_ACTION == "daily_maintenance":
    CMD = [os.path.join(DOSSIER_SCRIPTS, "daily_maintenance.bash")]
    if CHARGE_JSON.get("force"):
      CMD.append("--force")
    LIB = "Maintenance complete (Replication ZFS + Backups vzdump)"
    return FN_LANCER_SCRIPT("daily_maintenance", LIB, CMD)

  return 400, {"ok": False, "error": f"Action inconnue : {TYPE_ACTION}"}


# @description Lit le fichier de journal d'execution pour GET /api/logs
# @noargs
# @return dict Etat du job et texte complet du journal
# @example
#   JOURNAUX = FN_LIRE_JOURNAUX()
def FN_LIRE_JOURNAUX():
  ETAT_JOB = FN_ETAT_TACHE()
  CONTENU_LOG = ""
  if os.path.isfile(FICHIER_LOG):
    try:
      with open(FICHIER_LOG, "r", encoding="utf-8", errors="replace") as FIC:
        CONTENU_LOG = FIC.read()
    except Exception:
      CONTENU_LOG = "Lecture du journal impossible."
  return {
    "ok": True,
    "job": ETAT_JOB,
    "log": CONTENU_LOG
  }


# @description Point d'entree WSGI traitant toutes les requetes HTTP
# @arg $1 dict Environnement WSGI de la requete
# @arg $2 function Callback WSGI start_response
# @return list Corps de la reponse HTTP encode en bytes
# @example
#   SERVEUR = wsgiref.simple_server.make_server(HOTE, PORT, FN_APPLICATION_WSGI)
def FN_APPLICATION_WSGI(ENVIRON, FN_REPONDRE):
  METHODE = ENVIRON.get("REQUEST_METHOD", "GET")
  CHEMIN = ENVIRON.get("PATH_INFO", "/")

  ENTETES_SEC = [
    ("X-Content-Type-Options", "nosniff"),
    ("X-Frame-Options", "DENY"),
    ("Cache-Control", "no-store, no-cache, must-revalidate")
  ]

  # 1. Enrolement unique d'un appareil par lien magique : /login?key=<SECRET>
  if METHODE == "GET" and CHEMIN == "/login":
    PARAMS = urllib.parse.parse_qs(ENVIRON.get("QUERY_STRING", ""))
    CLE_RECUE = (PARAMS.get("key") or [""])[0]
    CLE_SECRETE = FN_LIRE_SECRET()

    if CLE_SECRETE and hmac.compare_digest(CLE_RECUE, CLE_SECRETE):
      JETON = FN_JETON_COOKIE(CLE_SECRETE)
      COOKIE_HDR = (
        f"{NOM_COOKIE}={JETON}; Max-Age={DUREE_COOKIE_SEC}; "
        "Path=/; HttpOnly; Secure; SameSite=Strict"
      )
      FN_REPONDRE(
        "302 Found",
        ENTETES_SEC + [("Set-Cookie", COOKIE_HDR), ("Location", "/")]
      )
      return [b""]

    FN_REPONDRE("403 Forbidden", ENTETES_SEC + [("Content-Type", "text/plain")])
    return [b"403 Cle invalide"]

  # 2. Deconnexion explicite d'un appareil
  if METHODE == "GET" and CHEMIN == "/logout":
    COOKIE_VIDE = (
      f"{NOM_COOKIE}=; Max-Age=0; Path=/; HttpOnly; Secure; SameSite=Strict"
    )
    FN_REPONDRE(
      "200 OK",
      ENTETES_SEC + [
        ("Set-Cookie", COOKIE_VIDE),
        ("Content-Type", "text/plain; charset=utf-8")
      ]
    )
    return [b"Appareil deconnecte."]

  # 3. Controle obligatoire du cookie sur toutes les autres routes
  if not FN_COOKIE_VALIDE(ENVIRON):
    if CHEMIN.startswith("/api/"):
      FN_REPONDRE(
        "403 Forbidden",
        ENTETES_SEC + [("Content-Type", "application/json; charset=utf-8")]
      )
      return [b'{"ok": false, "error": "Authentification requise"}']
    FN_REPONDRE(
      "403 Forbidden",
      ENTETES_SEC + [("Content-Type", "text/plain; charset=utf-8")]
    )
    return [b"403 Acces refuse - Appareil non enrole"]

  if METHODE == "GET" and CHEMIN == "/api/status":
    CORPS = json.dumps(FN_CONSTRUIRE_STATUT()).encode("utf-8")
    FN_REPONDRE(
      "200 OK",
      ENTETES_SEC + [("Content-Type", "application/json; charset=utf-8")]
    )
    return [CORPS]

  if METHODE == "GET" and CHEMIN == "/api/logs":
    CORPS = json.dumps(FN_LIRE_JOURNAUX()).encode("utf-8")
    FN_REPONDRE(
      "200 OK",
      ENTETES_SEC + [("Content-Type", "application/json; charset=utf-8")]
    )
    return [CORPS]

  if METHODE == "POST" and CHEMIN == "/api/action":
    TYPE_CONTENU = ENVIRON.get("CONTENT_TYPE", "")
    if not TYPE_CONTENU.startswith("application/json"):
      FN_REPONDRE(
        "415 Unsupported Media Type",
        ENTETES_SEC + [("Content-Type", "application/json; charset=utf-8")]
      )
      return [b'{"ok": false, "error": "Content-Type application/json requis"}']

    try:
      TAILLE = int(ENVIRON.get("CONTENT_LENGTH") or 0)
    except ValueError:
      TAILLE = 0

    if TAILLE > 4096:
      FN_REPONDRE(
        "413 Payload Too Large",
        ENTETES_SEC + [("Content-Type", "application/json; charset=utf-8")]
      )
      return [b'{"ok": false, "error": "Requete trop volumineuse (max 4096 o)"}']

    try:
      BRUT = ENVIRON["wsgi.input"].read(TAILLE).decode("utf-8") if TAILLE else "{}"
      CHARGE = json.loads(BRUT)
    except Exception:
      CHARGE = {}

    CODE_HTTP, DICT_REP = FN_TRAITER_ACTION(CHARGE)
    TEXTE_HTTP = "200 OK" if CODE_HTTP == 200 else f"{CODE_HTTP} Error"
    CORPS = json.dumps(DICT_REP).encode("utf-8")
    FN_REPONDRE(
      TEXTE_HTTP,
      ENTETES_SEC + [("Content-Type", "application/json; charset=utf-8")]
    )
    return [CORPS]

  if METHODE == "GET":
    NOM_FIC = "index.html" if CHEMIN in ["/", "/index.html"] else CHEMIN.lstrip("/")
    if ".." not in NOM_FIC and "/" not in NOM_FIC:
      CHEMIN_COMPLET = os.path.join(DOSSIER_PUBLIC, NOM_FIC)
      if os.path.isfile(CHEMIN_COMPLET):
        TYPE_MIME = "text/html; charset=utf-8"
        if NOM_FIC.endswith(".css"):
          TYPE_MIME = "text/css; charset=utf-8"
        elif NOM_FIC.endswith(".js"):
          TYPE_MIME = "application/javascript; charset=utf-8"

        with open(CHEMIN_COMPLET, "rb") as FIC_STAT:
          CONTENU = FIC_STAT.read()
        FN_REPONDRE("200 OK", ENTETES_SEC + [("Content-Type", TYPE_MIME)])
        return [CONTENU]

  FN_REPONDRE("404 Not Found", ENTETES_SEC + [("Content-Type", "text/plain")])
  return [b"404 Ressource introuvable"]


# ---------------------------------------------------------------------------- #
# Traitement principal                                                         #
# ---------------------------------------------------------------------------- #

if "-h" in sys.argv or "--help" in sys.argv:
  FN_AIDE()

if "-v" in sys.argv or "--version" in sys.argv:
  print(f"web_controller.py version {VERSION}")
  sys.exit(0)

if len(sys.argv) > 1:
  if not sys.argv[1].isdigit():
    FN_ANOMALIE(ERR_USAGE, f"Port invalide : {sys.argv[1]}")
  PORT_ECOUTE = int(sys.argv[1])

if not os.path.isdir(DOSSIER_BASE):
  FN_ANOMALIE(ERR_FICHIER, f"Dossier {DOSSIER_BASE} introuvable")

os.makedirs(DOSSIER_ETAT, exist_ok=True)
os.makedirs(DOSSIER_PUBLIC, exist_ok=True)

print(f"Demarrage du serveur Web Proxmox Controller sur {HOTE_ECOUTE}:{PORT_ECOUTE}")
SERVEUR_HTTP = wsgiref.simple_server.make_server(
  HOTE_ECOUTE,
  PORT_ECOUTE,
  FN_APPLICATION_WSGI,
  handler_class=HANDLER_SANS_SECRET
)

try:
  SERVEUR_HTTP.serve_forever()
except KeyboardInterrupt:
  print("\nArret propre du serveur Web.")
  sys.exit(0)

# ---------------------------------------------------------------------------- #
#                                    FIN                                       #
# ---------------------------------------------------------------------------- #
