#!/bin/bash
#
# Auteur       : Julien Bierme
# Fichier      : job_tracker.inc.bash
# Description  : Fonctions partagees de suivi d'etat des jobs et sondes UI
# Usage        : . /home/ansible/pve-controller/scripts/job_tracker.inc.bash
# Dependances  : jq, date
#
################################################################################

# ------------------------------------ #
#    DEBUT      job_tracker.inc        #
# ------------------------------------ #


# ---------------------------------------------------------------------------- #
# Initialisation                                                               #
# ---------------------------------------------------------------------------- #

TRACK_FIC_JOB="/home/ansible/pve-controller/state/running_job.json"
TRACK_FIC_LOG="/home/ansible/pve-controller/state/last_action.log"
TRACK_FIC_RC="/home/ansible/pve-controller/state/last_action.rc"
TRACK_FIC_PROBE="/home/ansible/pve-controller/state/probe_running.json"
TRACK_ACTION_ID=""
TRACK_LIBELLE=""
TRACK_DEBUT=0


# ---------------------------------------------------------------------------- #
# Fonctions                                                                    #
# ---------------------------------------------------------------------------- #

# @description Enregistre le demarrage d'un job de fond pour le dashboard Web
# @arg $1 string Identifiant de l'action (ex: daily_maintenance)
# @arg $2 string Libelle affiche sur le dashboard
# @stdout Aucun
# @exitcode 0 Fichiers d'etat initialises
# @example
#   FN_TRACK_JOB_DEBUT "daily_maintenance" "Maintenance quotidienne"
FN_TRACK_JOB_DEBUT()
{
  TRACK_ACTION_ID=$1
  TRACK_LIBELLE=$2
  TRACK_DEBUT=$(date +%s)

  rm -f $TRACK_FIC_RC

  echo "=== [$(date +'%Y-%m-%d %H:%M:%S')] DEMARRAGE : $TRACK_LIBELLE ===" \
    > $TRACK_FIC_LOG
  echo "" >> $TRACK_FIC_LOG

  jq -n \
    --arg act "$TRACK_ACTION_ID" \
    --arg lbl "$TRACK_LIBELLE" \
    --argjson pid "$$" \
    --argjson start "$TRACK_DEBUT" \
    '{
      running: true,
      action: $act,
      label: $lbl,
      pid: $pid,
      started_at: $start,
      elapsed_sec: 0,
      exit_code: null
    }' > "$TRACK_FIC_JOB.tmp"
  mv "$TRACK_FIC_JOB.tmp" $TRACK_FIC_JOB
}

# @description Finalise l'etat d'un job de fond et ecrit son code retour
# @arg $1 int Code de retour du job (0 = OK)
# @stdout Aucun
# @exitcode 0 Etat final enregistre
# @example
#   FN_TRACK_JOB_FIN 0
FN_TRACK_JOB_FIN()
{
  CODE_FIN=$1
  MAINT_FIN=$(date +%s)
  DUREE_FIN=$((MAINT_FIN - TRACK_DEBUT))

  echo "" >> $TRACK_FIC_LOG
  echo "=== FIN DE L'ACTION (Code retour : $CODE_FIN) ===" >> $TRACK_FIC_LOG
  echo "$CODE_FIN" > $TRACK_FIC_RC

  jq -n \
    --arg act "$TRACK_ACTION_ID" \
    --arg lbl "$TRACK_LIBELLE" \
    --argjson pid "$$" \
    --argjson start "$TRACK_DEBUT" \
    --argjson elap "$DUREE_FIN" \
    --argjson rc "$CODE_FIN" \
    '{
      running: false,
      action: $act,
      label: $lbl,
      pid: $pid,
      started_at: $start,
      elapsed_sec: $elap,
      exit_code: $rc
    }' > "$TRACK_FIC_JOB.tmp"
  mv "$TRACK_FIC_JOB.tmp" $TRACK_FIC_JOB
}

# @description Signale au dashboard qu'une sonde de conformite est en cours
# @noargs
# @stdout Aucun
# @exitcode 0 Etat de sonde ecrit
# @example
#   FN_TRACK_PROBE_DEBUT
FN_TRACK_PROBE_DEBUT()
{
  NOW_PRB=$(date +%s)
  jq -n \
    --argjson pid "$$" \
    --argjson start "$NOW_PRB" \
    '{running: true, pid: $pid, started_at: $start}' > "$TRACK_FIC_PROBE.tmp"
  mv "$TRACK_FIC_PROBE.tmp" $TRACK_FIC_PROBE
}

# @description Signale au dashboard que la sonde de conformite est terminee
# @noargs
# @stdout Aucun
# @exitcode 0 Etat de sonde reinitialise
# @example
#   FN_TRACK_PROBE_FIN
FN_TRACK_PROBE_FIN()
{
  NOW_PRB=$(date +%s)
  jq -n \
    --argjson end "$NOW_PRB" \
    '{running: false, pid: 0, finished_at: $end}' > "$TRACK_FIC_PROBE.tmp"
  mv "$TRACK_FIC_PROBE.tmp" $TRACK_FIC_PROBE
}

# ---------------------------------------------------------------------------- #
#                                    FIN                                       #
# ---------------------------------------------------------------------------- #
