#!/bin/bash
#
# Auteur       : Julien Bierme
# Fichier      : eco_idle_watcher.bash
# Description  : Verif periodique (1 min) et extinction auto Eco/Eco+ suivie UI
# Usage        : ./eco_idle_watcher.bash [-h|--help] [-v|--version] [--force]
# Dependances  : ansible-playbook, jq, flock, eco_idle_watcher.conf
#
################################################################################

# ------------------------------------ #
#    DEBUT      eco_idle_watcher       #
# ------------------------------------ #

# Dependances #
. /home/ansible/pve-controller/scripts/eco_idle_watcher.conf
. /home/ansible/pve-controller/scripts/job_tracker.inc.bash


# ---------------------------------------------------------------------------- #
# Initialisation                                                               #
# ---------------------------------------------------------------------------- #

OPTION=$1
INVENTAIRE="/home/ansible/pve-controller/inventory/hosts.yml"
MODE_COURANT=""
ALLOW_QUORUM_FLAG="true"
PVE1_ON=""
PVE2_ON=""
PVE1_IDLE=""
PVE2_IDLE=""
PVE1_BLK=""
PVE2_BLK=""
NB_PASSES=0
CODE_SHUT=0
CODE_SHUT_2=0

# Codes de sortie standards (sysexits)
ERR_USAGE=64
ERR_FICHIER=66
ERR_LOGICIEL=70


# ---------------------------------------------------------------------------- #
# Fonctions                                                                    #
# ---------------------------------------------------------------------------- #

# @description Affiche l'aide du script et quitte proprement
# @noargs
# @stdout Syntaxe et options du script
# @exitcode 0 Toujours OK
# @example
#   FN_AIDE
FN_AIDE()
{
  echo "Usage : ./eco_idle_watcher.bash [OPTIONS]"
  echo ""
  echo "Actualise la sonde toutes les minutes pour la conformite du mode,"
  echo "et eteint PVE1 (Eco+) ou PVE2+PVE1 ensemble (Eco) si inactifs."
  echo ""
  echo "Options :"
  echo "  -h, --help     Affiche cette aide"
  echo "  -v, --version  Affiche la version du script"
  echo "  --force        Ignore les delais de grace et le compteur de passes"
  exit 0
}

# @description Arrete le script sur une anomalie avec un code de sortie precis
# @arg $1 int Code d'erreur a retourner
# @arg $2 string Message expliquant l'anomalie
# @stderr Message d'erreur et date de fin
# @exitcode >0 Code d'erreur passe en $1
# @example
#   FN_ANOMALIE $ERR_FICHIER "Fichier introuvable"
FN_ANOMALIE()
{
  ERREUR=$1
  MESSAGE=$2

  echo "$MESSAGE" >&2
  echo "Fin anormale du script." >&2
  echo "*****$(date +'%Y-%m-%d %H:%M:%S')*****" >&2

  exit $ERREUR
}

# @description Eteint un noeud PVE en mode auto avec journalisation dashboard
# @arg $1 string Nom du noeud (pve1 ou pve2)
# @stdout Aucun (redirection vers last_action.log)
# @exitcode 0 Extinction reussie
# @example
#   FN_ETEINDRE_NOEUD_AUTO "pve1"
FN_ETEINDRE_NOEUD_AUTO()
{
  CIBLE_N=$1

  ansible-playbook -i $INVENTAIRE $FICHIER_PLAYBOOK_SHUTDOWN \
    -e "target_node=$CIBLE_N" \
    -e "stop_guests=true" \
    -e "allow_quorum_loss=$ALLOW_QUORUM_FLAG" >> $TRACK_FIC_LOG 2>&1
  return $?
}


# ---------------------------------------------------------------------------- #
# Traitement principal                                                         #
# ---------------------------------------------------------------------------- #

if [ "$1" = "-h" ] || [ "$1" = "--help" ]
then
  FN_AIDE
fi

if [ "$1" = "-v" ] || [ "$1" = "--version" ]
then
  echo "eco_idle_watcher.bash version $VERSION"
  exit 0
fi

if [ -n "$OPTION" ] && [ "$OPTION" != "--force" ] \
  && [ "$OPTION" != "--force-now" ]
then
  FN_ANOMALIE $ERR_USAGE "Option invalide : utilisez --force ou rien"
fi

if [ "$OPTION" = "--force" ] || [ "$OPTION" = "--force-now" ]
then
  MIN_UPTIME_AVANT_IDLE=0
  SEUIL_PASSES_IDLE=1
fi

[ -d $DOSSIER_BASE ] \
  || FN_ANOMALIE $ERR_FICHIER "Dossier $DOSSIER_BASE introuvable"

cd $DOSSIER_BASE || FN_ANOMALIE $ERR_FICHIER "Acces a $DOSSIER_BASE impossible"

# Verrou exclusif non-bloquant : si une action tourne, on passe son tour
exec 9>$FICHIER_VERROU_WATCHER
if ! flock -n 9
then
  echo "Une action est deja en cours, controle periodique reporte."
  exit 0
fi

# 1. Execution de la sonde periodique avec indicateur visible sur le dashboard
trap 'FN_TRACK_PROBE_FIN' EXIT
FN_TRACK_PROBE_DEBUT

ansible-playbook -i $INVENTAIRE $FICHIER_PLAYBOOK_AUDIT \
  -e "min_uptime_before_idle_sec=$MIN_UPTIME_AVANT_IDLE" \
  -e "min_grace_after_action_sec=$MIN_UPTIME_AVANT_IDLE" > /dev/null 2>&1
