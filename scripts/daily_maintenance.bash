#!/bin/bash
#
# Auteur       : Julien Bierme
# Fichier      : daily_maintenance.bash
# Description  : Reveille les 2 PVE, attend son tour et execute Repli + Backup
# Usage        : ./daily_maintenance.bash [-h|--help] [-v|--version] [--force]
# Dependances  : ansible-playbook, jq, flock, daily_maintenance.conf
#
################################################################################

# ------------------------------------ #
#    DEBUT      daily_maintenance      #
# ------------------------------------ #

# Dependances #
. /home/ansible/pve-controller/scripts/daily_maintenance.conf
. /home/ansible/pve-controller/scripts/job_tracker.inc.bash


# ---------------------------------------------------------------------------- #
# Initialisation                                                               #
# ---------------------------------------------------------------------------- #

OPTION=$1
FORCE_ALL="false"
MODE_FINAL=""
CODE_PLAY=0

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
  echo "Usage : ./daily_maintenance.bash [OPTIONS]"
  echo ""
  echo "Attend la fin d'une eventuelle action en cours, reveille les 2 PVE,"
  echo "execute la replication ZFS et les backups programmes, puis restaure"
  echo "le mode initial."
  echo ""
  echo "Options :"
  echo "  -h, --help     Affiche cette aide"
  echo "  -v, --version  Affiche la version du script"
  echo "  --force        Force l'execution meme si deja effectuee aujourd'hui"
  exit 0
}

# @description Arrete le script sur une anomalie avec un code de sortie precis
# @arg $1 int Code d'erreur a retourner
# @arg $2 string Message expliquant l'anomalie
# @stderr Message d'erreur et date de fin
# @exitcode >0 Code d'erreur passe en $1
# @example
#   FN_ANOMALIE $ERR_USAGE "Option invalide"
FN_ANOMALIE()
{
  ERREUR=$1
  MESSAGE=$2

  echo "$MESSAGE" >&2
  echo "Fin anormale du script." >&2
  echo "*****$(date +'%Y-%m-%d %H:%M:%S')*****" >&2

  exit $ERREUR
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
  echo "daily_maintenance.bash version $VERSION"
  exit 0
fi

if [ -n "$OPTION" ] && [ "$OPTION" != "--force" ]
then
  FN_ANOMALIE $ERR_USAGE "Option invalide : utilisez --force ou rien"
fi

if [ "$OPTION" = "--force" ]
then
  FORCE_ALL="true"
fi

[ -d $DOSSIER_BASE ] \
  || FN_ANOMALIE $ERR_FICHIER "Dossier $DOSSIER_BASE introuvable"
[ -f $FICHIER_PLAYBOOK ] \
  || FN_ANOMALIE $ERR_FICHIER "Playbook $FICHIER_PLAYBOOK introuvable"

cd $DOSSIER_BASE || FN_ANOMALIE $ERR_FICHIER "Acces a $DOSSIER_BASE impossible"

# Attente bloquante (max 1h) si une autre action est deja en cours
exec 9>$FICHIER_VERROU
flock -w 3600 9 \
  || FN_ANOMALIE $ERR_LOGICIEL "Timeout d'attente du verrou d'action"

if [ "$PVE_LAUNCHED_BY_WEB" = "1" ]
then
  echo "============================================================"
  echo " Demarrage de la maintenance quotidienne (force=$FORCE_ALL)"
  echo "============================================================"
  ansible-playbook -i $INVENTAIRE $FICHIER_PLAYBOOK \
    -e "force_all_jobs=$FORCE_ALL"
  CODE_PLAY=$?
  if [ $CODE_PLAY -ne 0 ]
  then
    FN_ANOMALIE $ERR_LOGICIEL "Echec de la maintenance quotidienne"
  fi
else
  FN_TRACK_JOB_DEBUT \
    "daily_maintenance" \
    "Maintenance quotidienne (Replication ZFS + Backups)"
  ansible-playbook -i $INVENTAIRE $FICHIER_PLAYBOOK \
    -e "force_all_jobs=$FORCE_ALL" >> $TRACK_FIC_LOG 2>&1
  CODE_PLAY=$?
  FN_TRACK_JOB_FIN $CODE_PLAY
  if [ $CODE_PLAY -ne 0 ]
  then
    FN_ANOMALIE $ERR_LOGICIEL "Echec de la maintenance quotidienne"
  fi
fi

MODE_FINAL=$(jq -r '.active_mode' $FICHIER_MODE 2>/dev/null)
echo "Maintenance quotidienne terminee -> Mode restaure : $MODE_FINAL"

# ---------------------------------------------------------------------------- #
#                                    FIN                                       #
# ---------------------------------------------------------------------------- #
