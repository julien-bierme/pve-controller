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
* **Extinction et réveil à la demande** : détection passive d'inactivité (sessions SSH, processus d'administration, logs Nginx, débit réseau) et réveil Wake-on-LAN (WoL) par nœud ou par CT/VM.
* **Intégration Ceph RBD réversible** : démarrage/arrêt propre des services Ceph (`noout`, désactivation `pvesm`, veille HDD via `hdparm`) et migration automatisée des disques système (`rootfs` / boot VM) ZFS ↔ Ceph.
* **Arbitrage Quorum natif** : hébergement de `corosync-qnetd` (QDevice) sur le contrôleur pour autoriser l'arrêt d'un nœud sans perte de quorum.
* **Interface Web statique durcie** : zéro dépendance externe, authentification par cookie HMAC persistant (sans mot de passe à saisir ni mTLS), API JSON protégée.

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
* **Architecture Zero-Transit** : lors du cycle `daily_maintenance.yml`, le Raspberry Pi orchestre la sauvegarde de son propre système (`local_push`) ainsi que des VM externes joignables via WireGuard (`remote_pull` exécuté directement par `pve1`, 0 transit par le Pi).
* **Stockage incrémental ZFS prêt pour PBS** : synchronisation `rsync -aAX --inplace --numeric-ids` vers des datasets dédiés (`zfs-hdd-bulk/pbs-staging/<id>`) avec snapshots quotidiens en lecture seule (rétention 30 jours, audit des changements via `zfs diff`), couplée à une copie locale incrémentale des dossiers Projets avec `chown` différentiel automatique.
* **Sonde 10 & cache hors-ligne** : contrôle permanent de la fraîcheur des sauvegardes externes (seuil 7 jours) dans la section 5 du tableau de bord, et conservation de l'affichage des réplications `pvesr` et sauvegardes `vzdump` lorsque tous les nœuds PVE sont éteints.
* **Documentation détaillée** : [docs/external-backups.md](docs/external-backups.md).

## Pile technique

* **Contrôleur** : Debian / Raspberry Pi OS / Ubuntu, Python 3 (stdlib uniquement), Ansible, Bash, `jq`, `flock`, `wakeonlan`, Nginx, `corosync-qnetd`.
* **Nœuds cibles** : Proxmox VE 8/9 en cluster (ZFS local + Ceph optionnel), `jq`, `hdparm` (si OSD sur HDD mécaniques).

## Documentation

1. [Architecture & Sondes](docs/ARCHITECTURE.md) — Topologie, arborescence, inventaires séparés, 9 sondes et gestion de concurrence.
2. [Modes, Idle & Ceph](docs/MODES.md) — Comportement détaillé des 7 modes, séquence de transition, détection Idle et politique de disques Ceph.
3. [Installation](docs/INSTALLATION.md) — Déploiement complet pas à pas (nœuds PVE, contrôleur, QDevice, Nginx, systemd, `setup_ceph.yml`).
4. [Sécurité](docs/SECURITY.md) — Reverse-proxy Nginx, cookie HMAC, sandbox systemd, durcissement SSH et checklist d'audit Bash.
5. [Exploitation & Sauvegarde](docs/OPERATIONS.md) — Commandes CLI, interface Web, sauvegarde/restauration et dépannage rapide.
6. [Sauvegarde de machine externe](docs/external-backups.md) — Utilisation de sauvegardes externes Zero-Transit & persistance hors-ligne
