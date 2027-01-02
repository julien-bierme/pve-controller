#!/bin/bash
#
# Auteur       : Julien Bierme
# Fichier      : install_wizard.bash
# Description  : Assistant de configuration initiale rapide de pve-controller.
# Usage        : install_wizard.bash [-h] [-v] [--non-interactive] [--force]
# Dependances  : bash, python3, chmod, mkdir, sed, readlink, dirname
#
################################################################################

# ------------------------------------ #
#    DEBUT      install_wizard         #
# ------------------------------------ #

# Dependances #

SCRIPT_CHEMIN=$(readlink -f "$0")
SCRIPT_DIR=$(dirname "$SCRIPT_CHEMIN")
DOSSIER_BASE=$(dirname "$SCRIPT_DIR")
FICHIER_CONF="$SCRIPT_DIR/install_wizard.conf"

if [ -f "$FICHIER_CONF" ]
then
  source "$FICHIER_CONF"
fi

# ---------------------------------------------------------------------------- #
# Initialisation                                                               #
# ---------------------------------------------------------------------------- #

NOM_SCRIPT="install_wizard"
VERSION_SCRIPT="1.0.0"

# Codes retour conformes a sysexits.h
EX_OK=0
EX_USAGE=64
EX_NOINPUT=66

MODE_AUTO="false"
MODE_FORCE="false"
ARG=""
ENTREE_USR=""
REP_SAISIE=""
FIC_CIBLE=""
FIC_EX=""
FIC_CONF_CIBLE=""
NOM_BASE=""
NB_MANQUANTS=0
OUTIL=""
CLE_HEX=""
FIC_SECRET=""
NGX_PAT_A="(/index\\\\.php/204|/status\\\\.php|/cron\\\\.php"
NGX_PAT_B="|favicon\\\\.(ico|png)|/robots\\\\.txt)"

# Valeurs par defaut RFC 2544 (surchargeables via install_wizard.conf)
WIZ_PVE1_IP="${WIZ_PVE1_IP:-198.18.10.1}"
WIZ_PVE1_MAC="${WIZ_PVE1_MAC:-02:00:00:00:01:01}"
WIZ_PVE2_IP="${WIZ_PVE2_IP:-198.18.10.2}"
WIZ_PVE2_MAC="${WIZ_PVE2_MAC:-02:00:00:00:01:02}"
WIZ_BROADCAST="${WIZ_BROADCAST:-198.18.10.255}"
WIZ_CTRL_IP="${WIZ_CTRL_IP:-198.18.10.5}"
WIZ_ALLOW_CIDR="${WIZ_ALLOW_CIDR:-198.18.0.0/15}"
WIZ_API_USER="${WIZ_API_USER:-ansible@pam}"
WIZ_API_TOKEN_ID="${WIZ_API_TOKEN_ID:-controller-token}"
WIZ_API_TOKEN_SECRET="${WIZ_API_TOKEN_SECRET:-CHANGER_TOKEN_SECRET_PVE}"
WIZ_USE_VAULT="${WIZ_USE_VAULT:-true}"
WIZ_VAULT_PASS_FILE="${WIZ_VAULT_PASS_FILE:-/etc/ansible/.vault_pass}"
WIZ_SSH_KEY="${WIZ_SSH_KEY:-/home/ansible/.ssh/id_ed25519}"
WIZ_CEPH_ENABLED="${WIZ_CEPH_ENABLED:-false}"
WIZ_CEPH_POOL="${WIZ_CEPH_POOL:-ceph-rbd}"
WIZ_CEPH_LOCAL_ST="${WIZ_CEPH_LOCAL_ST:-zfs-ssd-fast}"
WIZ_WEB_ENABLED="${WIZ_WEB_ENABLED:-true}"
WIZ_WEB_VMID="${WIZ_WEB_VMID:-100}"
WIZ_WEB_NAME="${WIZ_WEB_NAME:-YunoHost}"
WIZ_WEB_IP="${WIZ_WEB_IP:-198.18.20.1}"
WIZ_WEB_URL="${WIZ_WEB_URL:-https://apps.acme-lab.example}"
WIZ_WEB_FORGEJO="${WIZ_WEB_FORGEJO:-false}"
WIZ_EXT_BKP_ENABLED="${WIZ_EXT_BKP_ENABLED:-false}"
WIZ_EXT_BKP_BASE="${WIZ_EXT_BKP_BASE:-/zfs-hdd-bulk/Backups}"
WIZ_EXT_BKP_SOURCE="${WIZ_EXT_BKP_SOURCE:-conf}"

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
  echo "Usage : $NOM_SCRIPT [OPTIONS]"
  echo ""
  echo "Genere les fichiers d'inventaire, configurations .conf, ansible.cfg"
  echo "et la cle auth_secret.key pour demarrer rapidement pve-controller."
  echo ""
  echo "Options :"
  echo "  -h, --help         Affiche cette aide."
  echo "  -v, --version      Affiche la version du script."
  echo "  --non-interactive  Utilise les valeurs par defaut ou .conf."
  echo "  --force            Ecrase les fichiers existants."
}

