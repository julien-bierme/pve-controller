#!/bin/bash
#
# Auteur       : Julien Bierme
# Fichier      : probe_cluster.bash
# Description  : Execute la sonde Ansible Proxmox et affiche les bloqueurs
# Usage        : ./probe_cluster.bash [-h|--help] [-v|--version] [--json]
# Dependances  : ansible-playbook, jq, flock, probe_cluster.conf
#
################################################################################

# ------------------------------------ #
#    DEBUT      probe_cluster          #
# ------------------------------------ #

# Dependances #
. /home/ansible/pve-controller/scripts/probe_cluster.conf


# ---------------------------------------------------------------------------- #
# Initialisation                                                               #
# ---------------------------------------------------------------------------- #

MODE_SORTIE=$1
INVENTAIRE="/home/ansible/pve-controller/inventory/hosts.yml"
QNETD_OK=''
PVE1_ON=''
PVE2_ON=''
QUORATE=''
TOT_VOTES=''
MIN_QUORUM=''
QDEV_VOTES=''
CAN_LOSE_ONE=''
PMXCFS_RW=''
CRM_STATUS=''
LRM1_STATUS=''
LRM2_STATUS=''
WD_SAFE=''
REPL_OK=''
JOBS_CFG=''
JOBS_ACT=''
NB_GUESTS=''
NB_LOCKED=''
NB_SANS_TAG=''
IDLE_PVE1=''
IDLE_PVE2=''
BLK_HA=''
BLK_REPL=''
BLK_GUESTS=''
BLK_IDLE1=''
BLK_IDLE2=''

# Codes de sortie standards (sysexits)
ERR_USAGE=64
ERR_FICHIER=66
ERR_LOGICIEL=70
ERR_CONFIG=78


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
  echo "Usage : ./probe_cluster.bash [OPTIONS]"
  echo ""
  echo "Execute l'audit complet en lecture seule du cluster Proxmox VE."
  echo ""
  echo "Options :"
  echo "  -h, --help     Affiche cette aide"
  echo "  -v, --version  Affiche la version du script"
  echo "  --json         Affiche uniquement le JSON brut genere"
  exit 0
}

# @description Arrete le script sur une anomalie avec un code de sortie precis
# @arg $1 int Code d'erreur a retourner
# @arg $2 string Message expliquant l'anomalie
# @stderr Message d'erreur et date de fin
# @exitcode >0 Code d'erreur passe en $1
# @example
#   FN_ANOMALIE $ERR_FICHIER "Playbook introuvable"
FN_ANOMALIE()
{
  ERREUR=$1
  MESSAGE=$2

  echo "$MESSAGE" >&2
  echo "Fin anormale du script." >&2
  echo "*****$(date +'%Y-%m-%d %H:%M:%S')*****" >&2

  exit $ERREUR
}

