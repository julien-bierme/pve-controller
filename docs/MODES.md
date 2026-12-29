# Modes d'exploitation, Détection Idle & Ceph

[← Architecture](ARCHITECTURE.md) | [Installation →](INSTALLATION.md)

## Conventions Proxmox obligatoires

L'orchestrateur s'appuie sur les métadonnées natives de Proxmox :

* **Tag `home-pve1` ou `home-pve2`** sur chaque CT/VM : définit le serveur nominal utilisé dans les modes bi-nœuds (`eco`, `replication`, `ha`, `ceph`).
* **Option `Start at boot` (`onboot=1` / `onboot=0`)** : les invités `onboot=1` sont automatiquement démarrés lors d'une transition vers un mode 24/7 ; les invités `onboot=0` sont arrêtés avant migration (sauf option `--keep-running`).
* **Ordre de démarrage (`startup: order=N`)** : respecté par `task_guests_boot_policy.yml` et `task_shutdown_node.yml` — les invités sont **démarrés par ordre croissant** (`order=1`, `2`, ..., puis défaut `9999`) et **arrêtés dans l'ordre inverse** (avec `--timeout` et `--forceStop 1`).
* **Ressources HA** : les CT/VM à basculer en HA (et éligibles à Ceph sous politique `ha`) doivent être déclarés dans *Datacenter → HA*. L'orchestrateur alterne leur état entre `started` (ou `stopped` si `onboot=0` et éteint) et `ignored`.

## Détail des 7 modes

| Mode | Politique nœuds | Politique CT/VM | Réplication ZFS | Ceph | HA | Auto-extinction Idle |
|---|---|---|---|---|---|---|
| **`eco_plus`** | `pve1` ON à la demande, `pve2` OFF | Tous consolidés sur `pve1` | Suspendue | Arrêté + HDD standby | Désarmée | Active (`pve1` + CT) |
| **`eco`** | `pve1` et `pve2` allumés ou éteints ensemble | Sur `home-pveX` | Synchro avant extinction | Arrêté + HDD standby | Désarmée | Active (cluster entier) |
| **`pve1`** | `pve1` 24/7, `pve2` OFF | Tous consolidés sur `pve1` | Suspendue | Arrêté + HDD standby | Désarmée | Désactivée |
| **`pve2`** | `pve2` 24/7, `pve1` OFF | Tous consolidés sur `pve2` | Suspendue | Arrêté + HDD standby | Désarmée | Désactivée |
| **`replication`** | `pve1` + `pve2` 24/7 | Sur `home-pveX` | Active (`pvesr.timer`) | Arrêté + HDD standby | Désarmée | Désactivée |
| **`ha`** | `pve1` + `pve2` 24/7 | Sur `home-pveX` | Active (prérequis HA ZFS) | Arrêté + HDD standby | Armée | Désactivée |
| **`ceph`** | `pve1` + `pve2` 24/7 | Sur `home-pveX` | Active pour hors-HA, exclue sur disques Ceph | Actif (`HEALTH_OK`) | Armée | Désactivée |

## Séquence d'exécution d'une transition (`switch_mode_tasks.yml`)

Chaque changement de mode suit un ordre strict pour éviter toute coupure de quorum, gel RBD ou conflit de migration :

1. **Phase 0** : réinitialisation des compteurs Idle (`idle_strikes_*`), mise à jour de `last_action_epoch` et exécution des 10 sondes.
2. **Phase 1** : réveil WoL ciblé (un ou deux nœuds selon besoin de migration, mode cible ou sortie de Ceph).
3. **Phase 2** :
   * Désarmement de la HA (`ignored`) et retour des LRM en `watchdog standby` avant tout mouvement.
   * *Si sortie de `ceph`* : démarrage temporaire de Ceph si arrêté → rapatriement de **tous** les volumes Ceph vers le stockage local ZFS → restauration des options `replicate` et jobs `pvesr` → barrière `guests_on_ceph_count == 0` → `pvesm set <pool> --disable 1` → pose des flags `noout`, `norebalance`, `nobackfill`, `norecover` → arrêt ordonné OSD → MGR → MON → désactivation et masquage des targets systemd → `hdparm -y` sur HDD mécaniques.
   * *Si entrée en `ceph`* : démasquage, activation et démarrage ordonné MON → MGR → OSD → retrait des flags de maintenance → attente de tous les OSD `up` → `pvesm set <pool> --disable 0`.
