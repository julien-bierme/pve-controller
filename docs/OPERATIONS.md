# Exploitation, Sauvegarde & Dépannage

[← Sécurité](SECURITY.md) | [Sauvegardes externes →](../EXTERNAL-BACKUPS.md) | [Accueil ↑](../README.md)

## Interface Web & Enrôlement des appareils

* **Accès sans cookie** : toute requête directe vers `https://<IP_CONTROLEUR>/` retourne `403 Forbidden`.
* **Enrôlement unique par appareil** : ouvrir une seule fois `https://<IP_CONTROLEUR>/login?key=<CONTENU_AUTH_SECRET_KEY>`. Le serveur pose le cookie (valable 1 an) et redirige vers `/`.
* **Déconnexion d'un appareil** : ouvrir `https://<IP_CONTROLEUR>/logout`.
* **Révocation globale de tous les appareils** : régénérer `state/auth_secret.key` (aucun redémarrage requis, le secret est relu à chaque requête) :
  ```bash
  python3 -c 'import secrets; print(secrets.token_hex(32))' > /home/ansible/pve-controller/state/auth_secret.key
  chmod 600 /home/ansible/pve-controller/state/auth_secret.key
  ```

## Référence CLI complète (`scripts/`)

Tous les scripts doivent être lancés sous l'utilisateur `ansible` depuis le contrôleur (et acceptent `-h|--help` et `-v|--version`) :

| Script | Usage | Rôle |
|---|---|---|
| `probe_cluster.bash` | `./scripts/probe_cluster.bash [--json]` | Exécute les 10 sondes, met à jour `state/cluster_status.json` et affiche le résumé des bloqueurs (ou le JSON brut). |
| `switch_mode.bash` | `./scripts/switch_mode.bash <MODE> [--keep-running] [--allow-quorum-loss] [--force]` | Bascule vers `eco_plus`, `eco`, `pve1`, `pve2`, `replication`, `ha` ou `ceph`. |
| `wake_node.bash` | `./scripts/wake_node.bash <pve1\|pve2\|all>` | Envoie les paquets WoL et attend la disponibilité Ping, SSH, API (8006) et Quorum RW. |
| `shutdown_node.bash` | `./scripts/shutdown_node.bash <pve1\|pve2> [--stop-guests] [--allow-quorum-loss]` | Extinction sécurisée avec barrières tâches, HA, Ceph, quorum et sync `pvesr`. |
| `wake_and_start_guest.bash` | `./scripts/wake_and_start_guest.bash <VMID>` | Réveille le nœud hôte (ou les 2 en mode `eco`) puis démarre le CT/VM Web et attend son port applicatif. |
| `eco_idle_watcher.bash` | `./scripts/eco_idle_watcher.bash [--force]` | Contrôle la conformité et l'inactivité en modes `eco_plus` / `eco`, et déclenche l'extinction après `SEUIL_PASSES_IDLE` cycles consécutifs. |
| `daily_maintenance.bash` | `./scripts/daily_maintenance.bash [--force]` | Attend son tour (`flock -w 3600`), réveille les 2 nœuds, synchronise ZFS, lance `vzdump` + sauvegardes externes puis restaure le mode actif. |
| `place_guests.bash` | `./scripts/place_guests.bash <pve1\|pve2\|nominal>` | Consolide tous les CT/VM sur `pve1` ou `pve2`, ou les replace selon leur tag `home-pveX`. |
| `enforce_guests_boot.bash` | `./scripts/enforce_guests_boot.bash [--keep-running]` | Démarre les CT/VM `onboot=1` (ordre croissant) et arrête les `onboot=0` (ordre inverse, sauf `--keep-running`). |
| `manage_ha.bash` | `./scripts/manage_ha.bash <enable\|disable>` | Arme les ressources HA configurées ou les passe en `ignored` avec retour des LRM en `watchdog standby`. |
| `manage_replication.bash` | `./scripts/manage_replication.bash <enable\|disable\|sync>` | Active, suspend ou exécute immédiatement les jobs de réplication ZFS (`pvesr`). |
| `web_controller.bash` | `./scripts/web_controller.bash <start\|stop\|restart\|status>` | Pilote manuellement le serveur WSGI (en dehors de `systemd`, utile pour du debug). |

*(Note : `scripts/job_tracker.inc.bash` est une bibliothèque interne sourcée par les scripts autonomes pour mettre à jour `running_job.json`, `probe_running.json` et `last_action.log`.)*

