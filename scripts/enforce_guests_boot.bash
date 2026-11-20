#!/bin/bash
#
# Auteur       : Julien Bierme
# Fichier      : enforce_guests_boot.bash
# Description  : Demarre les VM/CT onboot=1 et eteint les VM/CT onboot=0
# Usage        : ./enforce_guests_boot.bash [-h|--help] [-v|--version]
#                [--keep-running]
# Dependances  : ansible-playbook, jq, flock, enforce_guests_boot.conf
#
################################################################################

# ------------------------------------ #
#    DEBUT      enforce_guests_boot    #
# ------------------------------------ #

# Dependances #
. /home/ansible/pve-controller/scripts/enforce_guests_boot.conf


# ---------------------------------------------------------------------------- #
# Initialisation                                                               #
# ---------------------------------------------------------------------------- #

OPTION=$1
STOP_NON_ONBOOT="true"
NB_TOTAL=''
NB_RUNNING=''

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
  echo "Usage : ./enforce_guests_boot.bash [OPTIONS]"
  echo ""
  echo "Applique la politique d'allumage des VM/CT (onboot=1 allumes,"
  echo "onboot=0 eteints)."
  echo ""
  echo "Options :"
  echo "  -h, --help      Affiche cette aide"
  echo "  -v, --version   Affiche la version du script"
  echo "  --keep-running  Demarre les onboot=1 sans eteindre les onboot=0"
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
  echo "enforce_guests_boot.bash version $VERSION"
  exit 0
fi

if [ -n "$OPTION" ] && [ "$OPTION" != "--keep-running" ]
then
  FN_ANOMALIE $ERR_USAGE "Option invalide : utilisez --keep-running ou rien"
fi

if [ "$OPTION" = "--keep-running" ]
then
  STOP_NON_ONBOOT="false"
fi

[ -d $DOSSIER_BASE ] \
  || FN_ANOMALIE $ERR_FICHIER "Dossier $DOSSIER_BASE introuvable"
[ -f $FICHIER_PLAYBOOK ] \
  || FN_ANOMALIE $ERR_FICHIER "Playbook $FICHIER_PLAYBOOK introuvable"

cd $DOSSIER_BASE || FN_ANOMALIE $ERR_FICHIER "Acces a $DOSSIER_BASE impossible"

echo "Application de la politique onboot (stop_non_onboot=$STOP_NON_ONBOOT) ..."

flock -n $FICHIER_VERROU \
  ansible-playbook -i /home/ansible/pve-controller/inventory/hosts.yml $FICHIER_PLAYBOOK -e "stop_non_onboot=$STOP_NON_ONBOOT"
if [ $? -ne 0 ]
then
  FN_ANOMALIE $ERR_LOGICIEL "Echec d'application de la politique onboot"
fi

NB_TOTAL=$(jq -r '.guests.total_guests' $FICHIER_ETAT)
NB_RUNNING=$(jq -r '.guests.running_guests_total' $FICHIER_ETAT)

echo "Politique onboot validee -> Invites allumes: $NB_RUNNING / $NB_TOTAL"

# ---------------------------------------------------------------------------- #
#                                    FIN                                       #
# ---------------------------------------------------------------------------- #
