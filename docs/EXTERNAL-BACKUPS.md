# Sauvegardes externes Zero-Transit (`bkp-pull-stream` v3.2.0)

[← Installation](INSTALLATION.md) | [Sécurité →](SECURITY.md)

Ce module étend `daily_maintenance.yml` pour sauvegarder le contrôleur et des serveurs externes (ex. VPS derrière WireGuard) directement sur le stockage ZFS BULK de `pve1`, **sans fichier temporaire sur la source, sans `ssh ... "sudo bash"` brut et sans transit par le contrôleur pour les VM distantes**.

## 1. Architecture Zero-Transit (`delegate_to` + `become: true`)

`task_external_backups.yml` délègue chaque cible à `task_external_backups_target.yml`. Toutes les opérations sur `pve1` utilisent nativement `delegate_to: "{{ external_backups_storage_node }}"` et `become: true` (mot de passe `sudo` fourni en RAM par `ansible-vault`). Chaque pilier utilise `failed_when: false`, `sudo -n` et des garde-fous `timeout` (`1800s` ZFS, `900s` Projets, `--timeout=120` I/O `rsync`) : un échec n'interrompt jamais la restauration du mode actif en fin de maintenance.

| Source | Méthode | Sens SSH | Système ZFS (`zfs_sync`) | Dossiers Projets (`projects`) |
| :--- | :---: | :--- | :--- | :--- |
| **Contrôleur (`ctrl-hq-01`)** | `local_push` | Contrôleur → `pve1` (`ansible`) | `zfs-hdd-bulk/pbs-staging/<id>` | `rsync -rltRs --inplace` direct vers `files/Backups/...` |
| **VM externe (`198.18.99.10`)** | `remote_pull` | `pve1` → `VM:22` (`bkp-pull`) | `zfs-hdd-bulk/pbs-staging/<id>` | `rsync -rltR --inplace` direct depuis `pve1` vers `files/Backups/...` |

### Modèle Zero-Trust sur les VM externes
* Aucun flux sortant ouvert depuis la VM externe vers le LAN ou `pve1`.
* `pve1` utilise une clé SSH dédiée (`/root/.ssh/id_ed25519_bkp_pull`) vers le compte système `bkp-pull` sans shell.
* Dans `/var/lib/bkp-pull/.ssh/authorized_keys`, `command="sudo /usr/local/sbin/bkp-pull-stream.bash",no-port-forwarding,no-X11-forwarding,no-agent-forwarding,no-pty` n'autorise que la lecture seule (`rrsync -ro /`, `projects`, `full_img`).

## 2. Pilotage dynamique par `deploy-map.csv` ou manuel (`.conf`)

Depuis `bkp-pull-stream.bash` **`v3.2.0`**, les chemins sauvegardés par le pilier `projects` peuvent être dérivés automatiquement d'un inventaire CSV de déploiement (`projet;machine;type_source;chemin_source;chemin_cible;...;actif`) — ou rester 100 % manuels :

| Cible | Fichier de configuration | Mode automatique `deploy_map` | Mode manuel `conf` (ou repli auto si CSV absent) |
| :--- | :--- | :--- | :--- |
| **Contrôleur (`local_push`)** | `/usr/local/sbin/bkp-pull-stream.conf` | `SOURCE_CHEMINS_PROJETS="deploy_map"` + `DEPLOY_MAP_FILE` + `DEPLOY_MAP_MACHINE` + `CHEMINS_PROJETS_EXTRA` (certificats TLS, QDevice, `state/`). | `SOURCE_CHEMINS_PROJETS="conf"` → utilise `CHEMINS_PROJETS`. |
| **VM externe (`remote_pull`)** | `inventory/group_vars/all/external_backups.yml` | `projects_source: "deploy_map"` + `deploy_map_machine` + `projects_extra_paths` (`etc/letsencrypt`, `var/www`). | `projects_source: "conf"` → utilise `projects_paths`. |

Vérifier à tout moment la liste résolue sur le contrôleur :
```bash
sudo /usr/local/sbin/bkp-pull-stream.bash --print-paths
```

## 3. Les 3 piliers, ZFS et préparation PBS

1. **`zfs_sync` (Système complet incrémental + snapshot 30 j) :**
   * Datasets `zfs-hdd-bulk/pbs-staging/<id>` (`compression=zstd`, `acltype=posixacl`, `xattr=sa`, `atime=off`).
   * `rsync -aAX --inplace --numeric-ids --delete --timeout=120` avec exclusions obligatoires des pseudo-FS (`/proc/*`, `/sys/*`, `/dev/*`, `/run/*`, `/tmp/*`, `/mnt/*`, `/media/*`, `/lost+found`, `/var/cache/apt/archives/*`, `/var/tmp/*`).
   * Snapshot `@bkp-YYYYMMDD-HHMM`, vérification santé `zpool status -x` + fichier sentinelle (`etc/passwd`) et purge automatique au-delà de 30 jours. Prêt pour export `proxmox-backup-client` vers PBS.
