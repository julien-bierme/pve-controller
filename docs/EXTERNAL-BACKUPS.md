# Sauvegardes externes Zero-Transit (Contrôleur & VM externes)

[← Accueil](linux/pve-controller/README.md) | [Exploitation →](docs/OPERATIONS.md)

Ce module étend le cycle `daily_maintenance.yml` pour sauvegarder le contrôleur Raspberry Pi et les serveurs externes (ex. VM cloud derrière WireGuard) directement sur le stockage ZFS BULK de `pve1`, sans fichier temporaire sur la source ni transit par le Raspberry Pi.

## Architecture et flux réseau

Le Raspberry Pi orchestre les tâches via Ansible (`playbooks/tasks/task_external_backups.yml` et `task_external_backups_target.yml`), mais délègue l'ensemble des opérations privilégiées sur le nœud de stockage (`pve1`) via **`delegate_to: "{{ external_backups_storage_node }}"` + `become: true`** (consommant nativement `host_vars/<node>/vault.yml`, sans aucun appel `ssh ... "sudo bash"` brut).

| Source | Méthode | Sens SSH | Destination système (`zfs_sync`) | Destination Projets (`projects`) |
|---|---|---|---|---|
| **Contrôleur Pi** | `local_push` | Pi → `pve1` | `zfs-hdd-bulk/pbs-staging/<id>` (`push_rsync`) | Sync directe incrémentale `push_projects` vers `files/Backups/...` (ou copie locale depuis `pbs-staging`) |
| **VM externe (WireGuard)** | `remote_pull` | `pve1` → `VM:22` | `zfs-hdd-bulk/pbs-staging/<id>` (`rrsync -ro /`) | Pull direct incrémental `rsync -rltR` (`ControlMaster`) vers `files/Backups/...` |

### Modèle Zero-Trust sur les VM externes et sur le nœud de stockage
* Aucun accès sortant n'est ouvert depuis la VM externe vers le LAN ou `pve1`.
* `pve1` utilise une clé SSH dédiée (`/root/.ssh/id_ed25519_bkp_pull`) vers un compte dédié `bkp-pull` sans shell interactif.
* Dans `authorized_keys`, l'option `command="sudo /usr/local/sbin/bkp-pull-stream.bash"` restreint strictement les appels aux modes autorisés (`rrsync -ro /` en lecture seule pour `zfs_sync`, `projects`, `full_img`).
* Pour `full_img` en mode `local_push`, le flux est reçu dans un sas temporaire dédié (`/var/tmp/pve-bkp-incoming`, `0700`, appartenant à `ansible`) puis déplacé, vérifié et déplacé en `root` par Ansible sur `pve1` (zéro `sudo tee` distant).

## Référence de `bkp-pull-stream.bash` (`v3.1.0`)

Le script `scripts/external-backups/bkp-pull-stream.bash` est déployé dans `/usr/local/sbin/bkp-pull-stream.bash` (`0750`, `root:root`) avec sa configuration `/usr/local/sbin/bkp-pull-stream.conf` (`0640`, `root:root`). Il expose 5 modes stricts :

| Mode / Déclencheur | Contexte d'appel | Comportement |
|---|---|---|
| `rsync --server --sender *` *(via `SSH_ORIGINAL_COMMAND`)* | VM externe (`remote_pull`) | Exécute `exec /usr/bin/rrsync -ro /` (lecture seule stricte pour `zfs_sync` et `projects`). |
| `projects` | Flux `stdout` (`remote_pull` ou local) | Diffuse une archive `tar` compressée (`pigz`/`gzip`) des chemins listés dans `CHEMINS_PROJETS`. |
| `full_img` | Flux `stdout` (`remote_pull` ou `local_push`) | Exécute `fstrim` (si `EXEC_FSTRIM=true`), `sync`, puis `dd bs=4M \| pigz/gzip` sur `DISQUE_SYSTEME`. |
| `push_rsync` *(local uniquement, refuse `SSH_ORIGINAL_COMMAND`)* | Contrôleur (`local_push`) | Pousse `/` en `rsync -aAX --inplace --numeric-ids --delete` vers `DEST_RSYNC_SSH:DEST_RSYNC_DIR` (`--rsync-path="sudo /usr/bin/rsync"`). |
| `push_projects` *(local uniquement, refuse `SSH_ORIGINAL_COMMAND`)* | Contrôleur (`local_push`) | Pousse uniquement `CHEMINS_PROJETS` en `rsync -rltRs --inplace --delete --delete-excluded` (`-s` protège les espaces) vers `DEST_RSYNC_SSH:DEST_PROJ_DIR`. |

