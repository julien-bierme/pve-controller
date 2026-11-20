#!/bin/bash
#
# Auteur       : Julien Bierme
# Fichier      : place_guests.bash
# Description  : Consolide ou repartit les VM/CT sur pve1, pve2 ou leur home
# Usage        : ./place_guests.bash [-h|--help] [-v|--version]
#                <pve1|pve2|nominal>
# Dependances  : ansible-playbook, jq, flock, place_guests.conf
#
################################################################################

# ------------------------------------ #
#    DEBUT      place_guests           #
# ------------------------------------ #

# Dependances #
. /home/ansible/pve-controller/scripts/place_guests.conf


# ---------------------------------------------------------------------------- #
# Initialisation                                                               #
# ---------------------------------------------------------------------------- #

MODE_CIBLE=$1
PARAM_ANSIBLE=''
SUR_PVE1=''
SUR_PVE2=''
SUR_HOME=''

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
  echo "Usage : ./place_guests.bash <pve1|pve2|nominal>"
  echo ""
  echo "Deplace et verifie les VM et conteneurs selon la topologie demandee :"
  echo "  pve1     Consolide tous les VM/CT sur pve1 (Modes Eco+ et PVE1)"
  echo "  pve2     Consolide tous les VM/CT sur pve2 (Mode PVE2)"
  echo "  nominal  Replace chaque VM/CT selon son tag home-pve1 / home-pve2"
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
  echo "place_guests.bash version $VERSION"
  exit 0
fi

if [ "$MODE_CIBLE" = "pve1" ]
then
  PARAM_ANSIBLE="consolidate_pve1"
elif [ "$MODE_CIBLE" = "pve2" ]
then
  PARAM_ANSIBLE="consolidate_pve2"
elif [ "$MODE_CIBLE" = "nominal" ]
then
  PARAM_ANSIBLE="distribute_nominal"
else
  FN_ANOMALIE $ERR_USAGE "Cible invalide : utilisez pve1, pve2 ou nominal"
fi

[ -d $DOSSIER_BASE ] \
  || FN_ANOMALIE $ERR_FICHIER "Dossier $DOSSIER_BASE introuvable"
[ -f $FICHIER_PLAYBOOK ] \
  || FN_ANOMALIE $ERR_FICHIER "Playbook $FICHIER_PLAYBOOK introuvable"

cd $DOSSIER_BASE || FN_ANOMALIE $ERR_FICHIER "Acces a $DOSSIER_BASE impossible"

echo "Application du placement des VM/CT : $PARAM_ANSIBLE ..."

flock -n $FICHIER_VERROU \
  ansible-playbook -i /home/ansible/pve-controller/inventory/hosts.yml $FICHIER_PLAYBOOK -e "placement_mode=$PARAM_ANSIBLE"
if [ $? -ne 0 ]
then
  FN_ANOMALIE $ERR_LOGICIEL "Echec du placement des VM/CT ($PARAM_ANSIBLE)"
fi

SUR_PVE1=$(jq -r '.guests.all_consolidated_on_pve1' $FICHIER_ETAT)
SUR_PVE2=$(jq -r '.guests.all_consolidated_on_pve2' $FICHIER_ETAT)
SUR_HOME=$(jq -r '.guests.all_on_home_node' $FICHIER_ETAT)

echo "Placement valide -> 100% pve1: $SUR_PVE1 | 100% pve2: $SUR_PVE2 | 100% nominal: $SUR_HOME"

# ---------------------------------------------------------------------------- #
#                                    FIN                                       #
# ---------------------------------------------------------------------------- #
