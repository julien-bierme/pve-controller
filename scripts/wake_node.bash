#!/bin/bash
#
# Auteur       : Julien Bierme
# Fichier      : wake_node.bash
# Description  : Reveille pve1, pve2 ou all en Wake-on-LAN et verifie le quorum
# Usage        : ./wake_node.bash [-h|--help] [-v|--version] <pve1|pve2|all>
# Dependances  : ansible-playbook, wakeonlan, jq, flock, wake_node.conf
#
################################################################################

# ------------------------------------ #
#    DEBUT      wake_node              #
# ------------------------------------ #

# Dependances #
. /home/ansible/pve-controller/scripts/wake_node.conf


# ---------------------------------------------------------------------------- #
# Initialisation                                                               #
# ---------------------------------------------------------------------------- #

CIBLE=$1
ETAT_PVE1=''
ETAT_PVE2=''
ETAT_QUORUM=''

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
  echo "Usage : ./wake_node.bash [OPTIONS] <pve1|pve2|all>"
  echo ""
  echo "Reveille un ou plusieurs noeuds Proxmox VE via Wake-on-LAN."
  echo ""
  echo "Options :"
  echo "  -h, --help     Affiche cette aide"
  echo "  -v, --version  Affiche la version du script"
  exit 0
}

# @description Arrete le script sur une anomalie avec un code de sortie precis
# @arg $1 int Code d'erreur a retourner
# @arg $2 string Message expliquant l'anomalie
# @stderr Message d'erreur et date de fin
# @exitcode >0 Code d'erreur passe en $1
# @example
#   FN_ANOMALIE $ERR_USAGE "Argument manquant"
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
  echo "wake_node.bash version $VERSION"
  exit 0
fi

if [ "$CIBLE" != "pve1" ] && [ "$CIBLE" != "pve2" ] && [ "$CIBLE" != "all" ]
then
  FN_ANOMALIE $ERR_USAGE "Cible invalide : utilisez pve1, pve2 ou all"
fi

[ -d $DOSSIER_BASE ] \
  || FN_ANOMALIE $ERR_FICHIER "Dossier $DOSSIER_BASE introuvable"
[ -f $FICHIER_PLAYBOOK ] \
  || FN_ANOMALIE $ERR_FICHIER "Playbook $FICHIER_PLAYBOOK introuvable"

cd $DOSSIER_BASE || FN_ANOMALIE $ERR_FICHIER "Acces a $DOSSIER_BASE impossible"

echo "Demande de reveil Wake-on-LAN pour : $CIBLE ..."

flock -n $FICHIER_VERROU \
  ansible-playbook -i /home/ansible/pve-controller/inventory/hosts.yml $FICHIER_PLAYBOOK -e "target_node=$CIBLE"
if [ $? -ne 0 ]
then
  FN_ANOMALIE $ERR_LOGICIEL "Echec du reveil ou de la verification pour $CIBLE"
fi

ETAT_PVE1=$(jq -r '.reachability.nodes.pve1.online' $FICHIER_ETAT)
ETAT_PVE2=$(jq -r '.reachability.nodes.pve2.online' $FICHIER_ETAT)
ETAT_QUORUM=$(jq -r '.quorum.quorate' $FICHIER_ETAT)

echo "Reveil valide -> pve1: $ETAT_PVE1 | pve2: $ETAT_PVE2 | Quorum: $ETAT_QUORUM"

# ---------------------------------------------------------------------------- #
#                                    FIN                                       #
# ---------------------------------------------------------------------------- #
