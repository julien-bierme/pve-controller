# Sauvegardes externes Zero-Transit (Contrôleur & VM externes)

Ce module étend le cycle `daily_maintenance.yml` pour sauvegarder le contrôleur Raspberry Pi et les serveurs externes (ex. VM cloud derrière WireGuard) directement sur le stockage ZFS BULK de `pve1`, sans fichier temporaire sur la source ni transit par le Raspberry Pi.

## Architecture et flux réseau

Le Raspberry Pi orchestre les tâches via Ansible, mais délègue le tirage des machines distantes directement au nœud de stockage (`pve1`).

| Source | Méthode | Sens SSH | Destination système (`zfs_sync`) | Destination Projets (`projects`) |
|---|---|---|---|---|
| **Contrôleur Pi** | `local_push` | Pi → `pve1` | `zfs-hdd-bulk/pbs-staging/<id>` | Copie locale `rsync --inplace` depuis `pbs-staging` vers `files/Backups/...` |
| **VM externe (WireGuard)** | `remote_pull` | `pve1` → `VM:22` | `zfs-hdd-bulk/pbs-staging/<id>` | Copie locale `rsync --inplace` depuis `pbs-staging` vers `files/Backups/...` |

### Modèle Zero-Trust sur les VM externes
* Aucun accès sortant n'est ouvert depuis la VM externe vers le LAN ou `pve1`.
* `pve1` utilise une clé SSH dédiée (`/root/.ssh/id_ed25519_bkp_pull`) vers un compte dédié `bkp-pull` sans shell interactif.
* Dans `authorized_keys`, l'option `command="sudo /usr/local/sbin/bkp-pull-stream.bash"` restreint strictement les appels aux modes autorisés (`rrsync -ro /` en lecture seule pour `zfs_sync`, `projects`, `full_img`).

## Stockage ZFS, sobriété d'écriture et préparation PBS

1. **Datasets ZFS dédiés (`zfs-hdd-bulk/pbs-staging/<id>`)** :
   * Créés avec `compression=zstd`, `acltype=posixacl`, `xattr=sa` et `atime=off`, totalement isolés des conteneurs LXC/VM.
   * Synchronisés en incrémental `rsync -aAX --inplace --numeric-ids --delete` pour conserver 100 % des métadonnées Linux tout en évitant la réécriture des blocs inchangés.
   * Un snapshot ZFS en lecture seule (`@bkp-YYYYMMDD-HHMM`) est créé après chaque synchronisation, vérifié via un fichier sentinelle (`etc/passwd`) et l'état du pool (`zpool status -x`), avec purge automatique au-delà de **30 jours**.
2. **Dossiers Projets incrémentaux (`files/Backups/...`)** :
   * Alimentés localement sur `pve1` depuis `pbs-staging` via `rsync -rltR --inplace --delete` (0 transfert réseau supplémentaire).
   * Application d'un `chown` différentiel automatique (`external_backups_chown: "auto"` ou `"UID:GID"`) pour l'accès en lecture depuis Nextcloud/YunoHost sans modifier les fichiers déjà conformes.
   * Repli automatique : si `zfs_sync.enabled` vaut `false`, seuls les chemins de `projects_paths` sont synchronisés directement.
3. **Images brutes mensuelles (`full_img`, optionnel)** :
   * Flux `dd | pigz -1` écrit en `.tmp` sur `pve1`, validé intégralement par `pigz -t`, contrôle de table de partitions `sfdisk -d` et `sha256sum -c` avant renommage atomique.
   * Désactivable par machine (`enabled: false`) pour éviter les lectures séquentielles lourdes sur VM cloud ou SSD vieillissants.
4. **Transition Proxmox Backup Server (PBS)** :
   * Les datasets `zfs-hdd-bulk/pbs-staging/<id>` constituent déjà un staging natif compatible `proxmox-backup-client` (export `.pxar` dédupliqué sans binaire ARM64 à maintenir sur les cibles).

## Surveillance (Sonde 10) et interface Web