4. **Phase 3** : arrêt des invités `onboot=0` (si activé) → migration des invités vers leur nœud cible (avec sync `pvesr` pré-migration) → *si entrée en `ceph`*, déplacement des volumes éligibles ZFS → Ceph.
5. **Phase 4** : démarrage ordonné des invités `onboot=1` → activation ou suspension de `pvesr` → armement de la HA (pour `ha` et `ceph`).
6. **Phase 5** : extinction sécurisée du nœud excédentaire (`pve2` en `eco_plus`/`pve1`, `pve1` en `pve2`) après validation des barrières Quorum, HA, Ceph et tâches actives.
7. **Phase 6** : audit final (10 sondes), assertion stricte de conformité et écriture de `state/current_mode.json`.

### Contrôle de conformité continu (`FN_VERIFIER_CONFORMITE`)

À chaque appel `GET /api/status`, le serveur Web compare l'état réel mesuré par les sondes aux invariants du mode enregistré dans `state/current_mode.json` (nœuds allumés/éteints attendus, placement `home-pveX` ou mono-nœud, état `pvesr`, état HA, état Ceph et invités sur Ceph, invités `onboot=1` arrêtés). En cas de dérive manuelle, le dashboard affiche un bandeau d'alerte détaillant chaque écart avec un bouton de remédiation directe qui réapplique le mode actif.

### Réveil intelligent d'une application Web (`wake_and_start_guest.yml`)

Lorsqu'un utilisateur clique sur une application Web hors ligne (ou exécute `wake_and_start_guest.bash <VMID>`), le playbook :
1. Met à jour `last_action_epoch` et remet à zéro les compteurs Idle.
2. Respecte la symétrie du mode actif : si le mode actif est `eco`, réveille **les deux nœuds** (`pve1` et `pve2`) ; sinon réveille uniquement le nœud porteur (`default_node` / `current_node`).
3. Déverrouille un éventuel verrou orphelin, démarre le CT/VM (`pct start` ou `qm start`), attend l'ouverture du port applicatif (`web_port`, ex. 443) puis relance les 10 sondes.

## Détection d'inactivité (Idle) et sondage passif

En modes `eco_plus` et `eco`, `eco_idle_watcher.bash` évalue l'éligibilité à l'extinction à partir des Sondes 6 et 7. Un nœud est maintenu allumé si **un seul** critère bloque :

* Session SSH ouverte sur l'hôte Proxmox (hors compte `ansible`) ou à l'intérieur d'un CT/VM surveillé.
* Console Web Proxmox ouverte (`vncterm`, `spiceterm`, `termproxy`) ou scrub/resilver ZFS en cours.
* Processus d'administration en cours (`apt`, `dpkg`, `yunohost`, `rsync`, `borg`, `restic`, `tar`, `gzip`, `zstd`, `mysqldump`, `vzdump`, etc.) — y compris dans les conteneurs LXC actifs non listés dans `web_guests.yml`.
* Trafic réseau dépassant `check_net_kbps_threshold` (Ko/s, mesuré sur `/proc/net/dev` hors `lo`).
* Activité HTTP/HTTPS récente dans les logs Nginx de l'invité (`check_nginx_recent_sec`) : filtrée côté hôte Proxmox en Python par **horodatage réel** des lignes, avec exclusion automatique de `127.0.0.1` / `::1`, des codes de scans ou d'erreur (`400, 403, 404, 405, 408, 414, 444, 499`) et de la regex `ignore_nginx_patterns` (`/index.php/204`, `/status.php`, `/cron.php`, `favicon.ico`, `/robots.txt`).
* Connexions TCP établies sur d'éventuels ports surveillés (`check_established_ports`) ou sonde personnalisée (`custom_busy_cmd` renvoyant `0`).
* Temps d'uptime du nœud PVE ou de l'invité inférieur au seuil (`min_uptime_before_idle_sec` / `min_uptime_sec`, défaut `900s`), ou action contrôleur trop récente (`min_grace_after_action_sec` via `state/last_action_epoch`).
* Tâche Proxmox active (backup, migration, réplication — hors sessions console), invité verrouillé ou watchdog HA armé.

