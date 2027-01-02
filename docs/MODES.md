# Modes d'exploitation, Détection Idle (Sonde 7 v2.0.0) & Ceph

[← Architecture](ARCHITECTURE.md) | [Installation →](INSTALLATION.md)

## 1. Conventions Proxmox obligatoires

L'orchestrateur s'appuie sur les métadonnées natives de Proxmox VE :

* **Tag `home-pve1` ou `home-pve2`** sur chaque CT/VM : définit le serveur nominal utilisé dans les modes bi-nœuds (`eco`, `replication`, `ha`, `ceph`).
* **Option `Start at boot` (`onboot=1` / `onboot=0`) :** les invités `onboot=1` sont démarrés automatiquement dans l'ordre `startup: order=N` croissant ; les `onboot=0` sont arrêtés en ordre inverse avant migration (sauf option `--keep-running`).
* **Ressources HA :** les CT/VM déclarés dans *Datacenter → HA* basculent entre `started` (modes `ha` et `ceph`) et `ignored` (autres modes et avant toute migration/extinction).

## 2. Détail des 7 modes

| Mode | Politique nœuds | Politique CT/VM | Réplication ZFS | Ceph | HA | Auto-extinction Idle |
| :--- | :--- | :--- | :--- | :--- | :--- | :---: |
| **`eco_plus`** | `pve1` ON à la demande, `pve2` OFF | Tous consolidés sur `pve1` | Suspendue | Arrêté + HDD standby | Désarmée | Active (`pve1`) |
| **`eco`** | `pve1` + `pve2` allumés ou éteints ensemble | Sur `home-pveX` | Synchro avant extinction | Arrêté + HDD standby | Désarmée | Active (cluster entier) |
| **`pve1`** | `pve1` 24/7, `pve2` OFF | Tous consolidés sur `pve1` | Suspendue | Arrêté + HDD standby | Désarmée | Désactivée |
| **`pve2`** | `pve2` 24/7, `pve1` OFF | Tous consolidés sur `pve2` | Suspendue | Arrêté + HDD standby | Désarmée | Désactivée |
| **`replication`** | `pve1` + `pve2` 24/7 | Sur `home-pveX` | Active (`pvesr.timer`) | Arrêté + HDD standby | Désarmée | Désactivée |
| **`ha`** | `pve1` + `pve2` 24/7 | Sur `home-pveX` | Active (prérequis HA ZFS) | Arrêté + HDD standby | Armée | Désactivée |
| **`ceph`** | `pve1` + `pve2` 24/7 | Sur `home-pveX` | Active hors-HA / Exclue HA | Actif (`HEALTH_OK`) | Armée | Désactivée |

## 3. Séquence de transition en 6 phases (`switch_mode_tasks.yml`)

1. **Phase 0 :** assertion du mode cible, mise à jour de `last_action_epoch`, reset des compteurs `idle_strikes_*` et audit complet (10 sondes).
2. **Phase 1 :** réveil Wake-on-LAN ciblé (un ou deux nœuds selon besoin de migration, mode cible ou sortie de Ceph) + attente SSH, API et Quorum RW.
3. **Phase 2 :**
   * Désarmement HA (`ignored` + attente `watchdog standby` sur les LRM).
   * *Si sortie de `ceph` :* démarrage temporaire Ceph si arrêté → rapatriement de **tous** les volumes RBD vers ZFS local → restauration `replicate` / jobs `pvesr` depuis `state/ceph_saved_repl.json` → barrière `guests_on_ceph_count == 0` → `pvesm set <pool> --disable 1` → flags `noout/norebalance/nobackfill/norecover` → arrêt ordonné OSD → MGR → MON → masquage systemd → `hdparm -y` sur HDD rotatifs.
   * *Si entrée en `ceph` :* démasquage + démarrage ordonné MON → MGR → OSD → retrait des flags → attente OSD up → `pvesm set <pool> --disable 0`.
4. **Phase 3 :** arrêt des invités `onboot=0` (si demandé) → migration vers le nœud cible → *si `ceph`*, déplacement des volumes éligibles ZFS → Ceph RBD (`replicate=0`).
5. **Phase 4 :** démarrage ordonné des invités `onboot=1` → activation/suspension `pvesr` → armement HA (`ha` et `ceph`).
6. **Phase 5 :** extinction sécurisée du nœud excédentaire (`pve2` en `eco_plus`/`pve1`, `pve1` en `pve2`) avec 5 barrières de sûreté et maintien immédiat du Quorum sur le survivant.
7. **Phase 6 :** audit final (10 sondes), assertion stricte de conformité et écriture atomique de `state/current_mode.json`.

## 4. Détection d'inactivité (Idle) et Sonde 7 (`check_ct_activity.yml` `v2.0.0`)