* **Sonde 10 (`playbooks/checks/check_external_backups.yml`)** : lit `state/external_backups_status.json` à chaque `probe_cluster.bash` (même lorsque les nœuds PVE sont éteints) et vérifie la conformité par type (`max_age_days` : 7 jours pour `zfs_sync` et `projects`, 35 jours pour `full_img`, ou `DISABLED` → `N/A`).
* **Cache hors-ligne (Section 4)** : `run_all_checks.yml` conserve le dernier relevé des réplications `pvesr` et des sauvegardes `vzdump` dans `state/cluster_status.json` (`from_cache: true`) lorsque tous les PVE sont éteints.
* **Section 5 du dashboard** : affiche pour chaque machine la dernière date, la durée totale et l'état des 3 piliers (`Image complète`, `Système ZFS`, `Dossiers Projets`).

## Ajouter une nouvelle VM externe

Les modèles prêts à copier se trouvent dans scripts/external-backups/bkp-pull-stream.bash, scripts/external-backups/bkp-pull-stream.conf.defaults et scripts/external-backups/bkp-pull.sudoers.example (et 02_ansible_bkp.sudoers.example pour le contrôleur).

1. **Sur `pve1` (en `root`)** : créer le dataset enfant et enregistrer l'empreinte SSH :
   ```bash
   zfs create zfs-hdd-bulk/pbs-staging/<id_machine>
   chmod 700 /zfs-hdd-bulk/pbs-staging/<id_machine>
   ssh-keyscan -t ed25519 <IP_VM> >> /root/.ssh/known_hosts
   ```
2. **Sur la nouvelle VM (en `root`)** : installer `rsync rrsync pigz`, créer le compte `bkp-pull`, déployer `/usr/local/sbin/bkp-pull-stream.{bash,conf}` + `/etc/sudoers.d/bkp-pull`, et autoriser la clé publique `/root/.ssh/id_ed25519_bkp_pull.pub` de `pve1` avec `command="sudo /usr/local/sbin/bkp-pull-stream.bash"`.
3. **Sur pfSense** : autoriser `pve1` → `<IP_VM>:22/TCP`.
4. **Sur le contrôleur (`inventory/group_vars/all/external_backups.yml`)** : ajouter une entrée dans `external_backups_targets`.

## Consulter l'historique (`zfs diff`) et restaurer

### Voir les modifications dans le temps (sur `pve1` en `root`)
```bash
# Lister les snapshots disponibles
zfs list -t snapshot -r zfs-hdd-bulk/pbs-staging

# Lister les ajouts (+), modifications (M) et suppressions (-) entre deux dates
zfs diff zfs-hdd-bulk/pbs-staging/<id>@bkp-DATE1 \
         zfs-hdd-bulk/pbs-staging/<id>@bkp-DATE2

# Comparer un fichier precis ligne par ligne
diff -u \
  /zfs-hdd-bulk/pbs-staging/<id>/.zfs/snapshot/bkp-DATE1/etc/nginx/nginx.conf \
  /zfs-hdd-bulk/pbs-staging/<id>/.zfs/snapshot/bkp-DATE2/etc/nginx/nginx.conf
```

### Restauration
* **Raspberry Pi (bare-metal)** : partitionner/formater le support neuf (`boot/firmware` FAT32 + `/` ext4), monter les deux partitions sous `/mnt/newroot`, réinjecter le snapshot via `rsync -aAX --numeric-ids --delete`, mettre à jour les `PARTUUID` dans `/mnt/newroot/etc/fstab` et `/mnt/newroot/boot/firmware/cmdline.txt`, puis recréer `/proc /sys /dev /run /tmp /mnt /media`.
* **VM cloud externe** : déployer une image officielle vierge, réinstaller les paquets applicatifs, puis réinjecter uniquement les dossiers de configuration et données depuis `.zfs/snapshot/bkp-YYYYMMDD-HHMM/` via `rsync -aAXR --numeric-ids` avant de recharger `nftables`, WireGuard et Nginx.
