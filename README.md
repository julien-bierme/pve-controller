# Projet Personnel - Proxmox VE interface multi-mode de gestion énergétique et HA

![Architecture](https://img.shields.io/badge/Architecture-Docs--as--Code%20%7C%20SSOT-0f62fe)
![Securite](https://img.shields.io/badge/Securite-Zero--Trust%20%7C%20Fail--Closed-198038)
![Stack](https://img.shields.io/badge/Stack-Bash%20%7C%20Ansible%20%7C%20Forgejo%20CI-393939)
![Licence](https://img.shields.io/badge/Licence-MIT-blue)

Orchestrateur léger (Ansible, Bash, Python WSGI, Nginx) destiné à piloter un cluster Proxmox VE bi-nœuds depuis un hôte de contrôle basse consommation (Raspberry Pi ou mini-PC Linux).

## Démo 

Ci-dessous le lien d'une démo de l'interface simulé : 

[**Lien de la Demo simulé**](https://link.infini.fr/pve-demo)

Reproduction statique fidèle de la console Raspberry Pi — aucune infrastructure réelle reliée.
Les tests et journaux de logs sont largement simplifiés par rapport à la production.

## Problème résolu

Sur un homelab Proxmox VE à 2 nœuds, on arbitre en permanence entre consommation électrique, redondance ZFS, haute disponibilité (HA) et stockage distribué (Ceph). `pve-controller` automatise les transitions d'état complètes sans intervention manuelle et sans casser le quorum ni les réplications.

Fonctions principales :

* **7 modes d'exploitation** : de l'extinction automatique totale à la demande (`eco_plus`) jusqu'au cluster HA sur stockage distribué (`ceph`).
* **Extinction et réveil à la demande** : détection passive d'inactivité (sessions SSH, processus d'administration, logs Nginx filtrés par horodatage et code HTTP, débit réseau — compatible **CT LXC et VM QEMU**) et réveil Wake-on-LAN (WoL) par nœud ou par CT/VM.
* **Intégration Ceph RBD réversible** : démarrage/arrêt propre des services Ceph (`noout`, désactivation `pvesm`, veille HDD via `hdparm`) et migration automatisée des disques système (`rootfs` / boot VM) ZFS ↔ Ceph.
* **Arbitrage Quorum natif et auto-guérison** : hébergement de `corosync-qnetd` (QDevice) sur le contrôleur pour autoriser l'arrêt d'un nœud sans perte de quorum, complété par une procédure d'auto-déblocage et de restauration automatique de `corosync.conf` (`task_heal_quorum.yml`).
* **Interface Web statique durcie** : zéro dépendance externe, authentification par cookie HMAC persistant (sans mot de passe à saisir ni mTLS), API JSON protégée et contrôle continu de conformité du cluster par rapport au mode actif.
* **Posture Zero-Trust sans `NOPASSWD: ALL`** : prise en charge native d'`ansible-vault` (mot de passe `become` unique par nœud dans `inventory/host_vars/<node>/vault.yml`, `timestamp_timeout=0`, journalisation `sudo-io`, secret API Proxmox chiffré dans `inventory/group_vars/all/vault.yml`) et exécution déléguée `delegate_to` sans `sudo` brut en SSH.

## Synthèse des 7 modes

| Mode | Nœuds actifs | Placement CT/VM | Réplication ZFS (`pvesr`) | Ceph RBD | HA Proxmox | Auto-off Idle |
|---|---|---|---|---|---|---|
| `eco_plus` | `pve1` à la demande (`pve2` éteint) | Consolidés sur `pve1` | Suspendue | Arrêté | Désarmée | Oui |
| `eco` | `pve1` + `pve2` ensemble ou éteints | Nœud nominal (`home-pveX`) | Synchro avant extinction | Arrêté | Désarmée | Oui |
| `pve1` | `pve1` 24/7 (`pve2` éteint) | Consolidés sur `pve1` | Suspendue | Arrêté | Désarmée | Non |
| `pve2` | `pve2` 24/7 (`pve1` éteint) | Consolidés sur `pve2` | Suspendue | Arrêté | Désarmée | Non |
| `replication` | `pve1` + `pve2` 24/7 | Nœud nominal (`home-pveX`) | Active | Arrêté | Désarmée | Non |
| `ha` | `pve1` + `pve2` 24/7 | Nœud nominal (`home-pveX`) | Active | Arrêté | Armée | Non |
| `ceph` | `pve1` + `pve2` 24/7 | Nœud nominal (`home-pveX`) | Active (hors-HA) / Exclue (HA) | Actif (`HEALTH_OK`) | Armée | Non |

### Sauvegardes externes Zero-Transit & persistance hors-ligne
* **Architecture Zero-Transit** : lors du cycle `daily_maintenance.yml`, le Raspberry Pi orchestre la sauvegarde de son propre système (`local_push`) ainsi que des VM externes joignables via WireGuard (`remote_pull` exécuté directement par `pve1`, 0 transit par le Pi) via des tâches Ansible natives `delegate_to` + `become: true`.
* **Stockage incrémental ZFS prêt pour PBS** : synchronisation `rsync -aAX --inplace --numeric-ids` vers des datasets dédiés (`zfs-hdd-bulk/pbs-staging/<id>`) avec snapshots quotidiens en lecture seule (rétention 30 jours, audit des changements via `zfs diff`), couplée à une copie incrémentale des dossiers Projets avec `chown` différentiel automatique.
* **Sonde 10 & cache hors-ligne** : contrôle permanent de la fraîcheur des sauvegardes externes (seuil 7 jours) dans la section 5 du tableau de bord, et conservation de l'affichage des réplications `pvesr` et sauvegardes `vzdump` lorsque tous les nœuds PVE sont éteints.
* **Documentation détaillée** : [EXTERNAL-BACKUPS.md](EXTERNAL-BACKUPS.md).

## Pile technique & Prérequis

* **Contrôleur** : Debian 12/13, Raspberry Pi OS ou Ubuntu (24.04+), Python 3 (stdlib uniquement), `ansible-core`, Bash, `jq`, `flock`, `wakeonlan`, `rsync`, Nginx, `corosync-qnetd`, `openssl`.
* **Nœuds cibles** : Proxmox VE 8/9 en cluster (même version majeure/mineure, ZFS local + Ceph optionnel), `jq`, `hdparm` (si OSD sur HDD mécaniques), `corosync-qdevice`, `rsync`, `pigz`.
* **Invités surveillés (Sonde 7)** : conteneurs LXC (`pct exec`) et/ou VM QEMU disposant de `qemu-guest-agent` (`qm guest exec`).
* **VM externes sauvegardées (optionnel)** : `rsync`, `rrsync`, `pigz`, compte dédié `bkp-pull` sans shell interactif.

## Démarrage rapide (Quick Start)

Pour une mise en service guidée complète (sécurité, QDevice, Vault, Nginx et Ceph), consulter [docs/INSTALLATION.md](docs/INSTALLATION.md). En synthèse sur le contrôleur (compte `ansible`) :

```bash
# 1. Cloner le dépôt et initialiser les fichiers de configuration depuis les modèles
git clone <URL_DEPOT> /home/ansible/pve-controller
cd /home/ansible/pve-controller
cp inventory/hosts.yml.defaults inventory/hosts.yml
for F in inventory/group_vars/all/*.defaults; do cp "$F" "${F%.defaults}"; done
for F in scripts/*.conf.example; do cp "$F" "${F%.example}"; done

# 2. Initialiser l'état local et la clé de signature HMAC du dashboard Web
mkdir -p state && chmod 700 state
python3 -c 'import secrets; print(secrets.token_hex(32))' > state/auth_secret.key
chmod 600 state/auth_secret.key

# 3. Adapter les inventaires (et chiffrer les secrets via ansible-vault), puis tester
./scripts/probe_cluster.bash
```

## Documentation

1. [Architecture & Sondes](docs/ARCHITECTURE.md) — Topologie, arborescence complète, inventaires séparés, 10 sondes, API WSGI, auto-guérison Quorum et gestion de concurrence.
2. [Modes, Idle & Ceph](docs/MODES.md) — Comportement détaillé des 7 modes, séquence de transition, détection Idle (LXC/QEMU), maintenance quotidienne et politique de disques Ceph.
3. [Installation](docs/INSTALLATION.md) — Déploiement complet pas à pas (nœuds PVE, contrôleur, option Zero-Trust `ansible-vault`, QDevice, Nginx, unités `systemd`, `setup_ceph.yml`).
4. [Sécurité](docs/SECURITY.md) — Reverse-proxy Nginx, cookie HMAC, sandbox `systemd`, durcissement SSH, posture `sudo` sans `NOPASSWD: ALL` et checklist d'audit Bash.
5. [Exploitation & Sauvegarde](docs/OPERATIONS.md) — Référence CLI complète (12 scripts), API HTTP JSON, timers `systemd`, sauvegarde/restauration et dépannage rapide.
6. [Sauvegarde de machine externe](EXTERNAL-BACKUPS.md) — Sauvegardes externes Zero-Transit (`delegate_to`), `bkp-pull-stream.bash` v3.1.0, snapshots ZFS, Sonde 10 et restauration.