# @description Affiche une erreur sur stderr et quitte le script.
# @arg $1 int Code de sortie sysexits.
# @arg $2 string Message d'erreur.
# @stdout Aucun.
# @exitcode $1 Code transmis.
# @example FN_ANOMALIE $EX_USAGE "Option inconnue"
FN_ANOMALIE()
{
  echo "[ERREUR] $2" >&2
  exit $1
}

# @description Demande une valeur a l'utilisateur avec defaut si interactif.
# @arg $1 string Question a afficher.
# @arg $2 string Valeur par defaut.
# @stdout Invite utilisateur.
# @exitcode 0 Toujours (resultat dans REP_SAISIE).
# @example FN_LIRE_VALEUR "IP de pve1" "$WIZ_PVE1_IP"
FN_LIRE_VALEUR()
{
  REP_SAISIE="$2"
  if [ "$MODE_AUTO" = "true" ]
  then
    return 0
  fi

  printf "%s [%s] : " "$1" "$2"
  read -r ENTREE_USR
  if [ -n "$ENTREE_USR" ]
  then
    REP_SAISIE="$ENTREE_USR"
  fi
}

# @description Verifie la presence des prerequis systeme sur le controleur.
# @arg Aucun.
# @stdout Liste des outils presents ou manquants.
# @exitcode 0 Toujours.
# @example FN_VERIFIER_PREREQUIS
FN_VERIFIER_PREREQUIS()
{
  NB_MANQUANTS=0
  echo "=== Verification des prerequis sur le controleur ==="
  for OUTIL in ansible-playbook python3 jq flock wakeonlan ssh rsync
  do
    if command -v "$OUTIL" >/dev/null 2>&1
    then
      echo "  [OK] $OUTIL"
    else
      echo "  [MANQUANT] $OUTIL"
      NB_MANQUANTS=$((NB_MANQUANTS + 1))
    fi
  done

  if [ $NB_MANQUANTS -gt 0 ]
  then
    echo "Installez les paquets manquants :"
    echo "  sudo apt install -y ansible python3 jq wakeonlan nginx" \
      "corosync-qnetd rsync openssl"
  fi
}

# @description Protege les fichiers existants contre un ecrasement involontaire.
# @arg $1 string Chemin du fichier cible.
# @stdout Message si ignore.
# @exitcode 0 Si ecriture autorisee, 1 si ignore.
# @example FN_PEUT_ECRIRE "/chemin/fichier.yml"
FN_PEUT_ECRIRE()
{
  if [ -f "$1" ] && [ "$MODE_FORCE" != "true" ]
  then
    echo "  [CONSERVE] $1 existe deja (utilisez --force pour ecraser)."
    return 1
  fi
  return 0
}

# @description Genere ansible.cfg adapte au controleur.
# @arg Aucun.
# @stdout Statut de generation.
# @exitcode 0 Toujours.
# @example FN_ECRIRE_ANSIBLE_CFG
FN_ECRIRE_ANSIBLE_CFG()
{
  FIC_CIBLE="$DOSSIER_BASE/ansible.cfg"
  FN_PEUT_ECRIRE "$FIC_CIBLE" || return 0

  {
    echo "[defaults]"
    echo "inventory = ./inventory/hosts.yml"
    echo "remote_user = ansible"
    echo "private_key_file = $WIZ_SSH_KEY"
    if [ "$WIZ_USE_VAULT" = "true" ]
    then
      echo "vault_password_file = $WIZ_VAULT_PASS_FILE"
    fi
    echo "host_key_checking = True"
    echo "forks = 5"
    echo "timeout = 15"
    echo "gathering = explicit"
    echo "interpreter_python = auto_silent"
    echo "retry_files_enabled = False"
    echo ""
    echo "[privilege_escalation]"
    echo "become = True"
    echo "become_method = sudo"
    echo "become_user = root"
    echo "become_ask_pass = False"
    echo ""
    echo "[ssh_connection]"
    echo "pipelining = True"
    echo "ssh_args = -o ControlMaster=auto -o ControlPersist=60s"
  } > "$FIC_CIBLE"
  chmod 640 "$FIC_CIBLE"
  echo "  [CREE] $FIC_CIBLE"
}

