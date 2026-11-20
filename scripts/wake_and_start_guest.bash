#!/bin/bash
#
# Auteur       : Julien Bierme
# Fichier      : wake_and_start_guest.bash
# Description  : Reveille le PVE porteur, demarre un CT/VM Web et attend son port
# Usage        : ./wake_and_start_guest.bash [-h|--help] [-v|--version] <VMID>
# Dependances  : ansible-playbook, jq, flock, wake_and_start_guest.conf
#
################################################################################

# ------------------------------------ #
#    DEBUT      wake_and_start_guest   #
# ------------------------------------ #

# Dependances #
. /home/ansible/pve-controller/scripts/wake_and_start_guest.conf


# ---------------------------------------------------------------------------- #
# Initialisation                                                               #
# ---------------------------------------------------------------------------- #

VMID_CIBLE=$1
URL_CIBLE=''
PRET_WEB=''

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
  echo "Usage : ./wake_and_start_guest.bash <VMID>"
  echo ""
  echo "Reveille si besoin le serveur Proxmox porteur, demarre le CT/VM"
  echo "demande et attend que son service Web reponde."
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
#   FN_ANOMALIE $ERR_USAGE "VMID invalide"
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
  echo "wake_and_start_guest.bash version $VERSION"
  exit 0
fi

if ! echo "$VMID_CIBLE" | grep -Eq "^[0-9]+$"
then
  FN_ANOMALIE $ERR_USAGE "VMID invalide : indiquez un numero (ex: 100)"
fi

[ -d $DOSSIER_BASE ] \
  || FN_ANOMALIE $ERR_FICHIER "Dossier $DOSSIER_BASE introuvable"
[ -f $FICHIER_PLAYBOOK ] \
  || FN_ANOMALIE $ERR_FICHIER "Playbook $FICHIER_PLAYBOOK introuvable"

cd $DOSSIER_BASE || FN_ANOMALIE $ERR_FICHIER "Acces a $DOSSIER_BASE impossible"

echo "Reveil et demarrage intelligent du CT/VM $VMID_CIBLE ..."

flock -n $FICHIER_VERROU \
  ansible-playbook -i $INVENTAIRE $FICHIER_PLAYBOOK \
    -e "target_vmid=$VMID_CIBLE"
if [ $? -ne 0 ]
then
  FN_ANOMALIE $ERR_LOGICIEL "Echec du demarrage Web pour le CT/VM $VMID_CIBLE"
fi

URL_CIBLE=$(jq -r --arg id "$VMID_CIBLE" \
  '.web_guests[] | select((.vmid|tostring)==$id) | .web_url' $FICHIER_ETAT)
PRET_WEB=$(jq -r --arg id "$VMID_CIBLE" \
  '.web_guests[] | select((.vmid|tostring)==$id) | .web_ready' $FICHIER_ETAT)

echo "Service Web pret ($PRET_WEB) -> $URL_CIBLE"

# ---------------------------------------------------------------------------- #
#                                    FIN                                       #
# ---------------------------------------------------------------------------- #
