#!/bin/bash
#
# Auteur       : Julien Bierme
# Fichier      : bkp-pull-stream.bash
# Description  : Flux lecture seule et push rsync/projets (deploy-map ou conf).
# Usage        : bkp-pull-stream.bash [-h] [-v] [--print-paths]
#                [projects|full_img|push_rsync|push_projects]
# Dependances  : bash, tar, dd, gzip, rsync, sync, awk, sort, readlink, dirname
#
################################################################################

# ------------------------------------ #
#    DEBUT      bkp-pull-stream        #
# ------------------------------------ #

# Dependances #

SCRIPT_CHEMIN=$(readlink -f "$0")
SCRIPT_DIR=$(dirname "$SCRIPT_CHEMIN")
FICHIER_CONF="$SCRIPT_DIR/bkp-pull-stream.conf"

if [ -f "$FICHIER_CONF" ]
then
  source "$FICHIER_CONF"
fi

# ---------------------------------------------------------------------------- #
# Initialisation                                                               #
# ---------------------------------------------------------------------------- #

NOM_SCRIPT="bkp-pull-stream"
VERSION_SCRIPT="3.2.0"

# Codes retour conformes a sysexits.h
EX_OK=0
EX_USAGE=64
EX_NOINPUT=66
EX_UNAVAILABLE=69
EX_IOERR=74

SOURCE_CHEMINS_PROJETS="${SOURCE_CHEMINS_PROJETS:-conf}"
DEPLOY_MAP_FILE="${DEPLOY_MAP_FILE:-}"
DEPLOY_MAP_MACHINE="${DEPLOY_MAP_MACHINE:-}"
CHEMINS_PROJETS_EXTRA="${CHEMINS_PROJETS_EXTRA:-}"
RSYNC_IO_TIMEOUT="${RSYNC_IO_TIMEOUT:-120}"
NIVEAU_GZIP="${NIVEAU_GZIP:-1}"

ARG=""
MODE_FLUX=""
CHEMIN=""
LISTE_BRUTE=""
LISTE_EXISTANTS=""
MOTIF=""
OPTS_EXCL=""
CMD_COMP="gzip"
CODE_RSYNC=0
LISTE_MAP=""

# ---------------------------------------------------------------------------- #
# Fonctions                                                                    #
# ---------------------------------------------------------------------------- #

# @description Affiche l'aide du script.
# @arg Aucun.
# @stdout Texte d'aide.
# @exitcode 0 Toujours.
# @example FN_AIDE
FN_AIDE()
{
  echo "Usage : $NOM_SCRIPT [-h] [-v] [--print-paths] <MODE>"
  echo "  Modes : projects | full_img | push_rsync | push_projects"
  echo "  --print-paths  Affiche les chemins projets resolus (deploy_map/conf)."
  echo "  -h, --help     Affiche cette aide."
  echo "  -v, --version  Affiche la version du script."
}

# @description Affiche une erreur sur stderr et quitte le script.
# @arg $1 int Code de sortie sysexits.
# @arg $2 string Message d'erreur.
# @stdout Aucun.
# @exitcode $1 Code transmis.
# @example FN_ANOMALIE $EX_USAGE "Mode invalide"
FN_ANOMALIE()
{
  echo "[ERREUR] $2" >&2
  exit $1
}

# @description Selectionne pigz si installe, sinon gzip.
# @arg Aucun.
# @stdout Aucun.
# @exitcode 0 Toujours.
# @example FN_DETECTER_COMPRESSEUR
FN_DETECTER_COMPRESSEUR()
{
  if command -v pigz >/dev/null 2>&1
  then
    CMD_COMP="pigz"
  else
    CMD_COMP="gzip"
  fi
}

