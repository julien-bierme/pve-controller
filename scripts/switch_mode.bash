#!/bin/bash
#
# Auteur       : Julien Bierme
# Fichier      : switch_mode.bash
# Description  : Bascule le cluster Proxmox VE dans l'un des 6 modes cibles
# Usage        : ./switch_mode.bash [-h|--help] [-v|--version]
#                <eco_plus|eco|pve1|pve2|replication|ha|ceph>
#                [--keep-running] [--allow-quorum-loss] [--force]
# Dependances  : ansible-playbook, jq, flock, switch_mode.conf
#
################################################################################

# ------------------------------------ #
#    DEBUT      switch_mode            #
# ------------------------------------ #

# Dependances #
. /home/ansible/pve-controller/scripts/switch_mode.conf


# ---------------------------------------------------------------------------- #
# Initialisation                                                               #
# ---------------------------------------------------------------------------- #

MODE_DEMANDE=$1
OPT_UN=$2
OPT_DEUX=$3
OPT_TROIS=$4
STOP_NON_ONBOOT="true"
ALLOW_QUORUM_LOSS="false"
FORCE_MODE="false"
INVENTAIRE="/home/ansible/pve-controller/inventory/hosts.yml"
MODE_ACTIF=''
PVE1_ON=''
PVE2_ON=''
IDLE_AUTO=''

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
  echo "Usage : ./switch_mode.bash <MODE> [OPTIONS]"
  echo ""
  echo "Modes disponibles :"
  echo "  eco_plus     Consolide sur pve1, eteint pve2, auto-off pve1 si idle"
  echo "  eco          Repartit sur pve1/pve2, auto-off independant si idle"
  echo "  pve1         Consolide sur pve1 (24/7), eteint pve2"
  echo "  pve2         Consolide sur pve2 (24/7), eteint pve1"
  echo "  replication  Repartit sur pve1/pve2 (24/7), active pvesr, HA off"
  echo "  ha           Repartit sur pve1/pve2 (24/7), active pvesr et HA"
  echo "  ceph         Repartit sur pve1/pve2 (24/7), active ceph"
  echo ""
  echo "Options :"
  echo "  -h, --help           Affiche cette aide"
  echo "  -v, --version        Affiche la version du script"
  echo "  --keep-running       Ne pas eteindre les VM/CT avec onboot=0"
  echo "  --allow-quorum-loss  Autoriser les modes mono-noeud sans QDevice"
  echo "  --force              Outrepasser les blocages non fatals (locks, etc)"
  exit 0
}

# @description Arrete le script sur une anomalie avec un code de sortie precis
# @arg $1 int Code d'erreur a retourner
# @arg $2 string Message expliquant l'anomalie
# @stderr Message d'erreur et date de fin
# @exitcode >0 Code d'erreur passe en $1
# @example
#   FN_ANOMALIE $ERR_USAGE "Mode inconnu"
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
  echo "switch_mode.bash version $VERSION"
  exit 0
fi

if [ "$MODE_DEMANDE" != "eco_plus" ] && [ "$MODE_DEMANDE" != "eco" ] \
  && [ "$MODE_DEMANDE" != "pve1" ] && [ "$MODE_DEMANDE" != "pve2" ] \
  && [ "$MODE_DEMANDE" != "replication" ] && [ "$MODE_DEMANDE" != "ha" ] \
  && [ "$MODE_DEMANDE" != "ceph" ]
then
  FN_ANOMALIE $ERR_USAGE \
    "Mode invalide : utilisez eco_plus, eco, pve1, pve2, replication, ha ou ceph"
fi

for ARG_OPT in "$OPT_UN" "$OPT_DEUX" "$OPT_TROIS"
do
  [ -z "$ARG_OPT" ] && continue
  if [ "$ARG_OPT" = "--keep-running" ]
  then
    STOP_NON_ONBOOT="false"
  elif [ "$ARG_OPT" = "--allow-quorum-loss" ]
  then
    ALLOW_QUORUM_LOSS="true"
  elif [ "$ARG_OPT" = "--force" ]
  then
    FORCE_MODE="true"
    ALLOW_QUORUM_LOSS="true"
  else
    FN_ANOMALIE $ERR_USAGE "Option inconnue : $ARG_OPT"
  fi
done

[ -d $DOSSIER_BASE ] \
  || FN_ANOMALIE $ERR_FICHIER "Dossier $DOSSIER_BASE introuvable"
[ -f $FICHIER_PLAYBOOK ] \
  || FN_ANOMALIE $ERR_FICHIER "Playbook $FICHIER_PLAYBOOK introuvable"

cd $DOSSIER_BASE || FN_ANOMALIE $ERR_FICHIER "Acces a $DOSSIER_BASE impossible"

echo "============================================================"
echo " Transition vers : $MODE_DEMANDE (force=$FORCE_MODE)"
echo "============================================================"

flock -n $FICHIER_VERROU \
  ansible-playbook -i $INVENTAIRE $FICHIER_PLAYBOOK \
    -e "target_mode=$MODE_DEMANDE" \
    -e "stop_non_onboot=$STOP_NON_ONBOOT" \
    -e "allow_quorum_loss=$ALLOW_QUORUM_LOSS" \
    -e "force_mode=$FORCE_MODE"
if [ $? -ne 0 ]
then
  FN_ANOMALIE $ERR_LOGICIEL "Echec de la transition vers le mode $MODE_DEMANDE"
fi

MODE_ACTIF=$(jq -r '.active_mode' $FICHIER_MODE)
IDLE_AUTO=$(jq -r '.auto_shutdown_idle_enabled' $FICHIER_MODE)
PVE1_ON=$(jq -r '.reachability.nodes.pve1.online' $FICHIER_ETAT)
PVE2_ON=$(jq -r '.reachability.nodes.pve2.online' $FICHIER_ETAT)

echo "============================================================"
echo " Mode actif : $MODE_ACTIF (Auto-off Idle: $IDLE_AUTO)"
echo " Etat noeuds: pve1=$PVE1_ON | pve2=$PVE2_ON"
echo "============================================================"

# ---------------------------------------------------------------------------- #
#                                    FIN                                       #
# ---------------------------------------------------------------------------- #