# @description Genere inventory/hosts.yml.
# @arg Aucun.
# @stdout Statut de generation.
# @exitcode 0 Toujours.
# @example FN_ECRIRE_HOSTS
FN_ECRIRE_HOSTS()
{
  FIC_CIBLE="$DOSSIER_BASE/inventory/hosts.yml"
  FN_PEUT_ECRIRE "$FIC_CIBLE" || return 0

  {
    echo "---"
    echo "all:"
    echo "  children:"
    echo "    controller:"
    echo "      hosts:"
    echo "        localhost:"
    echo "          ansible_connection: local"
    echo "          ansible_become: false"
    echo "    pve_cluster:"
    echo "      vars:"
    echo "        ansible_become: true"
    echo "        ansible_become_method: sudo"
    echo "        ansible_become_user: root"
    echo "        broadcast_address: \"$WIZ_BROADCAST\""
    echo "      hosts:"
    echo "        pve1:"
    echo "          ansible_host: $WIZ_PVE1_IP"
    echo "          mac_address: \"$WIZ_PVE1_MAC\""
    echo "          expected_home_tag: \"home-pve1\""
    echo "        pve2:"
    echo "          ansible_host: $WIZ_PVE2_IP"
    echo "          mac_address: \"$WIZ_PVE2_MAC\""
    echo "          expected_home_tag: \"home-pve2\""
  } > "$FIC_CIBLE"
  chmod 640 "$FIC_CIBLE"
  echo "  [CREE] $FIC_CIBLE"
}

# @description Genere inventory/group_vars/all/main.yml.
# @arg Aucun.
# @stdout Statut de generation.
# @exitcode 0 Toujours.
# @example FN_ECRIRE_MAIN
FN_ECRIRE_MAIN()
{
  FIC_CIBLE="$DOSSIER_BASE/inventory/group_vars/all/main.yml"
  FN_PEUT_ECRIRE "$FIC_CIBLE" || return 0

  {
    echo "---"
    echo "pve_api_user: \"$WIZ_API_USER\""
    echo "pve_api_token_id: \"$WIZ_API_TOKEN_ID\""
    if [ "$WIZ_USE_VAULT" = "true" ]
    then
      echo "pve_api_token_secret: \"{{ VAULT_PVE_API_TOKEN_SECRET }}\""
    else
      echo "pve_api_token_secret: \"$WIZ_API_TOKEN_SECRET\""
    fi
    echo "pve_api_port: 8006"
    echo "pve_validate_certs: false"
    echo ""
    echo "qdevice_host: \"$WIZ_CTRL_IP\""
    echo "qdevice_port: 5403"
    echo "auto_single_node_quorum_fallback: true"
    echo ""
    echo "wol_timeout_seconds: 180"
    echo "task_wait_timeout_seconds: 120"
    echo "guest_shutdown_timeout_seconds: 60"
    echo "min_uptime_before_idle_sec: 900"
    echo "min_grace_after_action_sec: 900"
    echo ""
    echo "controller_base_dir: \"$DOSSIER_BASE\""
    echo "controller_state_file: \"$DOSSIER_BASE/state/cluster_status.json\""
    echo "controller_mode_file: \"$DOSSIER_BASE/state/current_mode.json\""
    echo "controller_action_ts_file:" \
      "\"$DOSSIER_BASE/state/last_action_epoch\""
    echo ""
    echo "daily_maintenance_modes:"
    echo "  - \"eco_plus\""
    echo "  - \"eco\""
    echo "  - \"pve1\""
    echo "  - \"pve2\""
    echo "daily_repl_max_age_sec: 43200"
    echo "daily_backup_max_age_sec: 64800"
  } > "$FIC_CIBLE"
  chmod 600 "$FIC_CIBLE"
  echo "  [CREE] $FIC_CIBLE"
}