**Support LXC & VM QEMU et disponibilité Web passive (`Web443`) :** la Sonde 7 exécute les contrôles via `pct exec <VMID>` pour un conteneur LXC et via `qm guest exec <VMID>` pour une VM QEMU (requiert `qemu-guest-agent`). La vérification d'écoute du port Web passe par `ss -tlnH` en interne et non par une connexion TCP externe : aucun paquet n'est envoyé à Nginx et aucune ligne parasite n'est écrite dans `access.log`, préservant l'exactitude de la détection d'inactivité.

**Seuil anti-battement (`SEUIL_PASSES_IDLE`) :** `eco_idle_watcher.bash` exige plusieurs passes consécutives d'inactivité (par défaut `SEUIL_PASSES_IDLE=5` dans `eco_idle_watcher.conf`) avant de déclencher l'extinction automatique (de `pve1` seul en `eco_plus`, ou de `pve2` puis `pve1` ensemble en `eco`).

## Cycle de maintenance quotidienne (`daily_maintenance.yml`)

Déclenché chaque matin à 07h00 par `pve-daily-maintenance.timer` (ou manuellement depuis la Section 4 du dashboard / CLI `daily_maintenance.bash [--force]`) pour les modes listés dans `daily_maintenance_modes` (`eco_plus`, `eco`, `pve1`, `pve2`) :

1. **Verrouillage & protection Idle :** attend son tour via `flock -w 3600`, met à jour `last_action_epoch` et réveille `pve1` + `pve2`.
2. **Désarmement temporaire HA** si un watchdog est actif.
3. **Réplication ZFS (`pvesr`) :** corrige automatiquement le sens d'un job si l'invité a changé de nœud, puis exécute `pvesr run` sur tout job plus ancien que `daily_repl_max_age_sec` (12 h par défaut, ou tous si `--force`).
4. **Sauvegardes Proxmox (`vzdump`) intelligentes :** lit `/cluster/backup`, ignore les invités déjà sauvegardés depuis moins de `daily_backup_max_age_sec` (18 h), **migre temporairement l'invité** vers le nœud disposant du stockage de sauvegarde s'il n'est pas local, exécute `vzdump --remove 0`, puis **ramène l'invité sur son nœud d'origine**.
5. **Sauvegardes externes Zero-Transit :** exécute `task_external_backups.yml` si `external_backups_enabled: true` (voir [EXTERNAL-BACKUPS.md](../EXTERNAL-BACKUPS.md)).
6. **Restauration du mode initial :** réapplique `switch_mode_tasks.yml` vers le mode actif d'avant maintenance (avec `stop_non_onboot: false` pour ne pas couper un invité lancé manuellement).

## Politique de stockage Ceph (`inventory/group_vars/all/ceph.yml`)

Le comportement Ceph est entièrement piloté par variables pour s'adapter à d'autres infrastructures :

| Variable | Valeurs | Effet |
|---|---|---|
| `ceph_enabled` | `true` / `false` | Active ou désactive complètement Ceph dans les sondes et transitions. |
| `ceph_storage_migration_policy` | `ha`, `all`, `tagged`, `none` | Sélectionne les invités migrés vers Ceph (`ha` = uniquement ceux déclarés en HA). |
| `ceph_migrate_rootfs_only` | `true` / `false` | Si `true`, migre uniquement `rootfs` (LXC) ou le disque de boot (VM) ; les mountpoints (`mp*`) et disques secondaires restent sur ZFS. |
| `ceph_fallback_local_storage` | ex. `zfs-ssd-fast` | Stockage ZFS source (aller) et destination (retour). |
| `ceph_spindown_hdd_when_stopped` | `true` / `false` | Envoie `hdparm -y` aux disques rotatifs (`rotational == 1`) lors de l'arrêt de Ceph. |

### Coexistence Ceph + Réplication ZFS (`pvesr`)

* **Invité hors-HA** (sous politique `ha`) : ses disques et son job `pvesr` ne sont jamais modifiés en mode `ceph`.
* **Invité HA mixte** (`rootfs` sur `zfs-ssd-fast` + `mp0` sur ZFS bulk/sensitive) : seul `rootfs` passe sur `ceph-rbd` avec `replicate=0`. Le job `pvesr` est conservé et `pvesr run --id <JOB_ID>` purge uniquement le snapshot de `rootfs` sans toucher aux mountpoints répliqués.
* **Invité HA 100 % système** : le job `pvesr` est enregistré dans `state/ceph_saved_repl.json`, supprimé puis recréé automatiquement lors du retour vers ZFS.
