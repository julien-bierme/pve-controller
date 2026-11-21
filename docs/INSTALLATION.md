# Installation pas à pas

[← Modes & Ceph](MODES.md) | [Sécurité →](SECURITY.md)

Les exemples utilisent les adresses fictives suivantes : `pve1` (`192.168.10.1`), `pve2` (`192.168.10.2`), contrôleur (`192.168.10.254`).

## 1. Prérequis sur les nœuds Proxmox (`pve1` et `pve2`)

Les deux nœuds doivent déjà former un cluster Proxmox VE fonctionnel, sur la **même version majeure/mineure** de Proxmox (et de Ceph si utilisé).

### A. Paquets et utilisateur d'orchestration `ansible`

Sur chaque nœud Proxmox (`pve1` et `pve2`, en `root`) :

```bash
apt update && apt install -y jq hdparm corosync-qdevice

useradd -m -s /bin/bash ansible
mkdir -p /home/ansible/.ssh
chmod 700 /home/ansible/.ssh
chown -R ansible:ansible /home/ansible/.ssh
```

Accorder les privilèges `sudo` sans mot de passe à `ansible` (attention : le fichier dans `/etc/sudoers.d/` ne doit contenir **aucun point** dans son nom, sinon `sudo` l'ignore) :

```bash
echo "ansible ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/01_ansible
chmod 440 /etc/sudoers.d/01_ansible
visudo -cf /etc/sudoers.d/01_ansible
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
2. Sur chaque CT/VM du cluster, ajouter le tag `home-pve1` ou `home-pve2` correspondant à son nœud nominal.

## 2. Préparation du contrôleur (Raspberry Pi / Debian / Ubuntu)

### A. Dépendances et utilisateur `ansible`

```bash
sudo apt update
sudo apt install -y git ansible python3 jq wakeonlan nginx corosync-qnetd openssl

sudo useradd -m -s /bin/bash ansible
sudo -u ansible ssh-keygen -t ed25519 -f /home/ansible/.ssh/id_ed25519 -N ""
```

Copier `/home/ansible/.ssh/id_ed25519.pub` dans `/home/ansible/.ssh/authorized_keys` (droits `600`) sur `pve1` et `pve2`, puis vérifier l'accès sans mot de passe :

```bash
sudo -u ansible ssh ansible@192.168.10.1 "sudo pveversion"
sudo -u ansible ssh ansible@192.168.10.2 "sudo pveversion"
```

### B. Raccordement du QDevice (3e vote Quorum)

Depuis `pve1` (en `root`, avec accès SSH temporaire vers le contrôleur pour l'échange de certificat `qnetd`) :

```bash
pvecm qdevice setup 192.168.10.254
pvecm status
```

`pvecm status` doit afficher `Total votes: 3`, `Quorum: 2`, avec `Qdevice` actif sur le port `5403`.

### C. Clonage du projet et configuration depuis les `.defaults`

En tant qu'utilisateur `ansible` sur le contrôleur :

```bash
cd /home/ansible
git clone <URL_DEPOT_GITLAB> pve-controller
cd pve-controller

cp inventory/hosts.yml.defaults inventory/hosts.yml
cp inventory/group_vars/all/main.yml.defaults inventory/group_vars/all/main.yml
cp inventory/group_vars/all/web_guests.yml.defaults inventory/group_vars/all/web_guests.yml
cp inventory/group_vars/all/ceph.yml.defaults inventory/group_vars/all/ceph.yml

mkdir -p state && chmod 700 state
chmod 600 inventory/group_vars/all/main.yml
```

Éditer les 4 fichiers copiés avec vos valeurs réelles (IP, adresses MAC WoL, token API Proxmox, CT Web surveillés, disques Ceph `/dev/disk/by-id/...`). Si vous n'utilisez pas Ceph, définir `ceph_enabled: false` dans `ceph.yml`.

Générer la clé secrète d'authentification Web :

```bash
python3 -c 'import secrets; print(secrets.token_hex(32))' > /home/ansible/pve-controller/state/auth_secret.key
chmod 600 /home/ansible/pve-controller/state/auth_secret.key
```

## 3. Services `systemd` et Reverse-Proxy Nginx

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

UMask=0077
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=/home/ansible/pve-controller/state /home/ansible/.ansible /tmp
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
ProtectKernelLogs=true
ProtectClock=true
PrivateDevices=true
RestrictSUIDSGID=true
LockPersonality=true
RestrictRealtime=true
RestrictNamespaces=true
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
SystemCallArchitectures=native

[Install]
WantedBy=multi-user.target
```

Activation :

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now pve-controller-web.service
```

### B. Timers recommandés (sonde, idle watcher, maintenance)

Créer les paires `.service` / `.timer` (ou tâches cron sous `ansible`) pour :

* `probe_cluster.bash` : toutes les 2 à 5 minutes.
* `eco_idle_watcher.bash` : toutes les 5 minutes (n'agit que si `auto_shutdown_idle_enabled` vaut `true`).
* `daily_maintenance.bash` : une fois par jour (ex. 03h00).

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
python3 -m py_compile /home/ansible/pve-controller/web/web_controller.py
python3 -c 'import yaml, glob; [yaml.safe_load(open(f)) for f in glob.glob("/home/ansible/pve-controller/playbooks/**/*.yml", recursive=True)]; print("YAML OK")'
/home/ansible/pve-controller/scripts/probe_cluster.bash
```