# @description Genere inventory/group_vars/all/web_guests.yml (Sonde 7 v2.0.0).
# @arg Aucun.
# @stdout Statut de generation.
# @exitcode 0 Toujours.
# @example FN_ECRIRE_WEB_GUESTS
FN_ECRIRE_WEB_GUESTS()
{
  FIC_CIBLE="$DOSSIER_BASE/inventory/group_vars/all/web_guests.yml"
  FN_PEUT_ECRIRE "$FIC_CIBLE" || return 0

  if [ "$WIZ_WEB_ENABLED" != "true" ]
  then
    {
      echo "---"
      echo "monitored_web_guests: []"
    } > "$FIC_CIBLE"
    chmod 640 "$FIC_CIBLE"
    echo "  [CREE] $FIC_CIBLE (liste vide)"
    return 0
  fi

  {
    echo "---"
    echo "monitored_web_guests:"
    echo "  - vmid: $WIZ_WEB_VMID"
    echo "    name: \"$WIZ_WEB_NAME\""
    echo "    description: \"Services Web heberges\""
    echo "    type: \"lxc\""
    echo "    ip: \"$WIZ_WEB_IP\""
    echo "    web_url: \"$WIZ_WEB_URL\""
    echo "    web_port: 443"
    echo "    default_node: \"pve1\""
    echo "    auto_stop_when_idle: true"
    echo "    min_uptime_sec: 900"
    echo "    checks:"
    echo "      check_ssh_sessions: true"
    echo "      check_nginx_recent_sec: 600"
    echo "      check_https_established: true"
    echo "      check_forgejo: $WIZ_WEB_FORGEJO"
    echo "      forgejo_grace_sec: 120"
    echo "      forgejo_runner_log:" \
      "\"/var/log/forgejo_runner/forgejo_runner.log\""
    echo "      check_net_kbps_threshold: 20"
    echo "      ignore_client_ips:"
    echo "        - \"$WIZ_CTRL_IP\""
    echo "        - \"$WIZ_PVE1_IP\""
    echo "        - \"$WIZ_PVE2_IP\""
    echo "      allowed_web_cidrs:"
    echo "        - \"$WIZ_ALLOW_CIDR\""
    echo "      check_established_ports: []"
    echo "      check_admin_processes:"
    echo "        - \"apt\""
    echo "        - \"apt-get\""
    echo "        - \"dpkg\""
    echo "        - \"tar\""
    echo "        - \"gzip\""
    echo "        - \"zstd\""
    echo "        - \"rsync\""
    echo "        - \"borg\""
    echo "        - \"restic\""
    echo "        - \"mysqldump\""
    echo "      ignore_nginx_patterns: \"$NGX_PAT_A$NGX_PAT_B\""
    echo "      custom_busy_cmd: \"\""
  } > "$FIC_CIBLE"
  chmod 640 "$FIC_CIBLE"
  echo "  [CREE] $FIC_CIBLE"
}

# @description Genere inventory/group_vars/all/ceph.yml.
# @arg Aucun.
# @stdout Statut de generation.
# @exitcode 0 Toujours.
# @example FN_ECRIRE_CEPH
FN_ECRIRE_CEPH()
{
  FIC_CIBLE="$DOSSIER_BASE/inventory/group_vars/all/ceph.yml"
  FN_PEUT_ECRIRE "$FIC_CIBLE" || return 0

  {
    echo "---"
    echo "ceph_enabled: $WIZ_CEPH_ENABLED"
    echo "ceph_public_network: \"$WIZ_ALLOW_CIDR\""
    echo "ceph_cluster_network: \"$WIZ_ALLOW_CIDR\""
    echo "ceph_pool_name: \"$WIZ_CEPH_POOL\""
    echo "ceph_pool_size: 2"
    echo "ceph_pool_min_size: 1"
    echo "ceph_fallback_local_storage: \"$WIZ_CEPH_LOCAL_ST\""
    echo "ceph_storage_migration_policy: \"ha\""
    echo "ceph_storage_tag: \"ceph\""
    echo "ceph_spindown_hdd_when_stopped: true"
    echo "ceph_migrate_rootfs_only: true"
    echo "ceph_vm_boot_disk_candidates:"
    echo "  - \"scsi0\""
    echo "  - \"virtio0\""
    echo "  - \"sata0\""
    echo "  - \"ide0\""
    echo "ceph_nodes:"
    echo "  pve1:"
    echo "    is_mon: true"
    echo "    is_mgr: true"
    echo "    osd_disks: []"
    echo "  pve2:"
    echo "    is_mon: true"
    echo "    is_mgr: true"
    echo "    osd_disks: []"
  } > "$FIC_CIBLE"
  chmod 640 "$FIC_CIBLE"
  echo "  [CREE] $FIC_CIBLE"
}

