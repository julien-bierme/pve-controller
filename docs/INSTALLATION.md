# Installation complète pas à pas (de A à Z)

[← Modes, Idle & Ceph](MODES.md) | [Sauvegardes externes →](EXTERNAL-BACKUPS.md)

Toutes les adresses d'exemple suivent la plage RFC 2544 :
* **`pve1` :** `198.18.10.1` (`02:00:00:00:01:01`)
* **`pve2` :** `198.18.10.2` (`02:00:00:00:01:02`)
* **Contrôleur (`ctrl-hq-01`) :** `198.18.10.5`
* **Réseau admin / VPN autorisé :** `198.18.0.0/15`

---

## Parcours rapide (Résumé en 5 étapes)

1. **Préparer `pve1` et `pve2` :** paquets, compte `ansible`, règle `sudoers` + token API Proxmox + tags `home-pve1`/`home-pve2`.
2. **Préparer le contrôleur (`ctrl-hq-01`) :** paquets, compte `ansible`, clé SSH Ed25519, `pvecm qdevice setup 198.18.10.5`.
3. **Cloner et lancer l'assistant interactif :**
   ```bash
   sudo -iu ansible
   git clone <URL_DEPOT> /home/ansible/pve-controller
   cd /home/ansible/pve-controller
   ./scripts/install_wizard.bash
   ```
4. **Créer les coffres `ansible-vault`**, installer les unités `systemd` + Nginx HTTPS.
5. **Valider les 10 sondes (`probe_cluster.bash`)** et enrôler le navigateur sur `https://198.18.10.5/login?key=...`.

Les sections suivantes détaillent chaque commande exacte sans aucune zone d'ombre.

---

## Étape 1 — Préparer les 2 nœuds Proxmox (`pve1` et `pve2`)

Les deux nœuds doivent déjà former un cluster Proxmox VE fonctionnel sur la même version majeure/mineure.

### 1.1 Paquets, compte `ansible` et `sudoers` durci (sur `pve1` ET `pve2`, en `root`)

```bash
apt update && apt install -y jq hdparm corosync-qdevice sudo

useradd -m -s /bin/bash ansible
passwd ansible   # Definir un mot de passe unique fort par noeud (stocke dans Vault)

mkdir -p /home/ansible/.ssh /var/log/sudo-io
chmod 700 /home/ansible/.ssh
chmod 750 /var/log/sudo-io
chown -R ansible:ansible /home/ansible/.ssh
```

Créer `/etc/sudoers.d/ansible` (moindre privilège avec audit `sudo-io`, **aucun point dans le nom de fichier**) :

```bash
cat << 'EOF' > /etc/sudoers.d/ansible
Defaults:ansible log_input, log_output, syslog=authpriv, timestamp_timeout=0
ansible ALL=(ALL:ALL) ALL
EOF
chmod 440 /etc/sudoers.d/ansible
visudo -cf /etc/sudoers.d/ansible
```

*(Option sans Vault uniquement en lab isolé : remplacer la ligne par `ansible ALL=(ALL) NOPASSWD: ALL`.)*

### 1.2 Token API Proxmox (sur `pve1` uniquement, répliqué via `/etc/pve`)

```bash
pveum user add ansible@pam --comment "Orchestrateur pve-controller"
pveum aclmod / -user ansible@pam -role Administrator
pveum user token add ansible@pam controller-token --privsep 0
```

Noter immédiatement la valeur UUID affichée (non récupérable ensuite).

### 1.3 Tags Proxmox et Wake-on-LAN

1. Dans le BIOS/UEFI de `pve1` et `pve2`, activer **Wake-on-LAN (PCIe/LAN)**, relever les adresses MAC (`ip link`) et vérifier sous Linux que `ethtool <iface>` retourne `Wake-on: g`.
2. Sur **chaque** CT/VM (hors templates), ajouter le tag `home-pve1` ou `home-pve2`, définir `Start at boot` (`onboot=1` pour les services critiques, `0` pour le lab) et éventuellement `startup: order=N`.

---

## Étape 2 — Préparer le contrôleur (`ctrl-hq-01`)

### 2.1 Dépendances système, utilisateur `ansible` et clé SSH (en `root`)

```bash
apt update && apt install -y \
  git ansible python3 jq wakeonlan nginx corosync-qnetd rsync openssl sudo

useradd -m -s /bin/bash ansible
mkdir -p /var/log/sudo-io /etc/ansible
chmod 750 /var/log/sudo-io

sudo -u ansible ssh-keygen -t ed25519 -f /home/ansible/.ssh/id_ed25519 -N ""
```

Poser la règle `sudoers` sur le contrôleur :

```bash
cat << 'EOF' > /etc/sudoers.d/ansible
Defaults:ansible log_input, log_output, syslog=authpriv, timestamp_timeout=0
ansible ALL=(ALL:ALL) ALL
EOF
chmod 440 /etc/sudoers.d/ansible
visudo -cf /etc/sudoers.d/ansible
```