### Variables de `bkp-pull-stream.conf`

| Variable | Usage |
|---|---|
| `DISQUE_SYSTEME` | Périphérique bloc pour `full_img` (ex. `/dev/sda` ou `/dev/mmcblk0`). |
| `CHEMINS_PROJETS` | Liste des dossiers projets séparés par des espaces. |
| `EXCLUSIONS_PROJETS` / `EXCLUSIONS_RSYNC` | Motifs `--exclude` (ex. `*.tmp`, `/proc/*`, `*/SAUVEGARDES_1MOIS`). |
| `NIVEAU_GZIP` / `EXEC_FSTRIM` / `BIN_RRSYNC` | Niveau de compression (`1`), activation `fstrim`, chemin `/usr/bin/rrsync`. |
| `USER_SSH_LOCAL` | Compte local portant la clé SSH vers `pve1` (ex. `ansible` ; vide sur VM externe). |
| `DEST_RSYNC_SSH` | Cible SSH `ansible@198.18.10.1` (vide sur VM externe). |
| `DEST_RSYNC_DIR` / `DEST_PROJ_DIR` | Chemins cibles sur `pve1` pour `push_rsync` (mountpoint ZFS) et `push_projects` (dossier Projets). |

### Matrice des règles `sudoers` minimales

| Machine | Fichier `/etc/sudoers.d/` | Règle minimale exacte |
|---|---|---|
| **Contrôleur** | `02_ansible_bkp` | `ansible ALL=(root) NOPASSWD: /usr/local/sbin/bkp-pull-stream.bash projects, /usr/local/sbin/bkp-pull-stream.bash full_img, /usr/local/sbin/bkp-pull-stream.bash push_rsync, /usr/local/sbin/bkp-pull-stream.bash push_projects` |
| **Nœud ZFS (`pve1`)** | `02_ansible_bkp` | `ansible ALL=(root) NOPASSWD: /usr/bin/rsync --server *` |
| **VM externe** | `bkp-pull` | `Defaults:bkp-pull env_keep += "SSH_ORIGINAL_COMMAND"` + `bkp-pull ALL=(root) NOPASSWD: /usr/local/sbin/bkp-pull-stream.bash` |

## Stockage ZFS, sobriété d'écriture et préparation PBS

1. **Datasets ZFS dédiés (`zfs-hdd-bulk/pbs-staging/<id>`)** :
   * Créés avec `compression=zstd`, `acltype=posixacl`, `xattr=sa` et `atime=off`, totalement isolés des conteneurs LXC/VM.
   * Synchronisés en incrémental `rsync -aAX --inplace --numeric-ids --delete` (tolérant le code retour `24` de fichiers volatils en cours de rotation) pour conserver 100 % des métadonnées Linux tout en évitant la réécriture des blocs inchangés.
   * Un snapshot ZFS en lecture seule (`@bkp-YYYYMMDD-HHMM`) est créé après chaque synchronisation, vérifié via un fichier sentinelle (`etc/passwd`) et l'état du pool (`zpool status -x`), avec purge automatique au-delà de **30 jours**.
2. **Dossiers Projets incrémentaux (`files/Backups/...`)** :
   * Synchronisés en incrémental (`rsync -rltR --inplace --delete --delete-excluded`, tolérant `rc=23` lorsqu'un chemin optionnel de `projects_paths` n'existe pas sur la cible) avec contrôle d'une sentinelle `sentinel_projects`.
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

Les modèles prêts à copier se trouvent dans `scripts/external-backups/bkp-pull-stream.bash`, `scripts/external-backups/bkp-pull-stream.conf.defaults` et `scripts/external-backups/bkp-pull.sudoers.example` (et `02_ansible_bkp.sudoers.example` pour le contrôleur).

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