2. **`projects` (Fichiers Projets lisibles dans un cloud/Nextcloud) :**
   * Transfert incrémental direct + contrôle de sentinelle + `chown` différentiel (`external_backups_chown: "auto"` aligne automatiquement sur l'UID:GID du dossier parent sans réécrire les fichiers conformes).
3. **`full_img` (Image disque brute `.img.gz`, optionnel) :**
   * En `local_push`, flux `dd | pigz -1` via sas temporaire `/var/tmp/pve-bkp-incoming` (`ansible:ansible`, `0700`) sur `pve1` (zéro `sudo tee` via SSH).
   * Validation intégrale (`pigz -t`, table de partitions `sfdisk -d`, `sha256sum -c`) avant renommage atomique et purge au-delà de 35 jours.

## 4. Règles `sudoers` requises (ordre lexical ASCII critique)

> Dans `/etc/sudoers.d/`, les chiffres (`0-9`) sont lus **avant** les lettres (`a-z`), et **la dernière règle correspondante l'emporte**. Si vous avez un fichier `/etc/sudoers.d/ansible` contenant `ansible ALL=(ALL:ALL) ALL`, ne nommez **jamais** vos exceptions `02_ansible_bkp` : elles seraient annulées. Nommez-les **`/etc/sudoers.d/pull_ansible_bkp`** (`p` > `a`).

* **Sur le contrôleur :** installer `scripts/external-backups/pull_ansible_bkp.sudoers.example` dans `/etc/sudoers.d/pull_ansible_bkp` (`0440`).
* **Sur le nœud de stockage `pve1` :** installer `scripts/external-backups/pull_ansible_bkp_pve1.sudoers.example` dans `/etc/sudoers.d/pull_ansible_bkp` (`0440`, autorise uniquement `/usr/bin/rsync --server *`).
* **Sur chaque VM externe :** installer `scripts/external-backups/bkp-pull.sudoers.example` dans `/etc/sudoers.d/bkp-pull` (`0440`).

## 5. Ajouter une nouvelle VM externe

1. **Sur `pve1` (`root`) :**
   ```bash
   zfs create zfs-hdd-bulk/pbs-staging/<id_machine>
   chmod 700 /zfs-hdd-bulk/pbs-staging/<id_machine>
   ssh-keyscan -t ed25519 198.18.99.10 >> /root/.ssh/known_hosts
   ```
2. **Sur la nouvelle VM (`root`) :** installer `rsync rrsync pigz`, créer l'utilisateur système `bkp-pull`, copier `bkp-pull-stream.bash` (`0750`) + `bkp-pull-stream.conf` (`0640`) dans `/usr/local/sbin/`, poser `/etc/sudoers.d/bkp-pull` (`0440`), et autoriser `/root/.ssh/id_ed25519_bkp_pull.pub` dans `/var/lib/bkp-pull/.ssh/authorized_keys` avec `command="sudo /usr/local/sbin/bkp-pull-stream.bash",no-port-forwarding,no-X11-forwarding,no-agent-forwarding,no-pty`.
3. **Sur le pare-feu :** autoriser `pve1` (`198.18.10.1`) → `198.18.99.10:22/TCP`.
4. **Sur le contrôleur (`inventory/group_vars/all/external_backups.yml`) :** ajouter l'entrée dans `external_backups_targets`.

## 6. Audit historique (`zfs diff`) et restauration

```bash
# Lister les snapshots et comparer deux dates sur pve1 (en root)
zfs list -t snapshot -r zfs-hdd-bulk/pbs-staging
zfs diff zfs-hdd-bulk/pbs-staging/<id>@bkp-DATE1 \
         zfs-hdd-bulk/pbs-staging/<id>@bkp-DATE2

# Comparer un fichier precis entre deux snapshots
diff -u \
  /zfs-hdd-bulk/pbs-staging/<id>/.zfs/snapshot/bkp-DATE1/etc/nginx/nginx.conf \
  /zfs-hdd-bulk/pbs-staging/<id>/.zfs/snapshot/bkp-DATE2/etc/nginx/nginx.conf
```

* **Restauration bare-metal (contrôleur) :** partitionner le nouveau support, réinjecter le snapshot via `rsync -aAX --numeric-ids --delete`, aligner les `PARTUUID` dans `fstab` / `cmdline.txt` et recréer `/proc /sys /dev /run /tmp /mnt /media`.
* **Restauration VM externe :** déployer une image OS vierge, réinstaller les paquets applicatifs, puis réinjecter uniquement les dossiers de configuration et données depuis `.zfs/snapshot/bkp-YYYYMMDD-HHMM/` via `rsync -aAXR --numeric-ids`.