Copier la clé publique sur `pve1` et `pve2` et enregistrer leurs empreintes (`known_hosts`) :

```bash
sudo -iu ansible
ssh-copy-id -i ~/.ssh/id_ed25519.pub ansible@198.18.10.1
ssh-copy-id -i ~/.ssh/id_ed25519.pub ansible@198.18.10.2
ssh ansible@198.18.10.1 "hostname"
ssh ansible@198.18.10.2 "hostname"
```

### 2.2 Raccorder le QDevice (`corosync-qnetd:5403`, 3e vote Quorum)

Depuis **`pve1`** en `root` (accès SSH `root` temporaire vers `198.18.10.5` le temps de l'échange de certificats NSS) :

```bash
pvecm qdevice setup 198.18.10.5
pvecm status
```

`pvecm status` doit afficher `Total votes: 3`, `Quorum: 2`, et la ligne `Qdevice` active avec les drapeaux `A,V`.

---

## Étape 3 — Cloner et exécuter l'assistant interactif (`install_wizard.bash`)

En tant qu'utilisateur **`ansible`** sur le contrôleur :

```bash
cd /home/ansible
git clone <URL_DEPOT> pve-controller
cd pve-controller

# Mode interactif guide (recommande)
./scripts/install_wizard.bash
```

*(Pour une automatisation CI/IaC : copier `scripts/install_wizard.conf.example` en `scripts/install_wizard.conf`, l'éditer, puis lancer `./scripts/install_wizard.bash --non-interactive`.)*

L'assistant génère automatiquement :
* `ansible.cfg` (avec `vault_password_file`, clé SSH, `pipelining` et `ControlMaster`),
* `inventory/hosts.yml`, `main.yml` (`0600`), `web_guests.yml`, `ceph.yml` et `external_backups.yml`,
* tous les `scripts/*.conf` à partir des `.conf.example`,
* `state/` (`0700`) et `state/auth_secret.key` (`0600`, secret 256 bits).

---

## Étape 4 — Configurer les coffres `ansible-vault` (Recommandé)

Si vous avez laissé `Utiliser ansible-vault = true` dans l'assistant :

```bash
# 1. Creer le mot de passe maitre Vault (en root)
python3 -c 'import secrets; print(secrets.token_urlsafe(32))' > /etc/ansible/.vault_pass
chown ansible:ansible /etc/ansible/.vault_pass
chmod 400 /etc/ansible/.vault_pass

# 2. Creer les 3 coffres chiffres (en compte ansible)
sudo -iu ansible
cd /home/ansible/pve-controller
mkdir -p inventory/host_vars/pve1 inventory/host_vars/pve2

# Contenu : VAULT_PVE_API_TOKEN_SECRET: "<UUID_TOKEN_PROXMOX>"
ansible-vault create inventory/group_vars/all/vault.yml

# Contenu : ansible_become_password: "<MDP_SUDO_PVE1>"
ansible-vault create inventory/host_vars/pve1/vault.yml

# Contenu : ansible_become_password: "<MDP_SUDO_PVE2>"
ansible-vault create inventory/host_vars/pve2/vault.yml

chmod 600 inventory/group_vars/all/vault.yml \
          inventory/host_vars/pve1/vault.yml \
          inventory/host_vars/pve2/vault.yml

# 3. Valider la connexion Ansible + become Vault
ansible pve_cluster -m command -a "pveversion"
```

---

## Étape 5 — Déployer `systemd` et Nginx HTTPS (sur le contrôleur, en `root`)

### 5.1 Unités `systemd` (Web + Watcher Idle 5 min + Maintenance 07h00)

```bash
cp /home/ansible/pve-controller/systemd/pve-*.service /etc/systemd/system/
cp /home/ansible/pve-controller/systemd/pve-*.timer   /etc/systemd/system/

# Verifier que -/var/log/sudo-io est present dans ReadWritePaths=
grep 'ReadWritePaths=' /etc/systemd/system/pve-controller-web.service

systemctl daemon-reload
systemctl enable --now \
  pve-controller-web.service \
  pve-eco-watcher.timer \
  pve-daily-maintenance.timer
```

### 5.2 Certificat TLS auto-signé et Reverse-Proxy Nginx

```bash
mkdir -p /etc/ssl/pve-controller
openssl req -x509 -nodes -days 3650 -newkey ec \
  -pkeyopt ec_paramgen_curve:secp384r1 \
  -keyout /etc/ssl/pve-controller/pve-ctrl.key \
  -out /etc/ssl/pve-controller/pve-ctrl.crt \
  -subj "/CN=pve-controller" \
  -addext "subjectAltName=IP:198.18.10.5"
chmod 600 /etc/ssl/pve-controller/pve-ctrl.key
chmod 644 /etc/ssl/pve-controller/pve-ctrl.crt
```

Copier les blocs `00-security-limits.conf` et `pve-controller` depuis [docs/SECURITY.md](SECURITY.md) en adaptant vos directives `allow`, puis activer le vhost :

```bash
ln -sf /etc/nginx/sites-available/pve-controller /etc/nginx/sites-enabled/pve-controller
nginx -t && systemctl reload nginx
```

---

## Étape 6 — Modules optionnels

### Module A — Sauvegardes externes Zero-Transit (`bkp-pull-stream` `v3.2.0`)

1. **Sur le contrôleur (`root`) :** installer le script et le `sudoers` **après `ansible` en ordre ASCII** :
   ```bash
   cp /home/ansible/pve-controller/scripts/external-backups/bkp-pull-stream.bash /usr/local/sbin/
   cp /home/ansible/pve-controller/scripts/external-backups/bkp-pull-stream.conf.defaults /usr/local/sbin/bkp-pull-stream.conf
   chmod 750 /usr/local/sbin/bkp-pull-stream.bash
   chmod 640 /usr/local/sbin/bkp-pull-stream.conf

   cp /home/ansible/pve-controller/scripts/external-backups/pull_ansible_bkp.sudoers.example \
     /etc/sudoers.d/pull_ansible_bkp
   chmod 440 /etc/sudoers.d/pull_ansible_bkp
   visudo -cf /etc/sudoers.d/pull_ansible_bkp
   ```
   Éditer `/usr/local/sbin/bkp-pull-stream.conf` (`USER_SSH_LOCAL="ansible"`, `DEST_RSYNC_SSH="ansible@198.18.10.1"`, `SOURCE_CHEMINS_PROJETS="conf"` ou `"deploy_map"`).
2. **Sur `pve1` (`root`) :** poser la règle `rsync` cible (toujours nommée `pull_ansible_bkp`) et la clé de tirage pour les VM externes :
   ```bash
   cp pull_ansible_bkp_pve1.sudoers.example /etc/sudoers.d/pull_ansible_bkp
   chmod 440 /etc/sudoers.d/pull_ansible_bkp
   visudo -cf /etc/sudoers.d/pull_ansible_bkp

   ssh-keygen -t ed25519 -f /root/.ssh/id_ed25519_bkp_pull -N ""
   zfs create -o compression=zstd -o acltype=posixacl -o xattr=sa -o atime=off \
     zfs-hdd-bulk/pbs-staging
   ```
   Voir [docs/EXTERNAL-BACKUPS.md](EXTERNAL-BACKUPS.md) pour ajouter des VM externes (`remote_pull`).

### Module B — Stockage distribué Ceph RBD (`setup_ceph.yml`)

1. Renseigner les disques vierges `/dev/disk/by-id/...` de `pve1` et `pve2` dans `inventory/group_vars/all/ceph.yml` avec `ceph_enabled: true`.
2. Lancer l'installation idempotente (ajouter `-e "wipe_disks=true"` uniquement après vérification visuelle si les disques ont d'anciennes partitions) :
   ```bash
   ansible-playbook -i inventory/hosts.yml playbooks/setup_ceph.yml
   ```
3. Sur un cluster 2 nœuds : vérifier `osd_pool_default_size = 2`, `osd_pool_default_min_size = 1` dans `/etc/pve/ceph.conf`, activer `krbd 1` sur le stockage RBD (obligatoire pour LXC) et créer `/etc/systemd/system/ceph-hdd-spindown.service` (`hdparm -S 60 /dev/disk/by-id/...`) sur chaque nœud équipé de HDD mécaniques.

### Module C — Drop-in `forgejo_runner` (si vous surveillez un CT YunoHost/Forgejo)

Pour éviter une race condition au réveil du CT (`dial tcp 127.0.0.1:6000: connection refused`), créer `/etc/systemd/system/forgejo_runner.service.d/10-wait-forgejo.conf` dans le CT :

```ini
[Unit]
After=network-online.target forgejo.service
Wants=forgejo.service

[Service]
Restart=on-failure
RestartSec=10
```

---

## Étape 7 — Validation finale et premier accès

```bash
# 1. Verifications syntaxiques completes (compte ansible)
cd /home/ansible/pve-controller
python3 -m py_compile web/web_controller.py
for S in scripts/*.bash scripts/external-backups/*.bash; do bash -n "$S" || exit 1; done

# 2. Executer les 10 sondes
./scripts/probe_cluster.bash

# 3. Verifier les services actifs (en root)
sudo systemctl is-active corosync-qnetd pve-controller-web.service nginx \
  pve-eco-watcher.timer pve-daily-maintenance.timer

# 4. Recuperer l'URL d'enrolement unique du navigateur
echo "[https://198.18.10.5/login?key=$(cat](https://198.18.10.5/login?key=$(cat) state/auth_secret.key)"
```

Ouvrir cette URL une seule fois depuis un poste autorisé par l'allowlist Nginx : le cookie HMAC `pve_ctrl_auth` est posé pour 1 an et la console d'administration s'ouvre immédiatement.
