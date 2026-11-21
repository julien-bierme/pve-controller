# Modes d'exploitation, Détection Idle & Ceph

[← Architecture](ARCHITECTURE.md) | [Installation →](INSTALLATION.md)

## Conventions Proxmox obligatoires

L'orchestrateur s'appuie sur les métadonnées natives de Proxmox :

* **Tag `home-pve1` ou `home-pve2`** sur chaque CT/VM : définit le serveur nominal utilisé dans les modes bi-nœuds (`eco`, `replication`, `ha`, `ceph`).
* **Option `Start at boot` (`onboot=1` / `onboot=0`)** : les invités `onboot=1` sont automatiquement démarrés lors d'une transition vers un mode 24/7 ; les invités `onboot=0` sont arrêtés avant migration (sauf option `--keep-running`).
* **Ressources HA** : les CT/VM à basculer en HA (et éligibles à Ceph sous politique `ha`) doivent être déclarés dans *Datacenter → HA*. L'orchestrateur alterne leur état entre `started` et `ignored`.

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

1. **Phase 0** : réinitialisation des compteurs Idle et exécution des 9 sondes.
2. **Phase 1** : réveil WoL ciblé (un ou deux nœuds selon besoin de migration, mode cible ou sortie de Ceph).
3. **Phase 2** :
   * Désarmement de la HA (`ignored`) avant tout mouvement.
   * *Si sortie de `ceph`* : démarrage temporaire de Ceph si arrêté → rapatriement de **tous** les volumes Ceph vers le stockage local ZFS → restauration des options `replicate` et jobs `pvesr` → barrière `guests_on_ceph_count == 0` → `pvesm set <pool> --disable 1` → pose des flags `noout`, `norebalance`, `nobackfill`, `norecover` → arrêt ordonné OSD → MGR → MON → désactivation des targets systemd → `hdparm -y` sur HDD mécaniques.
   * *Si entrée en `ceph`* : activation et démarrage ordonné MON → MGR → OSD → retrait des flags de maintenance → attente de tous les OSD `up` → `pvesm set <pool> --disable 0`.
4. **Phase 3** : arrêt des invités `onboot=0` (si activé) → migration des invités vers leur nœud cible → *si entrée en `ceph`*, déplacement des volumes éligibles ZFS → Ceph.
5. **Phase 4** : démarrage des invités `onboot=1` → activation ou suspension de `pvesr` → armement de la HA (pour `ha` et `ceph`).
6. **Phase 5** : extinction sécurisée du nœud excédentaire (`pve2` en `eco_plus`/`pve1`, `pve1` en `pve2`).
7. **Phase 6** : audit final (9 sondes), assertion stricte de conformité et écriture de `state/current_mode.json`.

## Détection d'inactivité (Idle) et sondage passif

En modes `eco_plus` et `eco`, `eco_idle_watcher.bash` évalue l'éligibilité à l'extinction à partir des Sondes 6 et 7. Un nœud est maintenu allumé si **un seul** critère bloque :

* Session SSH ouverte sur l'hôte Proxmox ou à l'intérieur d'un CT surveillé.
* Processus d'administration en cours (`apt`, `dpkg`, `rsync`, `borg`, `restic`, `tar`, `vzdump`, etc.).
* Trafic réseau dépassant `check_net_kbps_threshold` (Ko/s).
* Activité HTTP/HTTPS récente dans les logs Nginx du CT (`check_nginx_recent_sec`, avec regex d'exclusion `ignore_nginx_patterns` pour `127.0.0.1`, `/status.php`, `/cron.php`, `favicon.ico`).
* Temps d'uptime du CT inférieur à `min_uptime_sec` (évite une extinction juste après un réveil).
* Tâche Proxmox active (backup, migration, réplication).

**Disponibilité Web passive (`Web443`)** : la Sonde 7 vérifie l'écoute du port Web du CT via `pct exec <VMID> -- ss -tlnH` et non via une connexion TCP active. Aucun paquet n'est envoyé à Nginx et aucune ligne parasite n'est écrite dans `access.log`, préservant l'exactitude de la détection d'inactivité.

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