# @description Genere inventory/group_vars/all/external_backups.yml.
# @arg Aucun.
# @stdout Statut de generation.
# @exitcode 0 Toujours.
# @example FN_ECRIRE_EXTERNAL_BACKUPS
FN_ECRIRE_EXTERNAL_BACKUPS()
{
  FIC_CIBLE="$DOSSIER_BASE/inventory/group_vars/all/external_backups.yml"
  FN_PEUT_ECRIRE "$FIC_CIBLE" || return 0

  {
    echo "---"
    echo "external_backups_enabled: $WIZ_EXT_BKP_ENABLED"
    echo "external_backups_storage_node: \"pve1\""
    echo "external_backups_base_dir: \"$WIZ_EXT_BKP_BASE\""
    echo "external_backups_chown: \"auto\""
    echo "external_backups_deploy_map_file:" \
      "\"/opt/infra-ops/deployments/deploy-map.csv\""
    echo "external_backups_zfs_staging_pool: \"zfs-hdd-bulk/pbs-staging\""
    echo "external_backups_ssh_key_on_pve: \"/root/.ssh/id_ed25519_bkp_pull\""
    echo "external_backups_max_age_days: 7"
    echo "external_backups_retention_days: 7"
    echo "external_backups_img_retention_days: 35"
    echo "external_backups_zfs_snap_retention_days: 30"
    echo ""
    echo "external_backups_targets:"
    echo "  - id: \"controller_pi\""
    echo "    name: \"Controller-Pi\""
    echo "    method: \"local_push\""
    echo "    projects_source: \"$WIZ_EXT_BKP_SOURCE\""
    echo "    deploy_map_machine: \"ctrl-hq-01\""
    echo "    dest_dir_total: \"Controller-Pi/Backup Totale\""
    echo "    dest_dir_projects: \"Controller-Pi/Fichiers Projets\""
    echo "    zfs_dataset: \"zfs-hdd-bulk/pbs-staging/controller_pi\""
    echo "    sentinel_zfs: \"etc/passwd\""
    echo "    sentinel_projects: \"home/ansible/pve-controller/playbooks\""
    echo "    projects_paths:"
    echo "      - \"home/ansible/pve-controller\""
    echo "      - \"etc/nginx/sites-available/pve-controller\""
    echo "      - \"etc/ssl/pve-controller\""
    echo "      - \"etc/corosync/qnetd\""
    echo "    projects_excludes:"
    echo "      - \"*.tmp\""
    echo "      - \"state/*.lock\""
    echo "    types:"
    echo "      full_img:"
    echo "        enabled: false"
    echo "        interval_days: 28"
    echo "        max_age_days: 35"
    echo "      zfs_sync:"
    echo "        enabled: false"
    echo "        interval_days: 1"
    echo "        max_age_days: 7"
    echo "      projects:"
    echo "        enabled: true"
    echo "        interval_days: 1"
    echo "        max_age_days: 7"
  } > "$FIC_CIBLE"
  chmod 640 "$FIC_CIBLE"
  echo "  [CREE] $FIC_CIBLE"
}