CODE_AUDIT=$?

FN_TRACK_PROBE_FIN
trap - EXIT

if [ $CODE_AUDIT -ne 0 ]
then
  FN_ANOMALIE $ERR_LOGICIEL "Echec de la sonde periodique"
fi

[ -f $FICHIER_MODE ] || exit 0

MODE_COURANT=$(jq -r '.active_mode' $FICHIER_MODE)
ALLOW_QUORUM_FLAG=$(jq -r '.allow_quorum_loss_used // true' $FICHIER_MODE)

if [ "$MODE_COURANT" != "eco_plus" ] && [ "$MODE_COURANT" != "eco" ]
then
  exit 0
fi

PVE1_ON=$(jq -r '.reachability.nodes.pve1.online' $FICHIER_ETAT)
PVE2_ON=$(jq -r '.reachability.nodes.pve2.online' $FICHIER_ETAT)
PVE1_IDLE=$(jq -r '.activity.pve1.idle_ready_for_shutdown' $FICHIER_ETAT)
PVE2_IDLE=$(jq -r '.activity.pve2.idle_ready_for_shutdown' $FICHIER_ETAT)
PVE1_BLK=$(jq -r '.activity.pve1.idle_blockers | join(" | ")' $FICHIER_ETAT)
PVE2_BLK=$(jq -r '.activity.pve2.idle_blockers | join(" | ")' $FICHIER_ETAT)

# 2. Mode ECO+ : extinction automatique de PVE1 seul
if [ "$MODE_COURANT" = "eco_plus" ]
then
  if [ "$PVE1_ON" != "true" ]
  then
    echo "0" > $FICHIER_COMPTEUR_PVE1
    exit 0
  fi

  if [ "$PVE1_IDLE" != "true" ]
  then
    echo "0" > $FICHIER_COMPTEUR_PVE1
    echo "[ECO+ pve1] Maintenu allume : $PVE1_BLK"
    exit 0
  fi

  NB_PASSES=0
  [ -f $FICHIER_COMPTEUR_PVE1 ] && NB_PASSES=$(cat $FICHIER_COMPTEUR_PVE1)
  NB_PASSES=$((NB_PASSES + 1))
  echo "$NB_PASSES" > $FICHIER_COMPTEUR_PVE1
  echo "[ECO+ pve1] Inactif : passe $NB_PASSES / $SEUIL_PASSES_IDLE"

  if [ $NB_PASSES -ge $SEUIL_PASSES_IDLE ]
  then
    FN_TRACK_JOB_DEBUT "auto_shutdown_eco_plus" "Extinction auto ECO+ (PVE1)"
    FN_ETEINDRE_NOEUD_AUTO "pve1"
    CODE_SHUT=$?
    FN_TRACK_JOB_FIN $CODE_SHUT
    [ $CODE_SHUT -eq 0 ] && echo "0" > $FICHIER_COMPTEUR_PVE1
  fi
  exit 0
fi

# 3. Mode ECO : extinction conjointe de PVE2 et PVE1 ensemble
if [ "$MODE_COURANT" = "eco" ]
then
  if [ "$PVE1_ON" != "true" ] && [ "$PVE2_ON" != "true" ]
  then
    echo "0" > $FICHIER_COMPTEUR_ECO
    exit 0
  fi

  # Les deux PVE allumes doivent etre inactifs ensemble
  if [ "$PVE1_ON" = "true" ] && [ "$PVE1_IDLE" != "true" ]
  then
    echo "0" > $FICHIER_COMPTEUR_ECO
    echo "[ECO] Maintenu allume (pve1) : $PVE1_BLK"
    exit 0
  fi

  if [ "$PVE2_ON" = "true" ] && [ "$PVE2_IDLE" != "true" ]
  then
    echo "0" > $FICHIER_COMPTEUR_ECO
    echo "[ECO] Maintenu allume (pve2) : $PVE2_BLK"
    exit 0
  fi

  NB_PASSES=0
  [ -f $FICHIER_COMPTEUR_ECO ] && NB_PASSES=$(cat $FICHIER_COMPTEUR_ECO)
  NB_PASSES=$((NB_PASSES + 1))
  echo "$NB_PASSES" > $FICHIER_COMPTEUR_ECO
  echo "[ECO] Cluster inactif : passe $NB_PASSES / $SEUIL_PASSES_IDLE"

  if [ $NB_PASSES -ge $SEUIL_PASSES_IDLE ]
  then
    FN_TRACK_JOB_DEBUT "auto_shutdown_eco" "Extinction auto ECO (PVE2 + PVE1)"
    CODE_SHUT=0
    CODE_SHUT_2=0
    if [ "$PVE2_ON" = "true" ]
    then
      FN_ETEINDRE_NOEUD_AUTO "pve2"
      CODE_SHUT_2=$?
    fi
    if [ $CODE_SHUT_2 -eq 0 ] && [ "$PVE1_ON" = "true" ]
    then
      FN_ETEINDRE_NOEUD_AUTO "pve1"
      CODE_SHUT=$?
    else
      CODE_SHUT=$CODE_SHUT_2
    fi
    FN_TRACK_JOB_FIN $CODE_SHUT
    [ $CODE_SHUT -eq 0 ] && echo "0" > $FICHIER_COMPTEUR_ECO
  fi
fi

# ---------------------------------------------------------------------------- #
#                                    FIN                                       #
# ---------------------------------------------------------------------------- #
