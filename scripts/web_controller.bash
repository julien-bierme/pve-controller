#!/bin/bash
#
# Auteur       : Julien Bierme
# Fichier      : web_controller.bash
# Description  : Demarre, arrete ou verifie le micro-serveur Web Proxmox
# Usage        : ./web_controller.bash [-h|--help] [-v|--version]
#                <start|stop|restart|status>
# Dependances  : python3, curl, web_controller.conf
#
################################################################################

# ------------------------------------ #
#    DEBUT      web_controller         #
# ------------------------------------ #

# Dependances #
. /home/ansible/pve-controller/scripts/web_controller.conf


# ---------------------------------------------------------------------------- #
# Initialisation                                                               #
# ---------------------------------------------------------------------------- #

ACTION=$1
PID_LU=''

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
  echo "Usage : ./web_controller.bash <start|stop|restart|status>"
  echo ""
  echo "Pilote le micro-serveur HTTP du controleur Proxmox VE."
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

# @description Verifie si le serveur Web tourne actuellement
# @noargs
# @return 0 si actif, 1 sinon
# @example
#   FN_EST_ACTIF
FN_EST_ACTIF()
{
  [ -f $FICHIER_PID ] || return 1
  PID_LU=$(cat $FICHIER_PID 2>/dev/null)
  [ -z "$PID_LU" ] && return 1
  [ -d "/proc/$PID_LU" ] && return 0
  return 1
}

# @description Demarre le serveur Web en arriere-plan et verifie l'API
# @noargs
# @stdout Confirmation de demarrage
# @exitcode 0 Serveur demarre
# @example
#   FN_DEMARRER
FN_DEMARRER()
{
  if FN_EST_ACTIF
  then
    echo "Serveur Web deja actif (PID $PID_LU sur port $PORT_WEB)."
    return 0
  fi

  nohup /usr/bin/python3 $SCRIPT_PYTHON $PORT_WEB \
    >> $FICHIER_LOG_SERVEUR 2>&1 &
  echo $! > $FICHIER_PID
  sleep 1

  if ! FN_EST_ACTIF
  then
    FN_ANOMALIE $ERR_LOGICIEL "Echec du demarrage de web_controller.py"
  fi

  echo "Serveur Web demarre avec succes (PID $PID_LU sur port $PORT_WEB)."
}

# @description Arrete proprement le serveur Web
# @noargs
# @stdout Confirmation d'arret
# @exitcode 0 Serveur arrete
# @example
#   FN_ARRETER
FN_ARRETER()
{
  if ! FN_EST_ACTIF
  then
    rm -f $FICHIER_PID
    echo "Serveur Web deja arrete."
    return 0
  fi

  kill $PID_LU 2>/dev/null
  sleep 1
  [ -d "/proc/$PID_LU" ] && kill -9 $PID_LU 2>/dev/null
  rm -f $FICHIER_PID
  echo "Serveur Web arrete."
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
  echo "web_controller.bash version $VERSION"
  exit 0
fi

[ -d $DOSSIER_BASE ] \
  || FN_ANOMALIE $ERR_FICHIER "Dossier $DOSSIER_BASE introuvable"
[ -f $SCRIPT_PYTHON ] \
  || FN_ANOMALIE $ERR_FICHIER "Script $SCRIPT_PYTHON introuvable"

if [ "$ACTION" = "start" ]
then
  FN_DEMARRER
elif [ "$ACTION" = "stop" ]
then
  FN_ARRETER
elif [ "$ACTION" = "restart" ]
then
  FN_ARRETER
  FN_DEMARRER
elif [ "$ACTION" = "status" ]
then
  if FN_EST_ACTIF
  then
    echo "Serveur Web ACTIF (PID $PID_LU sur http://127.0.0.1:$PORT_WEB)."
  else
    echo "Serveur Web ARRETE."
    exit 1
  fi
else
  FN_ANOMALIE $ERR_USAGE \
    "Action invalide : utilisez start, stop, restart ou status"
fi

# ---------------------------------------------------------------------------- #
#                                    FIN                                       #
# ---------------------------------------------------------------------------- #