En modes `eco_plus` et `eco`, `eco_idle_watcher.bash` évalue toutes les 5 minutes l'éligibilité à l'extinction (seuil par défaut : `SEUIL_PASSES_IDLE=5` passes consécutives = 25 min d'inactivité continue après la période de grâce).

### Inspection 100 % passive des CT/VM Web (`web_guests.yml`)
La Sonde 7 s'exécute via `pct exec` (LXC) ou `qm guest exec` (QEMU) depuis l'hôte Proxmox — **aucun paquet réseau n'est envoyé vers Nginx**, évitant tout auto-blocage. Elle combine les critères suivants :

* **Disponibilité Web passive (`Web443`) :** `ss -tlnH` sur le port configuré (`web_port`).
* **Sessions SSH et opérations d'administration :** `who` (hors utilisateur `ansible`) et `ps -eo comm=` (`apt`, `dpkg`, `rsync`, `tar`, `borg`, `restic`, `mysqldump`, etc.).
* **Activité HTTP Nginx filtrée (`check_nginx_recent_sec`) :** lit les 250 dernières lignes de `/var/log/nginx/*access.log` modifiés dans la fenêtre (`600s` conseillé).
  * Exclut `127.0.0.0/8`, `::1`, `ignore_client_ips` (IP du contrôleur et des PVE), les codes de scans/erreurs (`400, 403, 404, 405, 408, 414, 444, 499`) et `ignore_nginx_patterns` (`/status.php`, `/cron.php`, notifications, `favicon.(ico|png)`, `/robots.txt`).
  * Accepte les clients appartenant à `allowed_web_cidrs` **OU** tout utilisateur authentifié en colonne 3 des logs (ex. portail SSOwat/Basic Auth, même depuis un réseau mobile).
* **Sessions HTTPS établies (`check_https_established: true`) :** `ss -tnH state established '( sport = :443 )'` filtré par `ignore_client_ips` et `allowed_web_cidrs`. Couvre automatiquement les applications ayant `access_log off;` (ex. Webmail Roundcube, assets Nextcloud) ainsi que les WebSockets / SSE persistants.
* **Activité Forgejo CI & Git (`check_forgejo: true`, `forgejo_grace_sec: 120`) :**
  * Détecte les processus enfants actifs de `forgejo_runner` (jobs CI/Actions en cours).
  * Maintient une grâce de `forgejo_grace_sec` secondes après toute ligne `task ` dans `forgejo_runner_log`.
  * Détecte les opérations Git en cours (`git-upload-pack`, `git-receive-pack`, `git-pack-objects`, `git-http-backend`, `forgejo serv`).
* **Trafic réseau (`check_net_kbps_threshold`) :** mesure `/proc/net/dev` sur 2 s (protège Syncthing et transferts de fichiers).
* **Uptime minimum (`min_uptime_sec`) et grâce post-action (`min_grace_after_action_sec`) :** 900 s par défaut.

### Bloqueurs au niveau des nœuds PVE (Sonde 6)
Un nœud Proxmox est également maintenu allumé en cas de : session SSH interactive (hors `ansible`), console Web Proxmox (`termproxy`/`vncterm`), `zpool scrub`/`resilver`, opération d'administration ou SSH dans un autre CT, tâche Proxmox active, verrou invité ou watchdog HA armé.

## 5. Politique de stockage Ceph (`inventory/group_vars/all/ceph.yml`)

| Variable | Valeurs | Effet |
| :--- | :--- | :--- |
| `ceph_enabled` | `true` / `false` | Active ou désactive complètement Ceph dans les sondes et transitions. |
| `ceph_storage_migration_policy` | `ha`, `all`, `tagged`, `none` | Sélectionne les invités migrés vers Ceph (`ha` = uniquement ceux déclarés en HA). |
| `ceph_migrate_rootfs_only` | `true` / `false` | Si `true`, migre uniquement `rootfs` (LXC) ou le disque de boot (VM) ; les `mp*` restent sur ZFS. |
| `ceph_fallback_local_storage` | ex. `zfs-ssd-fast` | Stockage ZFS source (aller) et destination (retour). |
| `ceph_spindown_hdd_when_stopped` | `true` / `false` | Envoie `hdparm -y` aux disques rotatifs (`rotational == 1`) lors de l'arrêt de Ceph. |

### Coexistence Ceph + Réplication ZFS (`pvesr`)
* **Invité hors-HA** (politique `ha`) : disques et jobs `pvesr` inchangés.
* **Invité HA mixte** (`rootfs` + `mp*` ZFS) : seul `rootfs` passe sur `ceph-rbd` avec `replicate=0` ; le job `pvesr` continue de répliquer les `mp*`.
* **Invité HA 100 % système :** le job `pvesr` est mémorisé dans `state/ceph_saved_repl.json`, supprimé puis recréé automatiquement lors de la sortie du mode `ceph`.