## Exploitation via API HTTP JSON (`curl`)

Pour interroger le statut ou déclencher une action depuis un script ou un autre outil (en local sur le contrôleur ou via HTTPS avec un cookie enregistré) :

```bash
# 1. Enroler un cookie ephemere dans /tmp/pve.cookie (en local sur 127.0.0.1:8080)
KEY=$(cat /home/ansible/pve-controller/state/auth_secret.key)
curl -fsS -c /tmp/pve.cookie "[http://127.0.0.1:8080/login?key=$KEY](http://127.0.0.1:8080/login?key=$KEY)" >/dev/null

# 2. Consulter l'etat consolide et la conformite du mode
curl -fsS -b /tmp/pve.cookie "[http://127.0.0.1:8080/api/status](http://127.0.0.1:8080/api/status)" | jq '{mode: .mode_info.active_mode, compliant: .compliance.compliant, reasons: .compliance.reasons}'

# 3. Declencher une sonde ou une bascule de mode
curl -fsS -b /tmp/pve.cookie -X POST "[http://127.0.0.1:8080/api/action](http://127.0.0.1:8080/api/action)" \
  -H "Content-Type: application/json" \
  -d '{"action":"probe"}'

# 4. Nettoyer le cookie temporaire
rm -f /tmp/pve.cookie
```

## Timers `systemd`, journaux et tests ciblés

```bash
# Etat des services et prochaines echeances des timers
systemctl status pve-controller-web.service --no-pager
systemctl list-timers 'pve-*' --no-pager

# Suivre les journaux en direct
journalctl -u pve-controller-web.service -f
journalctl -u pve-daily-maintenance.service -n 50 --no-pager
journalctl -u pve-eco-watcher.service -n 50 --no-pager

# Inspecter la derniere action executee et le statut des sauvegardes externes
cat /home/ansible/pve-controller/state/last_action.log
cat /home/ansible/pve-controller/state/external_backups_status.json

# Tester uniquement les sauvegardes externes (si le noeud de stockage BULK est allume)
cd /home/ansible/pve-controller
ansible-playbook -i inventory/hosts.yml \
  -e "force_external_backups=true" \
  -e '{"online_pve_nodes":["pve1"]}' \
  <(printf -- '---\n- hosts: localhost\n  gather_facts: false\n  tasks:\n    - ansible.builtin.include_tasks: playbooks/tasks/task_external_backups.yml\n')
```

## Sauvegarde & Restauration du contrôleur

Le code étant versionné sur Git, la restauration complète après panne matérielle du contrôleur ne dépend que d'une archive contenant les fichiers exclus par `.gitignore` et la configuration système.

### Création de l'archive de secrets (à stocker sur un volume chiffré hors du contrôleur)

```bash
ARCHIVE="/tmp/pve-controller-secrets-$(date +%Y%m%d).tar.gz"

sudo tar -czf "$ARCHIVE" --ignore-failed-read \
  /home/ansible/pve-controller/inventory/hosts.yml \
  /home/ansible/pve-controller/inventory/host_vars \
  /home/ansible/pve-controller/inventory/group_vars/all/main.yml \
  /home/ansible/pve-controller/inventory/group_vars/all/web_guests.yml \
  /home/ansible/pve-controller/inventory/group_vars/all/ceph.yml \
  /home/ansible/pve-controller/inventory/group_vars/all/external_backups.yml \
  /home/ansible/pve-controller/inventory/group_vars/all/vault.yml \
  /home/ansible/pve-controller/state/auth_secret.key \
  /etc/ansible/.vault_pass \
  /home/ansible/.ssh \
  /usr/local/sbin/bkp-pull-stream.conf \
  /etc/nginx/sites-available/pve-controller \
  /etc/nginx/conf.d/00-security-limits.conf \
  /etc/ssl/pve-controller \
  /etc/systemd/system/pve-* \
  /etc/corosync/qnetd \
  /etc/ssh/sshd_config.d/00-hardening.conf \
  /etc/sudoers.d/01_ansible \
  /etc/sudoers.d/ansible \
  /etc/sudoers.d/02_ansible_bkp
```

Transférer `$ARCHIVE` vers votre stockage chiffré puis exécuter `rm -f "$ARCHIVE"`.

### Restauration sur un nouveau contrôleur

