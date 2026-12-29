# Installation pas à pas

[← Modes & Ceph](MODES.md) | [Sécurité →](SECURITY.md)

Les exemples utilisent les adresses fictives **RFC 2544** suivantes : `pve1` (`198.18.10.1`), `pve2` (`198.18.10.2`), contrôleur (`198.18.10.254`).

## 1. Prérequis sur les nœuds Proxmox (`pve1` et `pve2`)

Les deux nœuds doivent déjà former un cluster Proxmox VE fonctionnel, sur la **même version majeure/mineure** de Proxmox (et de Ceph si utilisé).

### A. Paquets et utilisateur d'orchestration `ansible`

Sur chaque nœud Proxmox (`pve1` et `pve2`, en `root`) :

```bash
apt update && apt install -y jq hdparm corosync-qdevice rsync pigz

useradd -m -s /bin/bash ansible
mkdir -p /home/ansible/.ssh
chmod 700 /home/ansible/.ssh
chown -R ansible:ansible /home/ansible/.ssh
```

Choisir ensuite l'un des deux modes `sudo` ci-dessous (attention : le fichier dans `/etc/sudoers.d/` ne doit contenir **aucun point** dans son nom, sinon `sudo` l'ignore) :

#### Option 1 — Mise en route rapide (lab isolé)
```bash
echo "ansible ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/01_ansible
chmod 440 /etc/sudoers.d/01_ansible
visudo -cf /etc/sudoers.d/01_ansible
```

#### Option 2 — Posture Zero-Trust recommandée (Zero `NOPASSWD: ALL` + `ansible-vault` + audit `sudo-io`)
1. Définir un mot de passe aléatoire unique (36 caractères) pour `ansible` sur **chaque** nœud (`passwd ansible` — ne jamais utiliser `passwd -l` qui empêcherait `sudo`).
2. Configurer `/etc/sudoers.d/ansible` sans `NOPASSWD` et avec `timestamp_timeout=0` :
   ```bash
   cat << 'EOF' > /etc/sudoers.d/ansible
   Defaults:ansible log_input, log_output
   Defaults:ansible syslog=authpriv
   Defaults:ansible timestamp_timeout=0
   ansible ALL=(ALL:ALL) ALL
   EOF
   chmod 0440 /etc/sudoers.d/ansible
   visudo -cf /etc/sudoers.d/ansible
   ```
3. *(Uniquement sur le nœud de stockage ZFS BULK si `external_backups_enabled: true` en mode `local_push`)* : autoriser uniquement la réception `rsync` sans shell :
   ```bash
   echo "ansible ALL=(root) NOPASSWD: /usr/bin/rsync --server *" > /etc/sudoers.d/02_ansible_bkp
   chmod 0440 /etc/sudoers.d/02_ansible_bkp
   visudo -cf /etc/sudoers.d/02_ansible_bkp
   ```

### B. Token API Proxmox (sur `pve1` uniquement, répliqué via `/etc/pve`)

```bash
pveum user add ansible@pam --comment "Orchestrateur pve-controller"
pveum aclmod / -user ansible@pam -role Administrator
pveum user token add ansible@pam controller-token --privsep 0
```

Conserver la valeur UUID affichée (elle n'est visible qu'une seule fois).

### C. Tags Proxmox et Wake-on-LAN

1. Dans le BIOS/UEFI de chaque serveur, activer **Wake-on-LAN** et vérifier côté Linux que `ethtool <iface>` affiche `Wake-on: g`.
2. Sur chaque CT/VM du cluster, ajouter le tag `home-pve1` ou `home-pve2` correspondant à son nœud nominal, et configurer `Start at boot` (`onboot`) ainsi que l'ordre de démarrage (`startup: order=...`).

## 2. Préparation du contrôleur (Raspberry Pi / Debian / Ubuntu)

### A. Dépendances et utilisateur `ansible`

```bash
sudo apt update
sudo apt install -y git ansible python3 jq wakeonlan nginx corosync-qnetd openssl rsync

sudo useradd -m -s /bin/bash ansible
sudo -u ansible ssh-keygen -t ed25519 -f /home/ansible/.ssh/id_ed25519 -N ""
```

Copier `/home/ansible/.ssh/id_ed25519.pub` dans `/home/ansible/.ssh/authorized_keys` (droits `600`, de préférence avec les restrictions `from="198.18.10.254/32",no-port-forwarding,no-X11-forwarding,no-agent-forwarding` — voir [SECURITY.md](SECURITY.md)) sur `pve1` et `pve2`, puis enregistrer les empreintes SSH (`host_key_checking = True`) et vérifier la connexion :

```bash
sudo -u ansible ssh-keyscan -t ed25519 198.18.10.1 198.18.10.2 >> /home/ansible/.ssh/known_hosts
sudo -u ansible ssh ansible@198.18.10.1 "hostname"
sudo -u ansible ssh ansible@198.18.10.2 "hostname"
```

