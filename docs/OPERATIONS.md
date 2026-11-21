# Exploitation, Sauvegarde & Dépannage

[← Sécurité](SECURITY.md) | [Accueil ↑](../README.md)

## Interface Web & Enrôlement des appareils

* **Accès sans cookie** : toute requête directe vers `https://<IP_CONTROLEUR>/` retourne `403 Forbidden`.
* **Enrôlement unique par appareil** : ouvrir une seule fois `https://<IP_CONTROLEUR>/login?key=<CONTENU_AUTH_SECRET_KEY>`. Le serveur pose le cookie (valable 1 an) et redirige vers `/`.
* **Déconnexion d'un appareil** : ouvrir `https://<IP_CONTROLEUR>/logout`.
* **Révocation globale de tous les appareils** : régénérer `state/auth_secret.key` (aucun redémarrage requis, le secret est relu à chaque requête) :
  ```bash
  python3 -c 'import secrets; print(secrets.token_hex(32))' > /home/ansible/pve-controller/state/auth_secret.key
  chmod 600 /home/ansible/pve-controller/state/auth_secret.key
  ```

## Référence CLI (`scripts/`)

Tous les scripts doivent être lancés sous l'utilisateur `ansible` depuis le contrôleur :

| Script | Usage | Rôle |
|---|---|---|
| `probe_cluster.bash` | `./scripts/probe_cluster.bash` | Exécute les 9 sondes, met à jour `state/cluster_status.json` et affiche le résumé. |
| `switch_mode.bash` | `./scripts/switch_mode.bash <MODE> [--keep-running] [--allow-quorum-loss] [--force]` | Bascule vers `eco_plus`, `eco`, `pve1`, `pve2`, `replication`, `ha` ou `ceph`. |
| `wake_node.bash` | `./scripts/wake_node.bash <pve1\|pve2\|all>` | Envoie les paquets WoL et attend la disponibilité SSH/API. |
| `shutdown_node.bash` | `./scripts/shutdown_node.bash <pve1\|pve2> [--stop-guests] [--allow-quorum-loss]` | Extinction sécurisée avec barrières HA, Ceph et quorum. |
| `wake_and_start_guest.bash` | `./scripts/wake_and_start_guest.bash <VMID>` | Réveille le nœud hôte si éteint puis démarre le CT/VM demandé. |
| `eco_idle_watcher.bash` | `./scripts/eco_idle_watcher.bash` | Contrôle l'inactivité en modes `eco_plus` / `eco` et déclenche l'extinction après le seuil de cycles. |
| `daily_maintenance.bash` | `./scripts/daily_maintenance.bash [--force]` | Réveille les nœuds si nécessaire, synchronise ZFS, lance `vzdump` puis revient à l'état du mode actif. |

## Sauvegarde & Restauration du contrôleur

Le code étant versionné sur Git, la restauration complète après panne matérielle du contrôleur ne dépend que d'une archive contenant les fichiers exclus par `.gitignore` et la configuration système.

### Création de l'archive de secrets (à stocker sur un volume chiffré hors du contrôleur)

```bash
ARCHIVE="/tmp/pve-controller-secrets-$(date +%Y%m%d).tar.gz"

sudo tar -czf "$ARCHIVE" --ignore-failed-read \
  /home/ansible/pve-controller/inventory/hosts.yml \
  /home/ansible/pve-controller/inventory/group_vars/all/main.yml \
  /home/ansible/pve-controller/inventory/group_vars/all/web_guests.yml \
  /home/ansible/pve-controller/inventory/group_vars/all/ceph.yml \
  /home/ansible/pve-controller/state/auth_secret.key \
  /home/ansible/.ssh \
  /etc/nginx/sites-available/pve-controller \
  /etc/nginx/conf.d/00-security-limits.conf \
  /etc/ssl/pve-controller \
  /etc/systemd/system/pve-controller-* \
  /etc/corosync/qnetd \
  /etc/ssh/sshd_config.d/00-hardening.conf \
  /etc/sudoers.d/01_ansible
```

Transférer `$ARCHIVE` vers votre stockage chiffré puis exécuter `rm -f "$ARCHIVE"`.

### Restauration sur un nouveau contrôleur

1. Installer les paquets de base (`git`, `ansible`, `python3`, `jq`, `wakeonlan`, `nginx`, `corosync-qnetd`) et créer l'utilisateur `ansible`.
2. Cloner le dépôt dans `/home/ansible/pve-controller`.
3. Décompresser l'archive de secrets à la racine (`sudo tar -xzf pve-controller-secrets-*.tar.gz -C /`).
4. Activer les services : `sudo systemctl daemon-reload && sudo systemctl enable --now corosync-qnetd pve-controller-web.service nginx`.

## Dépannage rapide

| Symptôme | Cause probable | Action corrective |
|---|---|---|
| `403 Forbidden` (page Nginx) sur `/login` | IP cliente absente de l'allowlist Nginx | Vérifier `/var/log/nginx/pve-controller-error.log` et ajouter le sous-réseau dans `allow`. |
| `403 Cle invalide` sur `/login` | Clé tronquée ou permissions de `auth_secret.key` | Vérifier `ls -la state/auth_secret.key` (`ansible:ansible`, `600`) et tester `curl -sI "http://127.0.0.1:8080/login?key=$(cat state/auth_secret.key)"`. |
| Interface bloquée sur "Action en cours" | Processus interrompu brutalement | Vérifier `ps aux \| grep ansible`, puis cliquer sur **Purger les verrous** (action `clear_locks`). |
| `Arret Ceph refuse : les invites X possedent encore des disques sur ceph-rbd` | Disque détaché (`unused0`) ou snapshot bloquant `move-volume` | Inspecter `/etc/pve/nodes/*/*/<VMID>.conf`, supprimer l'éventuel `unused0` ou snapshot, puis relancer la transition. |
| `ceph-rbd` `inactive` sur un seul nœud (`Not a proper rbd authentication file`) | Écart de version Proxmox/Ceph entre nœuds ou `pvestatd` figé | Comparer `pveversion -v` entre `pve1` et `pve2`, aligner les versions, puis `systemctl restart pvestatd`. |
| `HEALTH_WARN : require_osd_release < ...` après mise à jour Ceph | Release OSD minimale non verrouillée | Exécuter `ceph osd require-osd-release <version>` (ex. `tentacle`) sur un nœud PVE. |
| `pvestatd` logue `got timeout` quand Ceph est arrêté | Stockage RBD resté actif dans Proxmox | Exécuter `pvesm set <ceph_pool_name> --disable 1` (normalement géré par `task_ceph_control.yml`). |
| Un nœud en `eco_plus` ne s'éteint jamais | Session SSH ouverte, log Nginx récent ou `min_uptime_sec` non atteint | Consulter la ligne `Idle pve1` dans `./scripts/probe_cluster.bash` pour voir le bloqueur exact. |