1. Installer les paquets de base (`git`, `ansible`, `python3`, `jq`, `wakeonlan`, `nginx`, `corosync-qnetd`, `rsync`) et créer l'utilisateur `ansible`.
2. Cloner le dépôt dans `/home/ansible/pve-controller` et recréer les `scripts/*.conf` depuis `scripts/*.conf.example`.
3. Décompresser l'archive de secrets à la racine (`sudo tar -xzf pve-controller-secrets-*.tar.gz -C /`).
4. Activer les services : `sudo systemctl daemon-reload && sudo systemctl enable --now corosync-qnetd pve-controller-web.service pve-eco-watcher.timer pve-daily-maintenance.timer nginx`.

## Dépannage rapide

| Symptôme | Cause probable | Action corrective |
|---|---|---|
| `403 Forbidden` (page Nginx) sur `/login` | IP cliente absente de l'allowlist Nginx | Vérifier `/var/log/nginx/pve-controller-error.log` et ajouter le sous-réseau dans `allow`. |
| `403 Cle invalide` sur `/login` | Clé tronquée ou permissions de `auth_secret.key` | Vérifier `ls -la state/auth_secret.key` (`ansible:ansible`, `600`) et tester `curl -sI "http://127.0.0.1:8080/login?key=$(cat state/auth_secret.key)"`. |
| `Missing sudo password` ou `Incorrect sudo password` | `vault_password_file` absent d'`ansible.cfg`, `host_vars/<node>/vault.yml` manquant/désynchronisé ou `passwd -l ansible` actif | Vérifier `ansible-inventory -i inventory/hosts.yml --host pve1`, `ls -la /etc/ansible/.vault_pass` (`0400`) et `sudo passwd -S ansible` (`P` attendu) sur le nœud cible. |
| Échec `push_rsync` ou `push_projects` (`rc=12` / `sudo: a password is required`) | Règle `02_ansible_bkp` incomplète sur le contrôleur ou sur le nœud de stockage BULK | Vérifier que `push_projects` figure dans `/etc/sudoers.d/02_ansible_bkp` sur le contrôleur et que `ansible ALL=(root) NOPASSWD: /usr/bin/rsync --server *` est présent sur `pve1`. |
| Erreur `Read-only file system` sur `/var/log/sudo-io` depuis le dashboard | `ProtectSystem=strict` dans `pve-controller-web.service` bloque l'écriture `sudo-io` | Ajouter `-/var/log/sudo-io` dans `ReadWritePaths=` de `pve-controller-web.service` puis `systemctl daemon-reload && systemctl restart pve-controller-web.service`. |
| Interface bloquée sur "Action en cours" | Processus interrompu brutalement | Vérifier `ps aux \| grep ansible`, puis cliquer sur **Purger les verrous** (action `clear_locks`). |
| `Arret Ceph refuse : les invites X possedent encore des disques sur ceph-rbd` | Disque détaché (`unused0`) ou snapshot bloquant `move-volume` | Inspecter `/etc/pve/nodes/*/*/<VMID>.conf`, supprimer l'éventuel `unused0` ou snapshot, puis relancer la transition. |
| `ceph-rbd` `inactive` sur un seul nœud (`Not a proper rbd authentication file`) | Écart de version Proxmox/Ceph entre nœuds ou `pvestatd` figé | Comparer `pveversion -v` entre `pve1` et `pve2`, aligner les versions, puis `systemctl restart pvestatd`. |
| `HEALTH_WARN : require_osd_release < ...` après mise à jour Ceph | Release OSD minimale non verrouillée | Exécuter `ceph osd require-osd-release <version>` (ex. `tentacle`) sur un nœud PVE. |
| `pvestatd` logue `got timeout` quand Ceph est arrêté | Stockage RBD resté actif dans Proxmox | Exécuter `pvesm set <ceph_pool_name> --disable 1` (normalement géré par `task_ceph_control.yml`). |
| Un nœud en `eco_plus` ne s'éteint jamais | Session SSH ouverte, log Nginx récent, délai de grâce `last_action_epoch` ou `min_uptime_sec` non atteint | Consulter la ligne `Idle pve1` dans `./scripts/probe_cluster.bash` pour voir le bloqueur exact et vérifier `SEUIL_PASSES_IDLE` dans `eco_idle_watcher.conf`. |
| Quorum bloqué sur `Expected votes: 1` après retour du QDevice | `corosync-qdevice` non reconnecté après un passage en repli mono-nœud | Relancer `./scripts/probe_cluster.bash` : la Sonde 2 restaure automatiquement `corosync.conf` et reconnecte `corosync-qdevice` (`A,V`). |