### B. Raccordement du QDevice (3e vote Quorum)

Depuis `pve1` (en `root`, avec accès SSH temporaire vers le contrôleur pour l'échange de certificat `qnetd`) :

```bash
pvecm qdevice setup 198.18.10.254
pvecm status
```

`pvecm status` doit afficher `Total votes: 3`, `Quorum: 2`, avec `Qdevice` actif sur le port `5403`.

### C. Clonage du projet et configuration depuis les `.defaults` et `.conf.example`

En tant qu'utilisateur `ansible` sur le contrôleur :

```bash
cd /home/ansible
git clone <URL_DEPOT> pve-controller
cd pve-controller

# Inventaires et variables
cp inventory/hosts.yml.defaults inventory/hosts.yml
cp inventory/group_vars/all/main.yml.defaults inventory/group_vars/all/main.yml
cp inventory/group_vars/all/web_guests.yml.defaults inventory/group_vars/all/web_guests.yml
cp inventory/group_vars/all/ceph.yml.defaults inventory/group_vars/all/ceph.yml
cp inventory/group_vars/all/external_backups.yml.defaults inventory/group_vars/all/external_backups.yml

# Fichiers .conf des wrappers CLI
for F in scripts/*.conf.example
do
  cp "$F" "${F%.example}"
done

mkdir -p state && chmod 700 state
chmod 600 inventory/group_vars/all/main.yml
```

Éditer les 5 fichiers copiés dans `inventory/` avec vos valeurs réelles (IP, adresses MAC WoL, token API Proxmox, CT/VM Web surveillés, disques Ceph `/dev/disk/by-id/...`, cibles de sauvegardes externes). Si vous n'utilisez pas Ceph ou les sauvegardes externes, définir respectivement `ceph_enabled: false` et `external_backups_enabled: false`.

Générer la clé secrète d'authentification Web :

```bash
python3 -c 'import secrets; print(secrets.token_hex(32))' > /home/ansible/pve-controller/state/auth_secret.key
chmod 600 /home/ansible/pve-controller/state/auth_secret.key
```

### D. Raccordement `ansible-vault` (si Option 2 Zero-Trust retenue)

1. Créer la passphrase maître hors Git sur le contrôleur (64 caractères aléatoires, archivée dans votre gestionnaire de mots de passe) :
   ```bash
   sudo mkdir -p /etc/ansible
   openssl rand -base64 48 | tr -dc 'A-Za-z0-9@#%+=_' | head -c 64 | sudo tee /etc/ansible/.vault_pass >/dev/null
   sudo chown ansible:ansible /etc/ansible/.vault_pass
   sudo chmod 0400 /etc/ansible/.vault_pass
   ```
2. Référencer ce fichier dans `ansible.cfg` sous `[defaults]` :
   ```ini
   vault_password_file = /etc/ansible/.vault_pass
   ```
3. Créer les coffres chiffrés par nœud (`inventory/host_vars/pve1/vault.yml` et `pve2/vault.yml`) ainsi que le coffre API (`inventory/group_vars/all/vault.yml`) :
   ```bash
   mkdir -p inventory/host_vars/pve1 inventory/host_vars/pve2

   # Dans chacun : ansible_become_password: "<MDP_UNIQUE_DU_NOEUD>"
   ansible-vault create inventory/host_vars/pve1/vault.yml
   ansible-vault create inventory/host_vars/pve2/vault.yml

   # Dans group_vars/all/vault.yml : VAULT_PVE_API_TOKEN_SECRET: "<TOKEN_API_PVE>"
   ansible-vault create inventory/group_vars/all/vault.yml
   ```
   Puis référencer `pve_api_token_secret: "{{ VAULT_PVE_API_TOKEN_SECRET }}"` dans `inventory/group_vars/all/main.yml`.

> **Astuce Docs-as-Code / Déploiement sans `.git` en production :** pour une exploitation Zero-Trust stricte, vous pouvez conserver un clone Git en **lecture seule** dans `/opt/pve-controller-src` et synchroniser le code propre vers `/home/ansible/pve-controller` (sans `.git`, en préservant `state/` et en injectant les fichiers privés + liens symboliques `host_vars/` depuis votre dépôt d'infrastructure privé via un rôle Ansible dédié).

## 3. Services `systemd` et Reverse-Proxy Nginx

Les 5 unités prêtes à l'emploi sont fournies dans le dossier `systemd/` du dépôt.

### A. Unité Web sandboxée (`/etc/systemd/system/pve-controller-web.service`)

```ini
[Unit]
Description=Proxmox VE Infrastructure Web Controller
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=ansible
Group=ansible
WorkingDirectory=/home/ansible/pve-controller
Environment="HOME=/home/ansible"
Environment="PYTHONUNBUFFERED=1"
Environment="ANSIBLE_FORCE_COLOR=0"
Environment="PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
ExecStart=/usr/bin/python3 /home/ansible/pve-controller/web/web_controller.py 8080
Restart=always
RestartSec=3

# Durcissement Sandbox systemd
# Si le dashboard lance daily_maintenance avec local_push (sudo bkp-pull-stream)
# ou sudo-io local, conserver NoNewPrivileges=false, RestrictSUIDSGID=false et -/var/log/sudo-io.
# En l'absence de sudo local, NoNewPrivileges=true et RestrictSUIDSGID=true peuvent etre actives.
UMask=0077
NoNewPrivileges=false
ProtectSystem=strict
ReadWritePaths=/home/ansible/pve-controller/state /home/ansible/.ansible /tmp -/var/log/sudo-io
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
ProtectKernelLogs=true
ProtectClock=true
PrivateDevices=true
RestrictSUIDSGID=false
LockPersonality=true
RestrictRealtime=true
RestrictNamespaces=true
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
SystemCallArchitectures=native

[Install]
WantedBy=multi-user.target
```

### B. Installation et activation des 5 unités `systemd` (Web + Timers)

Le dossier `systemd/` contient également :
* `pve-eco-watcher.service` + `pve-eco-watcher.timer` : exécution toutes les 5 minutes (sonde de conformité + extinction automatique uniquement si le mode actif est `eco` ou `eco_plus`).
* `pve-daily-maintenance.service` + `pve-daily-maintenance.timer` : exécution quotidienne à `07:00` (réplication ZFS + `vzdump` + sauvegardes externes + retour au mode initial).

Installation et activation :

```bash
sudo cp /home/ansible/pve-controller/systemd/pve-*.service \
        /home/ansible/pve-controller/systemd/pve-*.timer \
        /etc/systemd/system/
sudo chmod 0644 /etc/systemd/system/pve-*.service /etc/systemd/system/pve-*.timer
sudo systemctl daemon-reload
sudo systemctl enable --now \
  pve-controller-web.service \
  pve-eco-watcher.timer \
  pve-daily-maintenance.timer
```

### C. Nginx HTTPS

Suivre la configuration complète (certificat TLS, rate-limiting, allowlist IP et masquage `/login`) dans [SECURITY.md](SECURITY.md).

## 4. Installation optionnelle de Ceph (`setup_ceph.yml`)

Prérequis : un disque dédié non monté par nœud Ceph, identifié par son chemin persistant `/dev/disk/by-id/...` (relevé via `lsblk` et `ls -l /dev/disk/by-id/`), renseigné dans `inventory/group_vars/all/ceph.yml`.

```bash
ansible-playbook -i /home/ansible/pve-controller/inventory/hosts.yml \
  /home/ansible/pve-controller/playbooks/setup_ceph.yml
```

* Le playbook est idempotent et **refuse par défaut** tout disque non vierge. Si un disque contient d'anciennes partitions à effacer (après vérification visuelle), relancer avec `-e "wipe_disks=true"`.
* **Spécificité cluster 2 nœuds** : configurer `osd_pool_default_size = 2` et `osd_pool_default_min_size = 1` dans `/etc/pve/ceph.conf`, redémarrer `ceph-mon` et `ceph-mgr` sur les deux nœuds, et activer `krbd 1` sur le stockage RBD (obligatoire pour les conteneurs LXC).

### Veille automatique au boot pour les OSD sur disques mécaniques (HDD)

Sur chaque nœud PVE muni d'un HDD Ceph, créer `/etc/systemd/system/ceph-hdd-spindown.service` (mise en veille après 5 min d'inactivité hors mode `ceph`) :

```ini
[Unit]
Description=Mise en veille automatique du HDD Ceph apres 5 min d'inactivite
After=local-fs.target

[Service]
Type=oneshot
ExecStart=/usr/sbin/hdparm -S 60 /dev/disk/by-id/REMPLACER_DISQUE_HDD

[Install]
WantedBy=multi-user.target
```

```bash
systemctl daemon-reload && systemctl enable --now ceph-hdd-spindown.service
```

## 5. Validation finale

```bash
# Syntaxe Python, YAML et scripts Bash
python3 -m py_compile /home/ansible/pve-controller/web/web_controller.py
python3 -c 'import yaml, glob; [yaml.safe_load(open(f)) for f in glob.glob("/home/ansible/pve-controller/playbooks/**/*.yml", recursive=True)]; print("YAML OK")'
bash -n /home/ansible/pve-controller/scripts/*.bash \
        /home/ansible/pve-controller/scripts/external-backups/*.bash

# Test des 10 sondes et verification des timers
/home/ansible/pve-controller/scripts/probe_cluster.bash
systemctl list-timers 'pve-*' --no-pager
```