# @description Copie scripts/*.conf.example en *.conf et adapte les chemins.
# @arg Aucun.
# @stdout Statut de chaque fichier .conf.
# @exitcode 0 Toujours.
# @example FN_INITIALISER_SCRIPTS_CONF
FN_INITIALISER_SCRIPTS_CONF()
{
  for FIC_EX in "$DOSSIER_BASE"/scripts/*.conf.example
  do
    [ -f "$FIC_EX" ] || continue
    NOM_BASE=$(basename "$FIC_EX" .example)
    if [ "$NOM_BASE" = "install_wizard.conf" ]
    then
      continue
    fi
    FIC_CONF_CIBLE="$DOSSIER_BASE/scripts/$NOM_BASE"
    FN_PEUT_ECRIRE "$FIC_CONF_CIBLE" || continue
    sed "s|/home/ansible/pve-controller|$DOSSIER_BASE|g" \
      "$FIC_EX" > "$FIC_CONF_CIBLE"
    chmod 640 "$FIC_CONF_CIBLE"
    echo "  [CREE] $FIC_CONF_CIBLE"
  done
}

# @description Cree state/ (0700) et genere state/auth_secret.key (0600).
# @arg Aucun.
# @stdout Statut de creation du secret Web.
# @exitcode 0 Toujours.
# @example FN_INITIALISER_STATE_ET_SECRET
FN_INITIALISER_STATE_ET_SECRET()
{
  mkdir -p "$DOSSIER_BASE/state"
  chmod 700 "$DOSSIER_BASE/state"
  FIC_SECRET="$DOSSIER_BASE/state/auth_secret.key"

  if [ -s "$FIC_SECRET" ] && [ "$MODE_FORCE" != "true" ]
  then
    echo "  [CONSERVE] $FIC_SECRET existe deja."
    return 0
  fi

  CLE_HEX=$(python3 -c 'import secrets; print(secrets.token_hex(32))')
  echo "$CLE_HEX" > "$FIC_SECRET"
  chmod 600 "$FIC_SECRET"
  echo "  [CREE] $FIC_SECRET (256 bits, 0600)"
}

# @description Affiche les prochaines etapes pour finaliser l'installation.
# @arg Aucun.
# @stdout Checklist finale exploitable.
# @exitcode 0 Toujours.
# @example FN_AFFICHER_SUITE
FN_AFFICHER_SUITE()
{
  echo ""
  echo "============================================================"
  echo " CONFIGURATION GENEREE AVEC SUCCES"
  echo "============================================================"
  echo "Prochaines etapes (details dans docs/INSTALLATION.md) :"
  echo "  1. Copier la cle SSH vers pve1 et pve2 :"
  echo "     ssh-copy-id -i $WIZ_SSH_KEY.pub ansible@$WIZ_PVE1_IP"
  echo "     ssh-copy-id -i $WIZ_SSH_KEY.pub ansible@$WIZ_PVE2_IP"
  if [ "$WIZ_USE_VAULT" = "true" ]
  then
    echo "  2. Creer les coffres Vault (become + token API) :"
    echo "     mkdir -p inventory/host_vars/pve1 inventory/host_vars/pve2"
    echo "     ansible-vault create inventory/group_vars/all/vault.yml"
    echo "     ansible-vault create inventory/host_vars/pve1/vault.yml"
    echo "     ansible-vault create inventory/host_vars/pve2/vault.yml"
  fi
  echo "  3. Installer les unites systemd et le vhost Nginx HTTPS :"
  echo "     sudo cp $DOSSIER_BASE/systemd/pve-*.{service,timer}" \
    "/etc/systemd/system/"
  echo "     sudo systemctl daemon-reload"
  echo "     sudo systemctl enable --now pve-controller-web.service" \
    "pve-eco-watcher.timer pve-daily-maintenance.timer"
  echo "  4. Valider les 10 sondes :"
  echo "     $DOSSIER_BASE/scripts/probe_cluster.bash"
  echo "  5. Enroler votre navigateur une seule fois :"
  echo "     https://$WIZ_CTRL_IP/login?key=\$(cat $FIC_SECRET)"
  echo "============================================================"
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
  if [ "$ARG" = "--non-interactive" ]
  then
    MODE_AUTO="true"
    continue
  fi
  if [ "$ARG" = "--force" ]
  then
    MODE_FORCE="true"
    continue
  fi
  FN_ANOMALIE $EX_USAGE "Option inconnue : $ARG"
done

if [ ! -d "$DOSSIER_BASE/inventory/group_vars/all" ]
then
  FN_ANOMALIE $EX_NOINPUT "Arborescence introuvable : $DOSSIER_BASE"
fi

echo "============================================================"
echo " Assistant d'installation pve-controller (v$VERSION_SCRIPT)"
echo " Dossier cible : $DOSSIER_BASE"
echo "============================================================"

FN_VERIFIER_PREREQUIS

echo ""
echo "=== Parametres reseau et cluster Proxmox ==="
FN_LIRE_VALEUR "Adresse IP de pve1" "$WIZ_PVE1_IP"
WIZ_PVE1_IP="$REP_SAISIE"
FN_LIRE_VALEUR "Adresse MAC WoL de pve1" "$WIZ_PVE1_MAC"
WIZ_PVE1_MAC="$REP_SAISIE"
FN_LIRE_VALEUR "Adresse IP de pve2" "$WIZ_PVE2_IP"
WIZ_PVE2_IP="$REP_SAISIE"
FN_LIRE_VALEUR "Adresse MAC WoL de pve2" "$WIZ_PVE2_MAC"
WIZ_PVE2_MAC="$REP_SAISIE"
FN_LIRE_VALEUR "Adresse broadcast du VLAN PVE" "$WIZ_BROADCAST"
WIZ_BROADCAST="$REP_SAISIE"
FN_LIRE_VALEUR "Adresse IP du controleur (QDevice 5403)" "$WIZ_CTRL_IP"
WIZ_CTRL_IP="$REP_SAISIE"
FN_LIRE_VALEUR "Sous-reseau admin/VPN autorise (CIDR)" "$WIZ_ALLOW_CIDR"
WIZ_ALLOW_CIDR="$REP_SAISIE"

echo ""
echo "=== API Proxmox et securite Vault ==="
FN_LIRE_VALEUR "Utilisateur API Proxmox" "$WIZ_API_USER"
WIZ_API_USER="$REP_SAISIE"
FN_LIRE_VALEUR "Nom du token API Proxmox" "$WIZ_API_TOKEN_ID"
WIZ_API_TOKEN_ID="$REP_SAISIE"
FN_LIRE_VALEUR "Utiliser ansible-vault pour les secrets (true/false)" \
  "$WIZ_USE_VAULT"
WIZ_USE_VAULT="$REP_SAISIE"

if [ "$WIZ_USE_VAULT" != "true" ]
then
  FN_LIRE_VALEUR "Secret UUID du token API Proxmox" "$WIZ_API_TOKEN_SECRET"
  WIZ_API_TOKEN_SECRET="$REP_SAISIE"
fi

echo ""
echo "=== Options (Web Sonde 7, Ceph, Sauvegardes externes) ==="
FN_LIRE_VALEUR "Surveiller un CT/VM Web via Sonde 7 (true/false)" \
  "$WIZ_WEB_ENABLED"
WIZ_WEB_ENABLED="$REP_SAISIE"

if [ "$WIZ_WEB_ENABLED" = "true" ]
then
  FN_LIRE_VALEUR "VMID du CT/VM Web" "$WIZ_WEB_VMID"
  WIZ_WEB_VMID="$REP_SAISIE"
  FN_LIRE_VALEUR "Nom du CT/VM Web" "$WIZ_WEB_NAME"
  WIZ_WEB_NAME="$REP_SAISIE"
  FN_LIRE_VALEUR "IP du CT/VM Web" "$WIZ_WEB_IP"
  WIZ_WEB_IP="$REP_SAISIE"
  FN_LIRE_VALEUR "URL HTTPS du CT/VM Web" "$WIZ_WEB_URL"
  WIZ_WEB_URL="$REP_SAISIE"
  FN_LIRE_VALEUR "Activer detection Forgejo CI/Git (true/false)" \
    "$WIZ_WEB_FORGEJO"
  WIZ_WEB_FORGEJO="$REP_SAISIE"
fi

FN_LIRE_VALEUR "Activer le mode Ceph RBD (true/false)" "$WIZ_CEPH_ENABLED"
WIZ_CEPH_ENABLED="$REP_SAISIE"
FN_LIRE_VALEUR "Activer les sauvegardes externes Zero-Transit (true/false)" \
  "$WIZ_EXT_BKP_ENABLED"
WIZ_EXT_BKP_ENABLED="$REP_SAISIE"

echo ""
echo "=== Generation des fichiers ==="
FN_ECRIRE_ANSIBLE_CFG
FN_ECRIRE_HOSTS
FN_ECRIRE_MAIN
FN_ECRIRE_WEB_GUESTS
FN_ECRIRE_CEPH
FN_ECRIRE_EXTERNAL_BACKUPS
FN_INITIALISER_SCRIPTS_CONF
FN_INITIALISER_STATE_ET_SECRET
FN_AFFICHER_SUITE

exit $EX_OK

# ---------------------------------------------------------------------------- #
#                                    FIN                                       #
# ---------------------------------------------------------------------------- #
