# Proxmox VE Multi-Mode Controller (`pve-controller`)

Orchestrateur léger et autonome (Ansible, Bash, Python WSGI stdlib, Nginx) conçu pour piloter un cluster Proxmox VE bi-nœuds depuis un hôte de contrôle basse consommation (Raspberry Pi ou mini-PC Linux).

## Démo interactive

[**Accéder à la démo simulée en ligne**](https://link.infini.fr/pve-demo)

Reproduction statique fidèle de la console Web (aucune infrastructure réelle reliée, journaux simplifiés).

## Problème résolu

Sur un homelab Proxmox VE bi-nœuds, on arbitre en permanence entre consommation électrique, réplication ZFS, haute disponibilité (HA), stockage distribué (Ceph) et sauvegardes hors-site. `pve-controller` automatise intégralement chaque transition d'état sans perte de quorum, sans verrou orphelin et sans intervention manuelle.

### Fonctionnalités principales

* **7 modes d'exploitation :** de l'extinction automatique totale à la demande (`eco_plus`) jusqu'au cluster HA sur stockage distribué (`ceph`).
* **10 sondes d'état consolidées :** joignabilité, Quorum/QDevice, HA/Watchdogs LRM, réplication ZFS `pvesr`, invités/locks, activité locale PVE, activité applicative Web/Forgejo (Sonde 7 `v2.0.0`), backups `vzdump`, santé Ceph RBD et conformité des sauvegardes externes.
* **Extinction et réveil à la demande :** détection passive d'inactivité (sessions SSH, processus d'administration, logs Nginx filtrés, sessions HTTPS `:443` établies pour les apps en `access_log off`, activité Forgejo CI/Git, débit réseau) et réveil Wake-on-LAN par nœud ou par CT/VM (*Smart Wake-to-Web*).
* **Intégration Ceph RBD réversible :** démarrage/arrêt ordonné (`MON`/`MGR`/`OSD`), `noout`, `pvesm disable`, mise en veille mécanique `hdparm -y` et migration automatisée `rootfs` / disque de boot ZFS ↔ Ceph.
* **Sauvegardes externes Zero-Transit (`bkp-pull-stream` `v3.2.0`) :** 100 % `delegate_to` + `become: true`, tirage direct depuis le nœud de stockage vers des datasets ZFS prêts pour PBS, avec résolution dynamique des chemins depuis un inventaire CSV (`deploy-map.csv`) ou configuration manuelle (`.conf`).
* **Interface Web durcie (`web_controller.py` `v1.4.0`) :** zéro dépendance Python externe, cookie HMAC persistant, contrôle de conformité temps réel, purge sécurisée des verrous (`HTTP 409` si actif) et bouton dédié d'interruption contrôlée (`SIGTERM` → `SIGKILL`).
* **Installation rapide guidée :** assistant interactif `scripts/install_wizard.bash` et guide pas à pas complet de A à Z.

## Synthèse des 7 modes

| Mode | Nœuds actifs | Placement CT/VM | Réplication ZFS (`pvesr`) | Ceph RBD | HA Proxmox | Auto-off Idle |
| :--- | :--- | :--- | :--- | :--- | :--- | :---: |
| `eco_plus` | `pve1` à la demande (`pve2` OFF) | Consolidés sur `pve1` | Suspendue | Arrêté + HDD standby | Désarmée | Oui |
| `eco` | `pve1` + `pve2` ensemble ou OFF | Nœud nominal (`home-pveX`) | Synchro avant extinction | Arrêté + HDD standby | Désarmée | Oui |
| `pve1` | `pve1` 24/7 (`pve2` OFF) | Consolidés sur `pve1` | Suspendue | Arrêté + HDD standby | Désarmée | Non |
| `pve2` | `pve2` 24/7 (`pve1` OFF) | Consolidés sur `pve2` | Suspendue | Arrêté + HDD standby | Désarmée | Non |
| `replication` | `pve1` + `pve2` 24/7 | Nœud nominal (`home-pveX`) | Active | Arrêté + HDD standby | Désarmée | Non |
| `ha` | `pve1` + `pve2` 24/7 | Nœud nominal (`home-pveX`) | Active | Arrêté + HDD standby | Armée | Non |
| `ceph` | `pve1` + `pve2` 24/7 | Nœud nominal (`home-pveX`) | Active hors-HA / Exclue HA | Actif (`HEALTH_OK`) | Armée | Non |

## Pile technique

* **Contrôleur :** Debian / Raspberry Pi OS / Ubuntu, Python 3 (stdlib uniquement), Ansible, Bash, `jq`, `flock`, `wakeonlan`, Nginx, `corosync-qnetd`, `rsync`.
* **Nœuds Proxmox :** Proxmox VE 8/9 en cluster (ZFS local + Ceph optionnel), `jq`, `corosync-qdevice`, `hdparm` (si OSD sur HDD mécaniques).
* **VM externes (optionnel) :** `rsync`, `rrsync`, `pigz`, compte lecture seule dédié `bkp-pull`.

## Documentation complète

1. [**Architecture, Fichiers & 10 Sondes**](docs/ARCHITECTURE.md) — Topologie, arborescence complète, inventaires/Vault, 10 sondes, dossier `state/` et concurrence `flock`.
2. [**Modes, Détection Idle (v2.0.0) & Ceph**](docs/MODES.md) — Les 7 modes, les 6 phases de transition, détection Web/HTTPS/Forgejo, `eco_idle_watcher` et politique Ceph RBD.
3. [**Installation pas à pas (A à Z)**](docs/INSTALLATION.md) — Assistant interactif `install_wizard.bash`, préparation PVE/QDevice/Nginx/`systemd`/`sudoers` et validation.
4. [**Sauvegardes externes Zero-Transit**](docs/EXTERNAL-BACKUPS.md) — `bkp-pull-stream` v3.2.0 (`deploy_map` vs `conf`), ZFS `pbs-staging`, `zfs diff` et restauration.
5. [**Sécurité & Durcissement**](docs/SECURITY.md) — 4 couches Web, ordre lexical ASCII `sudoers` (`pull_ansible_bkp`), `sudo-io`, clés SSH, `ansible-vault` et audit.
6. [**Exploitation, API & Dépannage**](docs/OPERATIONS.md) — API HTTP/JSON `v1.4.0`, référence CLI, timers `systemd`, sauvegarde/restauration et runbooks.
