# Projet Personnel - Proxmox VE interface multi-mode de gestion énergétique et HA

Orchestrateur léger (Ansible, Bash, Python WSGI, Nginx) destiné à piloter un cluster Proxmox VE bi-nœuds depuis un hôte de contrôle basse consommation (Raspberry Pi ou mini-PC Linux).

## Démo 

Ci-dessous le lien d'une démo de l'interface simulé : 

[**Lien de la Demo simulé**](https://julienbm.gitlab.io/projet-personnel-proxmox-ve-interface-multi-mode-de-gestion-energetique-et-ha/)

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

## Pile technique

* **Contrôleur** : Debian / Raspberry Pi OS / Ubuntu, Python 3 (stdlib uniquement), Ansible, Bash, `jq`, `flock`, `wakeonlan`, Nginx, `corosync-qnetd`.
* **Nœuds cibles** : Proxmox VE 8/9 en cluster (ZFS local + Ceph optionnel), `jq`, `hdparm` (si OSD sur HDD mécaniques).

## Documentation

1. [Architecture & Sondes](docs/ARCHITECTURE.md) — Topologie, arborescence, inventaires séparés, 9 sondes et gestion de concurrence.
2. [Modes, Idle & Ceph](docs/MODES.md) — Comportement détaillé des 7 modes, séquence de transition, détection Idle et politique de disques Ceph.
3. [Installation](docs/INSTALLATION.md) — Déploiement complet pas à pas (nœuds PVE, contrôleur, QDevice, Nginx, systemd, `setup_ceph.yml`).
4. [Sécurité](docs/SECURITY.md) — Reverse-proxy Nginx, cookie HMAC, sandbox systemd, durcissement SSH et checklist d'audit Bash.
5. [Exploitation & Sauvegarde](docs/OPERATIONS.md) — Commandes CLI, interface Web, sauvegarde/restauration et dépannage rapide.