# @description Extrait et affiche le resume d'etat et tous les bloqueurs actifs
# @arg $1 string Chemin du fichier JSON d'etat
# @stdout Tableau recapitulatif et liste des bloqueurs
# @exitcode 0 Affichage termine
# @example
#   FN_AFFICHER_RESUME $FICHIER_ETAT
FN_AFFICHER_RESUME()
{
  FIC_JSON=$1

  QNETD_OK=$(jq -r '.reachability.qnetd_pi_active' $FIC_JSON)
  PVE1_ON=$(jq -r '.reachability.nodes.pve1.online' $FIC_JSON)
  PVE2_ON=$(jq -r '.reachability.nodes.pve2.online' $FIC_JSON)
  QUORATE=$(jq -r '.quorum.quorate' $FIC_JSON)
  TOT_VOTES=$(jq -r '.quorum.total_votes' $FIC_JSON)
  MIN_QUORUM=$(jq -r '.quorum.quorum_needed' $FIC_JSON)
  QDEV_VOTES=$(jq -r '.quorum.qdevice_votes' $FIC_JSON)
  CAN_LOSE_ONE=$(jq -r '.quorum.can_lose_one_node' $FIC_JSON)
  PMXCFS_RW=$(jq -r '.quorum.pmxcfs_writable' $FIC_JSON)
  CRM_STATUS=$(jq -r '.ha.crm_status' $FIC_JSON)
  LRM1_STATUS=$(jq -r '.ha.lrm_pve1_status' $FIC_JSON)
  LRM2_STATUS=$(jq -r '.ha.lrm_pve2_status' $FIC_JSON)
  WD_SAFE=$(jq -r '.ha.safe_to_shutdown_nodes' $FIC_JSON)
  REPL_OK=$(jq -r '.replication.replication_healthy' $FIC_JSON)
  JOBS_CFG=$(jq -r '.replication.jobs_configured' $FIC_JSON)
  JOBS_ACT=$(jq -r '.replication.jobs_enabled' $FIC_JSON)
  NB_GUESTS=$(jq -r '.guests.total_guests' $FIC_JSON)
  NB_LOCKED=$(jq -r '.guests.locked_guests_count' $FIC_JSON)
  NB_SANS_TAG=$(jq -r '.guests.missing_home_tag_vmids | length' $FIC_JSON)
  IDLE_PVE1=$(jq -r '.activity.pve1.idle_ready_for_shutdown' $FIC_JSON)
  IDLE_PVE2=$(jq -r '.activity.pve2.idle_ready_for_shutdown' $FIC_JSON)

  BLK_HA=$(jq -r '.ha.blocking_reasons | join(" | ")' $FIC_JSON)
  BLK_REPL=$(jq -r '.replication.blocking_reasons | join(" | ")' $FIC_JSON)
  BLK_GUESTS=$(jq -r '.guests.blocking_reasons | join(" | ")' $FIC_JSON)
  BLK_IDLE1=$(jq -r '.activity.pve1.idle_blockers | join(" | ")' $FIC_JSON)
  BLK_IDLE2=$(jq -r '.activity.pve2.idle_blockers | join(" | ")' $FIC_JSON)

  [ -z "$BLK_HA" ] && BLK_HA="Aucun"
  [ -z "$BLK_REPL" ] && BLK_REPL="Aucun"
  [ -z "$BLK_GUESTS" ] && BLK_GUESTS="Aucun"
  [ -z "$BLK_IDLE1" ] && BLK_IDLE1="Aucun (Pret pour extinction auto)"
  [ -z "$BLK_IDLE2" ] && BLK_IDLE2="Aucun (Pret pour extinction auto)"

  echo "============================================================"
  echo "                ETAT DU CLUSTER PROXMOX VE                  "
  echo "============================================================"
  echo "QDevice (port 5403)      : $QNETD_OK (Votes QDevice: $QDEV_VOTES)"
  echo "Noeud pve1 en ligne      : $PVE1_ON"
  echo "Noeud pve2 en ligne      : $PVE2_ON"
  echo "Quorum actif             : $QUORATE (Votes: $TOT_VOTES / Min: $MIN_QUORUM)"
  echo "Tolere arret sans expected: $CAN_LOSE_ONE"
  echo "/etc/pve en ecriture     : $PMXCFS_RW"
  echo "Statut HA CRM            : $CRM_STATUS"
  echo "Statut HA LRM pve1       : $LRM1_STATUS"
  echo "Statut HA LRM pve2       : $LRM2_STATUS"
  echo "Watchdogs desarmes (Safe): $WD_SAFE"
  echo "Replication ZFS saine    : $REPL_OK (Actifs: $JOBS_ACT / $JOBS_CFG)"
  echo "Nombre total VM/CT       : $NB_GUESTS (Verrouilles: $NB_LOCKED)"
  echo "VM/CT sans tag home-pveX : $NB_SANS_TAG"
  echo "------------------------------------------------------------"
  echo "               DIAGNOSTIC DES BLOQUEURS                     "
  echo "------------------------------------------------------------"
  echo "Bloqueurs HA             : $BLK_HA"
  echo "Bloqueurs Replication    : $BLK_REPL"
  echo "Bloqueurs Taches / Locks : $BLK_GUESTS"
  echo "Idle pve1 ($IDLE_PVE1)        : $BLK_IDLE1"
  echo "Idle pve2 ($IDLE_PVE2)        : $BLK_IDLE2"
  echo "------------------------------------------------------------"
  echo "               SERVICES WEB & CT SURVEILLES                 "
  echo "------------------------------------------------------------"
  jq -r '.web_guests[]? | "CT \(.vmid) (\(.name)) [\(.status) sur \(.current_node)] Web443=\(.web_ready) | Net=\(.net_kbps)KB/s | Idle=\(.idle_ready_for_shutdown) -> \((.idle_blockers | if length==0 then ["Pret pour arret auto"] else . end) | join(" | "))"' $FIC_JSON
  echo "============================================================"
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
  echo "probe_cluster.bash version $VERSION"
  exit 0
fi

[ -d $DOSSIER_BASE ] \
  || FN_ANOMALIE $ERR_FICHIER "Dossier $DOSSIER_BASE introuvable"
[ -f $FICHIER_PLAYBOOK ] \
  || FN_ANOMALIE $ERR_FICHIER "Playbook $FICHIER_PLAYBOOK introuvable"

cd $DOSSIER_BASE || FN_ANOMALIE $ERR_FICHIER "Acces a $DOSSIER_BASE impossible"

flock -n $FICHIER_VERROU \
  ansible-playbook -i $INVENTAIRE $FICHIER_PLAYBOOK > /dev/null 2>&1
if [ $? -ne 0 ]
then
  FN_ANOMALIE $ERR_LOGICIEL "Echec de l'execution du playbook d'audit Ansible"
fi

[ -f $FICHIER_ETAT ] \
  || FN_ANOMALIE $ERR_FICHIER "Le fichier $FICHIER_ETAT n'a pas ete genere"

if [ "$MODE_SORTIE" = "--json" ]
then
  cat $FICHIER_ETAT
  exit 0
fi

FN_AFFICHER_RESUME $FICHIER_ETAT

# ---------------------------------------------------------------------------- #
#                                    FIN                                       #
# ---------------------------------------------------------------------------- #
