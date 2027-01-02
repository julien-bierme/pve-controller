# Exploitation, API Web (`v1.4.0`), Sauvegarde & Dépannage

[← Sécurité](SECURITY.md) | [Accueil ↑](../README.md)

## 1. Interface Web & Enrôlement des appareils

* **Accès sans cookie :** toute requête directe vers `https://198.18.10.5/` retourne `403 Forbidden`.
* **Enrôlement unique par navigateur :** ouvrir une seule fois `https://198.18.10.5/login?key=<CONTENU_AUTH_SECRET_KEY>`. Le serveur pose le cookie HMAC `pve_ctrl_auth` (valable 1 an) et redirige vers `/`.
* **Déconnexion d'un appareil :** ouvrir `https://198.18.10.5/logout`.
* **Révocation globale immédiate :** régénérer `state/auth_secret.key` (aucun redémarrage requis) :
  ```bash
  python3 -c 'import secrets; print(secrets.token_hex(32))' > /home/ansible/pve-controller/state/auth_secret.key
  chmod 600 /home/ansible/pve-controller/state/auth_secret.key
  ```

### Référence API HTTP/JSON (`web_controller.py` `v1.4.0`)

| Endpoint | Méthode | Rôle |
| :--- | :---: | :--- |
| `/login?key=...` | `GET` | Valide la clé et pose le cookie `pve_ctrl_auth` (`302 /` ou `403`). |
| `/logout` | `GET` | Révoque le cookie local (`Max-Age=0`). |
| `/api/status` | `GET` | Retourne les 10 sondes, le mode actif, `mode_compliance`, `job` et `probe_status`. |
| `/api/logs` | `GET` | Retourne l'état du job et le journal complet (`state/last_action.log`). |
| `/api/action` | `POST` | Déclenche une action JSON (`Content-Type: application/json`, `<= 4096` octets). |

Actions `POST /api/action` supportées : `probe`, `switch_mode` (`mode`, `keep_running`, `allow_quorum_loss`, `force`), `wake_node` (`node`), `shutdown_node` (`node`, `stop_guests`, `allow_quorum_loss`, `force`), `wake_guest` (`vmid`), `daily_maintenance` (`force`), `clear_locks` (renvoie `HTTP 409` avec le PID si un job actif détient `flock`), et **`stop_job`** (bouton **Arrêter le job** : envoie `SIGTERM` au groupe de processus, puis `SIGKILL` après 5 s, journalise `rc=143` et libère le verrou).

## 2. Référence CLI (`scripts/`, sous compte `ansible`)

| Script | Usage | Rôle |
| :--- | :--- | :--- |
| `probe_cluster.bash` | `./scripts/probe_cluster.bash [--json]` | Exécute les 10 sondes, met à jour `cluster_status.json` et affiche les bloqueurs. |
| `switch_mode.bash` | `./scripts/switch_mode.bash <MODE> [--keep-running] [--allow-quorum-loss] [--force]` | Bascule vers `eco_plus`, `eco`, `pve1`, `pve2`, `replication`, `ha` ou `ceph`. |
| `daily_maintenance.bash` | `./scripts/daily_maintenance.bash [--force]` | Réveille `pve1`+`pve2`, exécute `pvesr`, `vzdump` et sauvegardes externes, puis restaure le mode. |
| `eco_idle_watcher.bash` | `./scripts/eco_idle_watcher.bash [--force]` | Sonde de conformité + extinction auto après `SEUIL_PASSES_IDLE` cycles en modes `eco_plus`/`eco`. |
| `wake_node.bash` | `./scripts/wake_node.bash <pve1\|pve2\|all>` | Envoie WoL et attend SSH, API et Quorum RW. |
| `shutdown_node.bash` | `./scripts/shutdown_node.bash <pve1\|pve2> [--stop-guests] [--allow-quorum-loss]` | Extinction sécurisée avec 5 barrières (tâches/locks, HA, Ceph, Quorum, invités). |
| `wake_and_start_guest.bash` | `./scripts/wake_and_start_guest.bash <VMID>` | Réveille le PVE porteur, démarre le CT/VM et attend son port Web. |
| `place_guests.bash` | `./scripts/place_guests.bash <pve1\|pve2\|nominal>` | Consolide ou répartit les invités selon les tags `home-pveX`. |
| `enforce_guests_boot.bash` | `./scripts/enforce_guests_boot.bash [--keep-running]` | Applique la politique `onboot=1`/`0`. |
| `manage_ha.bash` | `./scripts/manage_ha.bash <enable\|disable>` | Arme ou désarme les ressources HA et watchdogs LRM. |
| `manage_replication.bash` | `./scripts/manage_replication.bash <enable\|disable\|sync>` | Pilote les timers et jobs `pvesr`. |
| `web_controller.bash` | `./scripts/web_controller.bash <start\|stop\|restart\|status>` | Contrôle manuel hors `systemd`. |
| `bkp-pull-stream.bash` | `sudo /usr/local/sbin/bkp-pull-stream.bash [--print-paths\|push_projects\|push_rsync\|projects\|full_img]` | Flux de sauvegardes externes Zero-Transit `v3.2.0`. |