# @description Resout la liste des chemins projets depuis deploy-map ou .conf.
# @arg Aucun.
# @stdout Aucun (remplit LISTE_BRUTE).
# @exitcode 0 Toujours.
# @example FN_RESOUDRE_CHEMINS_PROJETS
FN_RESOUDRE_CHEMINS_PROJETS()
{
  LISTE_BRUTE=""
  LISTE_MAP=""

  if [ "$SOURCE_CHEMINS_PROJETS" = "deploy_map" ] \
    && [ -n "$DEPLOY_MAP_FILE" ] \
    && [ -r "$DEPLOY_MAP_FILE" ] \
    && [ -n "$DEPLOY_MAP_MACHINE" ]
  then
    # Extrait colonne 5 (chemin_cible) des lignes actives pour la machine
    LISTE_MAP=$(awk -F';' -v mach="$DEPLOY_MAP_MACHINE" '
      NR > 1 && $2 == mach && tolower($9) == "true" && $5 != "" {
        print $5
      }
    ' "$DEPLOY_MAP_FILE" | sort -u)
  fi

  if [ -n "$LISTE_MAP" ]
  then
    LISTE_BRUTE="$LISTE_MAP"
    if [ -n "$CHEMINS_PROJETS_EXTRA" ]
    then
      LISTE_BRUTE="$LISTE_BRUTE $CHEMINS_PROJETS_EXTRA"
    fi
  else
    # Repli automatique ou mode conf explicite
    LISTE_BRUTE="$CHEMINS_PROJETS"
  fi
}

# @description Filtre LISTE_BRUTE pour ne garder que les chemins existants.
# @arg $1 string Mode "relatif" (sans / initial) ou "absolu".
# @stdout Aucun (remplit LISTE_EXISTANTS).
# @exitcode 0 Toujours.
# @example FN_COLLECTER_EXISTANTS "absolu"
FN_COLLECTER_EXISTANTS()
{
  LISTE_EXISTANTS=""
  FN_RESOUDRE_CHEMINS_PROJETS

  for CHEMIN in $LISTE_BRUTE
  do
    if [ -e "$CHEMIN" ]
    then
      if [ "$1" = "relatif" ]
      then
        LISTE_EXISTANTS="$LISTE_EXISTANTS ${CHEMIN#/}"
      else
        LISTE_EXISTANTS="$LISTE_EXISTANTS $CHEMIN"
      fi
    fi
  done
}

# @description Diffuse l'archive tar.gz des dossiers projets configurables.
# @arg Aucun.
# @stdout Flux binaire tar.gz.
# @exitcode 0 Si le flux est genere sans erreur fatale.
# @example FN_FLUX_PROJETS
FN_FLUX_PROJETS()
{
  FN_COLLECTER_EXISTANTS "relatif"

  if [ -z "$LISTE_EXISTANTS" ]
  then
    FN_ANOMALIE $EX_NOINPUT "Aucun dossier projet existant."
  fi

  OPTS_EXCL=""
  set -f
  for MOTIF in $EXCLUSIONS_PROJETS
  do
    OPTS_EXCL="$OPTS_EXCL --exclude=$MOTIF"
  done

  FN_DETECTER_COMPRESSEUR
  tar --numeric-owner --acls --xattrs --warning=no-file-changed \
    $OPTS_EXCL -I "$CMD_COMP -$NIVEAU_GZIP" -cf - -C / $LISTE_EXISTANTS
  CODE_RSYNC=$?
  set +f
  exit $CODE_RSYNC
}

# @description Diffuse l'image brute compressee du disque systeme.
# @arg Aucun.
# @stdout Flux binaire img.gz.
# @exitcode 0 Si le flux est genere sans erreur fatale.
# @example FN_FLUX_FULL_IMG
FN_FLUX_FULL_IMG()
{
  if [ ! -b "$DISQUE_SYSTEME" ]
  then
    FN_ANOMALIE $EX_NOINPUT "Disque bloc introuvable : $DISQUE_SYSTEME"
  fi

  if [ "$EXEC_FSTRIM" = "true" ] && command -v fstrim >/dev/null 2>&1
  then
    fstrim / >/dev/null 2>&1 || true
  fi

  FN_DETECTER_COMPRESSEUR
  sync
  dd if="$DISQUE_SYSTEME" bs=4M status=none | $CMD_COMP -"$NIVEAU_GZIP" -c
}

# @description Delegue un Pull rsync lecture seule a rrsync.
# @arg Aucun.
# @stdout Flux protocole rsync.
# @exitcode 0 Si le transfert lecture seule reussit.
# @example FN_FLUX_RRSYNC
FN_FLUX_RRSYNC()
{
  if [ ! -x "$BIN_RRSYNC" ]
  then
    FN_ANOMALIE $EX_UNAVAILABLE "Binaire rrsync introuvable : $BIN_RRSYNC"
  fi
  exec "$BIN_RRSYNC" -ro /
}

# @description Pousse le systeme local en rsync incremental vers le dataset ZFS.
# @arg Aucun.
# @stdout Statistiques rsync.
# @exitcode 0 Si rsync retourne 0 ou 24.
# @example FN_PUSH_RSYNC
FN_PUSH_RSYNC()
{
  if [ -z "$DEST_RSYNC_SSH" ] || [ -z "$DEST_RSYNC_DIR" ]
  then
    FN_ANOMALIE $EX_NOINPUT "Destination push_rsync non configuree."
  fi

  OPTS_EXCL=""
  set -f
  for MOTIF in $EXCLUSIONS_RSYNC
  do
    OPTS_EXCL="$OPTS_EXCL --exclude=$MOTIF"
  done

  sync
  rsync -aAX --inplace --numeric-ids --delete --timeout="$RSYNC_IO_TIMEOUT" \
    --stats $OPTS_EXCL \
    --rsync-path="sudo /usr/bin/rsync" \
    -e "sudo -u $USER_SSH_LOCAL ssh -o BatchMode=yes -o ConnectTimeout=20 -o ServerAliveInterval=30 -o ServerAliveCountMax=3" \
    / "$DEST_RSYNC_SSH:$DEST_RSYNC_DIR/"
  CODE_RSYNC=$?
  set +f

  if [ "$CODE_RSYNC" -eq 0 ] || [ "$CODE_RSYNC" -eq 24 ]
  then
    exit $EX_OK
  fi
  FN_ANOMALIE $EX_IOERR "Echec push_rsync (code $CODE_RSYNC)."
}

# @description Pousse uniquement les dossiers projets en rsync incremental direct.
# @arg Aucun.
# @stdout Statistiques rsync.
# @exitcode 0 Si rsync retourne 0 ou 24.
# @example FN_PUSH_PROJECTS
FN_PUSH_PROJECTS()
{
  if [ -z "$DEST_RSYNC_SSH" ] || [ -z "$DEST_PROJ_DIR" ]
  then
    FN_ANOMALIE $EX_NOINPUT "Destination push_projects non configuree."
  fi

  FN_COLLECTER_EXISTANTS "absolu"

  if [ -z "$LISTE_EXISTANTS" ]
  then
    FN_ANOMALIE $EX_NOINPUT "Aucun dossier projet local existant."
  fi

  OPTS_EXCL=""
  set -f
  for MOTIF in $EXCLUSIONS_PROJETS
  do
    OPTS_EXCL="$OPTS_EXCL --exclude=$MOTIF"
  done

  # -s (--protect-args) preserve les espaces dans DEST_PROJ_DIR cote serveur
  rsync -rltRs --inplace --delete --delete-excluded \
    --timeout="$RSYNC_IO_TIMEOUT" --stats \
    --no-owner --no-group --no-perms --chmod=D750,F640 \
    $OPTS_EXCL \
    --rsync-path="sudo /usr/bin/rsync" \
    -e "sudo -u $USER_SSH_LOCAL ssh -o BatchMode=yes -o ConnectTimeout=20 -o ServerAliveInterval=30 -o ServerAliveCountMax=3" \
    $LISTE_EXISTANTS "$DEST_RSYNC_SSH:$DEST_PROJ_DIR/"
  CODE_RSYNC=$?
  set +f

  if [ "$CODE_RSYNC" -eq 0 ] || [ "$CODE_RSYNC" -eq 24 ]
  then
    exit $EX_OK
  fi
  FN_ANOMALIE $EX_IOERR "Echec push_projects (code $CODE_RSYNC)."
}

# ---------------------------------------------------------------------------- #
# Traitement principal                                                         #
# ---------------------------------------------------------------------------- #

for ARG in "$@"
do
  if [ "$ARG" = "-h" ] || [ "$ARG" = "--help" ]
  then
    FN_AIDE
    exit $EX_OK
  fi
  if [ "$ARG" = "-v" ] || [ "$ARG" = "--version" ]
  then
    echo "$NOM_SCRIPT version $VERSION_SCRIPT"
    exit $EX_OK
  fi
  if [ "$ARG" = "--print-paths" ]
  then
    MODE_FLUX="print_paths"
    continue
  fi
  MODE_FLUX="$ARG"
done

if [ ! -f "$FICHIER_CONF" ]
then
  FN_ANOMALIE $EX_NOINPUT "Configuration introuvable : $FICHIER_CONF"
fi

if [ "$MODE_FLUX" = "print_paths" ] && [ -z "$SSH_ORIGINAL_COMMAND" ]
then
  FN_RESOUDRE_CHEMINS_PROJETS
  echo "SOURCE_MODE=$SOURCE_CHEMINS_PROJETS"
  for CHEMIN in $LISTE_BRUTE
  do
    echo "$CHEMIN"
  done
  exit $EX_OK
fi

if [ -z "$MODE_FLUX" ] && [ -n "$SSH_ORIGINAL_COMMAND" ]
then
  case "$SSH_ORIGINAL_COMMAND" in
    rsync\ --server\ --sender\ *)
      FN_FLUX_RRSYNC
      ;;
    *)
      MODE_FLUX="$SSH_ORIGINAL_COMMAND"
      ;;
  esac
fi

if [ "$MODE_FLUX" = "projects" ]
then
  FN_FLUX_PROJETS
  exit $?
fi

if [ "$MODE_FLUX" = "full_img" ]
then
  FN_FLUX_FULL_IMG
  exit $?
fi

if [ "$MODE_FLUX" = "push_rsync" ] && [ -z "$SSH_ORIGINAL_COMMAND" ]
then
  FN_PUSH_RSYNC
  exit $?
fi

if [ "$MODE_FLUX" = "push_projects" ] && [ -z "$SSH_ORIGINAL_COMMAND" ]
then
  FN_PUSH_PROJECTS
  exit $?
fi

FN_ANOMALIE $EX_USAGE "Mode non autorise : $MODE_FLUX"

# ---------------------------------------------------------------------------- #
#                                    FIN                                       #
# ---------------------------------------------------------------------------- #
