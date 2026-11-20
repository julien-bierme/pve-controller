#!/bin/bash
#
# Auteur       : Julien Bierme
# Fichier      : manage_replication.bash
# Description  : Active, suspend ou synchronise la replication ZFS (pvesr)
# Usage        : ./manage_replication.bash [-h|--help] [-v|--version]
#                <enable|disable|sync>
# Dependances  : ansible-playbook, jq, flock, manage_replication.conf
#
################################################################################

# ------------------------------------ #
#    DEBUT      manage_replication     #
# ------------------------------------ #

# Dependances #
. /home/ansible/pve-controller/scripts/manage_replication.conf


# ---------------------------------------------------------------------------- #
# Initialisation                                                               #
# ---------------------------------------------------------------------------- #

ACTION=$1
JOBS_ACTIFS=''
JOBS_INACTIFS=''
ETAT_SANTE=''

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
  echo "Usage : ./manage_replication.bash <enable|disable|sync>"
  echo ""
  echo "Pilote et verifie les jobs de replication ZFS Proxmox (pvesr)."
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
  echo "manage_replication.bash version $VERSION"
  exit 0
fi

if [ "$ACTION" != "enable" ] && [ "$ACTION" != "disable" ] \
  && [ "$ACTION" != "sync" ]
then
  FN_ANOMALIE $ERR_USAGE "Action invalide : utilisez enable, disable ou sync"
fi

[ -d $DOSSIER_BASE ] \
  || FN_ANOMALIE $ERR_FICHIER "Dossier $DOSSIER_BASE introuvable"
[ -f $FICHIER_PLAYBOOK ] \
  || FN_ANOMALIE $ERR_FICHIER "Playbook $FICHIER_PLAYBOOK introuvable"

cd $DOSSIER_BASE || FN_ANOMALIE $ERR_FICHIER "Acces a $DOSSIER_BASE impossible"

echo "Execution de l'action pvesr : $ACTION ..."

flock -n $FICHIER_VERROU \
  ansible-playbook -i /home/ansible/pve-controller/inventory/hosts.yml $FICHIER_PLAYBOOK -e "repl_action=$ACTION"
if [ $? -ne 0 ]
then
  FN_ANOMALIE $ERR_LOGICIEL "Echec de l'action pvesr : $ACTION"
fi

JOBS_ACTIFS=$(jq -r '.replication.jobs_enabled' $FICHIER_ETAT)
JOBS_INACTIFS=$(jq -r '.replication.jobs_disabled' $FICHIER_ETAT)
ETAT_SANTE=$(jq -r '.replication.replication_healthy' $FICHIER_ETAT)

echo "Replication ZFS -> Actifs: $JOBS_ACTIFS | Suspendus: $JOBS_INACTIFS | Saine: $ETAT_SANTE"

# ---------------------------------------------------------------------------- #
#                                    FIN                                       #
# ---------------------------------------------------------------------------- #