## 3. Sauvegarde & Restauration du contrôleur

Le code étant versionné dans Git, une reconstruction complète ne dépend que des inventaires/secrets hors Git et de la configuration système :

```bash
ARCHIVE="/tmp/pve-controller-secrets-$(date +%Y%m%d).tar.gz"
sudo tar -czf "$ARCHIVE" --ignore-failed-read \
  /home/ansible/pve-controller/ansible.cfg \
  /home/ansible/pve-controller/inventory/hosts.yml \
  /home/ansible/pve-controller/inventory/group_vars/all/main.yml \
  /home/ansible/pve-controller/inventory/group_vars/all/web_guests.yml \
  /home/ansible/pve-controller/inventory/group_vars/all/ceph.yml \
  /home/ansible/pve-controller/inventory/group_vars/all/external_backups.yml \
  /home/ansible/pve-controller/inventory/group_vars/all/vault.yml \
  /home/ansible/pve-controller/inventory/host_vars \
  /home/ansible/pve-controller/state/auth_secret.key \
  /etc/ansible/.vault_pass \
  /home/ansible/.ssh \
  /usr/local/sbin/bkp-pull-stream.conf \
  /etc/nginx/sites-available/pve-controller \
  /etc/nginx/conf.d/00-security-limits.conf \
  /etc/ssl/pve-controller \
  /etc/systemd/system/pve-* \
  /etc/corosync/qnetd \
  /etc/sudoers.d/ansible \
  /etc/sudoers.d/pull_ansible_bkp
```

Stocker `$ARCHIVE` sur un support chiffré hors du contrôleur, puis exécuter `rm -f "$ARCHIVE"`.

## 4. Dépannage & Runbooks rapides

| Symptôme | Cause probable | Action corrective |
| :--- | :--- | :--- |
| **Backup `local_push` échoue en `0s`/`1s` (`sudo: a password is required` ou `rsync code 12`)** | Fichier `/etc/sudoers.d/02_*` lu **avant** `ansible` (ordre ASCII), ou `--rsync-path="sudo rsync"` sans chemin absolu. | Renommer en `/etc/sudoers.d/pull_ansible_bkp` sur le contrôleur ET sur `pve1`, vérifier avec `sudo -l -U ansible` que `NOPASSWD:` apparaît en dernier, puis tester `sudo -n /usr/local/sbin/bkp-pull-stream.bash push_projects`. |
| **Bouton Web échoue sur `sudo` (`Read-only file system` `/var/log/sudo-io`)** | `-/var/log/sudo-io` absent de `ReadWritePaths=` dans `pve-controller-web.service`. | Ajouter `-/var/log/sudo-io` dans `ReadWritePaths=`, puis `systemctl daemon-reload && systemctl restart pve-controller-web`. |
| **Bouton « Purger les verrous » affiche `HTTP 409 : Job actif (PID ...)`** | Un job détient encore `/tmp/pve_controller_action.lock`. | Attendre sa fin ou cliquer sur le bouton rouge **Arrêter le job** (`SIGTERM`) dans le bandeau bleu s'il est réellement bloqué. |
| **Session Web non détectée sur un CT (ex. Webmail / Nextcloud en `access_log off`)** | `check_https_established` désactivé ou sous-réseau client absent de `allowed_web_cidrs`. | Activer `check_https_established: true` dans `web_guests.yml` et vérifier `allowed_web_cidrs` + `ignore_client_ips` (IP contrôleur/PVE). |
| **Runner Forgejo en `failed` après réveil du CT** | Race condition au boot (runner démarré avant `forgejo.service`). | Ajouter un drop-in `/etc/systemd/system/forgejo_runner.service.d/10-wait-forgejo.conf` avec `After=network-online.target forgejo.service` et `Restart=on-failure`. |
| **`403 Forbidden` sur `/login` ou `/`** | IP absente de l'allowlist Nginx ou droits incorrects sur `state/auth_secret.key`. | Contrôler `/var/log/nginx/pve-controller-error.log`, `ls -la state/auth_secret.key` (`0600 ansible:ansible`), et tester `curl -sI "http://127.0.0.1:8080/login?key=$(cat state/auth_secret.key)"`. |
| **`Arret Ceph refuse : invites X possedent encore des disques sur ceph-rbd`** | Disque détaché (`unused0`) ou snapshot bloquant `move-volume`. | Inspecter `/etc/pve/nodes/*/*/<VMID>.conf`, supprimer l'`unused0` ou snapshot, puis relancer `switch_mode.bash`. |
| **`pvestatd` logue `got timeout` quand Ceph est arrêté** | Stockage RBD resté activé côté Proxmox. | Exécuter `pvesm set <ceph_pool_name> --disable 1`. |
