#!/bin/bash
#
# Auteur       : Julien Bierme
# Fichier      : shutdown_node.bash
# Description  : Eteint proprement pve1 ou pve2 apres verifications de securite
# Usage        : ./shutdown_node.bash [-h|--help] [-v|--version] <pve1|pve2>
#                [--stop-guests] [--allow-quorum-loss]
# Dependances  : ansible-playbook, jq, flock, shutdown_node.conf
#
################################################################################

# ------------------------------------ #
#    DEBUT      shutdown_node          #
# ------------------------------------ #

# Dependances #
. /home/ansible/pve-controller/scripts/shutdown_node.conf


# ---------------------------------------------------------------------------- #
# Initialisation                                                               #
# ---------------------------------------------------------------------------- #

CIBLE=$1
OPT_UN=$2
OPT_DEUX=$3
STOP_GUESTS="false"
ALLOW_QUORUM_LOSS="false"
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
  echo "Usage : ./shutdown_node.bash <pve1|pve2> [OPTIONS]"
  echo ""
  echo "Eteint en toute securite un noeud Proxmox VE apres controles."
  echo ""
  echo "Options :"
  echo "  -h, --help           Affiche cette aide"
  echo "  -v, --version        Affiche la version du script"
  echo "  --stop-guests        Arrete proprement les VM/CT du noeud avant"
  echo "  --allow-quorum-loss  Autorise l'extinction meme sans QDevice actif"
  exit 0
}

# @description Arrete le script sur une anomalie avec un code de sortie precis
# @arg $1 int Code d'erreur a retourner
# @arg $2 string Message expliquant l'anomalie
# @stderr Message d'erreur et date de fin
# @exitcode >0 Code d'erreur passe en $1
# @example
#   FN_ANOMALIE $ERR_USAGE "Noeud invalide"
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
  echo "shutdown_node.bash version $VERSION"
  exit 0
fi

if [ "$CIBLE" != "pve1" ] && [ "$CIBLE" != "pve2" ]
then
  FN_ANOMALIE $ERR_USAGE "Cible invalide : utilisez pve1 ou pve2"
fi

if [ "$OPT_UN" = "--stop-guests" ] || [ "$OPT_DEUX" = "--stop-guests" ]
then
  STOP_GUESTS="true"
fi

if [ "$OPT_UN" = "--allow-quorum-loss" ] \
  || [ "$OPT_DEUX" = "--allow-quorum-loss" ]
then
  ALLOW_QUORUM_LOSS="true"
fi

[ -d $DOSSIER_BASE ] \
  || FN_ANOMALIE $ERR_FICHIER "Dossier $DOSSIER_BASE introuvable"
[ -f $FICHIER_PLAYBOOK ] \
  || FN_ANOMALIE $ERR_FICHIER "Playbook $FICHIER_PLAYBOOK introuvable"

cd $DOSSIER_BASE || FN_ANOMALIE $ERR_FICHIER "Acces a $DOSSIER_BASE impossible"

echo "Verification des barrieres de securite et extinction de $CIBLE ..."

flock -n $FICHIER_VERROU \
  ansible-playbook -i /home/ansible/pve-controller/inventory/hosts.yml $FICHIER_PLAYBOOK \
    -e "target_node=$CIBLE" \
    -e "stop_guests=$STOP_GUESTS" \
    -e "allow_quorum_loss=$ALLOW_QUORUM_LOSS"
if [ $? -ne 0 ]
then
  FN_ANOMALIE $ERR_LOGICIEL "Extinction de $CIBLE annulee ou en echec"
fi

ETAT_PVE1=$(jq -r '.reachability.nodes.pve1.online' $FICHIER_ETAT)
ETAT_PVE2=$(jq -r '.reachability.nodes.pve2.online' $FICHIER_ETAT)
ETAT_QUORUM=$(jq -r '.quorum.quorate' $FICHIER_ETAT)

echo "Arret valide -> pve1: $ETAT_PVE1 | pve2: $ETAT_PVE2 | Quorum: $ETAT_QUORUM"

# ---------------------------------------------------------------------------- #
#                                    FIN                                       #
# ---------------------------------------------------------------------------- #
