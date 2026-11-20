#!/bin/bash
#
# Auteur       : Julien Bierme
# Fichier      : manage_ha.bash
# Description  : Active ou desarme proprement la HA et les watchdogs LRM
# Usage        : ./manage_ha.bash [-h|--help] [-v|--version] <enable|disable>
# Dependances  : ansible-playbook, jq, flock, manage_ha.conf
#
################################################################################

# ------------------------------------ #
#    DEBUT      manage_ha              #
# ------------------------------------ #

# Dependances #
. /home/ansible/pve-controller/scripts/manage_ha.conf


# ---------------------------------------------------------------------------- #
# Initialisation                                                               #
# ---------------------------------------------------------------------------- #

ACTION=$1
RES_ACTIVES=''
WD_SAFE=''
LRM1=''
LRM2=''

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
  echo "Usage : ./manage_ha.bash <enable|disable>"
  echo ""
  echo "Active ou desarme la Haute Disponibilite Proxmox VE (ha-manager)"
  echo "et remet les watchdogs LRM en standby lors de la desactivation."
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
#   FN_ANOMALIE $ERR_USAGE "Action invalide"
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
  echo "manage_ha.bash version $VERSION"
  exit 0
fi

if [ "$ACTION" != "enable" ] && [ "$ACTION" != "disable" ]
then
  FN_ANOMALIE $ERR_USAGE "Action invalide : utilisez enable ou disable"
fi

[ -d $DOSSIER_BASE ] \
  || FN_ANOMALIE $ERR_FICHIER "Dossier $DOSSIER_BASE introuvable"
[ -f $FICHIER_PLAYBOOK ] \
  || FN_ANOMALIE $ERR_FICHIER "Playbook $FICHIER_PLAYBOOK introuvable"

cd $DOSSIER_BASE || FN_ANOMALIE $ERR_FICHIER "Acces a $DOSSIER_BASE impossible"

echo "Execution de l'action HA : $ACTION ..."

flock -n $FICHIER_VERROU \
  ansible-playbook -i /home/ansible/pve-controller/inventory/hosts.yml $FICHIER_PLAYBOOK -e "ha_action=$ACTION"
if [ $? -ne 0 ]
then
  FN_ANOMALIE $ERR_LOGICIEL "Echec de l'action HA : $ACTION"
fi

RES_ACTIVES=$(jq -r '.ha.resources_active' $FICHIER_ETAT)
WD_SAFE=$(jq -r '.ha.safe_to_shutdown_nodes' $FICHIER_ETAT)
LRM1=$(jq -r '.ha.lrm_pve1_status' $FICHIER_ETAT)
LRM2=$(jq -r '.ha.lrm_pve2_status' $FICHIER_ETAT)

echo "HA ($ACTION) -> Actives: $RES_ACTIVES | Safe: $WD_SAFE | LRM1: $LRM1 | LRM2: $LRM2"

# ---------------------------------------------------------------------------- #
#                                    FIN                                       #
# ---------------------------------------------------------------------------- #
