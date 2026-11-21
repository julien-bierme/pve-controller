# Architecture & Sondes

[← Accueil](../README.md) | [Modes & Ceph →](MODES.md)

## Topologie logique

```text
                [ Navigateur PC / Mobile ]
                           | HTTPS (TLS 1.2/1.3 + Allowlist IP + Cookie HMAC)
                           v
+------------------------------------------------------------------+
| Hote Controleur (ex: Raspberry Pi - 192.168.10.254)              |
|  - Nginx (443)  ---> web_controller.py (127.0.0.1:8080, WSGI)    |
|  - corosync-qnetd (TCP 5403 : 3e vote Quorum Proxmox)            |
|  - Timers systemd : probe_cluster.bash, eco_idle_watcher.bash,   |
|                     daily_maintenance.bash                       |
|  - Scripts Bash (flock) ---> Playbooks Ansible (user: ansible)   |
+------------------------------------------------------------------+
          | SSH (cles Ed25519) + API PVE (8006) + WoL (UDP 9)
          +-----------------------------+
          v                             v
+-----------------------+     +-----------------------+
| pve1 (192.168.10.1)   |     | pve2 (192.168.10.2)   |
|  - ZFS local          |<--->|  - ZFS local          |
|  - Ceph MON/MGR/OSD   |     |  - Ceph MON/MGR/OSD   |
|    (optionnel)        |     |    (optionnel)        |
+-----------------------+     +-----------------------+
```

Le contrôleur est hors du cluster de calcul Proxmox : il reste allumé 24/7 (~3–5 W), porte le 3e vote Corosync (`qnetd`) et peut réveiller ou éteindre `pve1` et `pve2` indépendamment.

## Arborescence du dépôt

```text
pve-controller/
├── inventory/
│   ├── hosts.yml.defaults                  # Modele d'inventaire Ansible (hosts.yml ignore par Git)
│   └── group_vars/all/
│       ├── main.yml.defaults               # Parametres cluster, MAC WoL, token API, seuils Idle
│       ├── web_guests.yml.defaults         # Inventaire declaratif des CT/VM Web surveilles
│       └── ceph.yml.defaults               # Topologie Ceph (noeuds, disques by-id, politique)
├── playbooks/
│   ├── audit_global.yml                    # Point d'entree des 9 sondes
│   ├── setup_ceph.yml                      # Installation initiale idempotente de Ceph
│   ├── checks/                             # 9 sondes unitaires (JSON)
│   │   ├── check_reachability.yml          # Sonde 1 : Ping, SSH, QDevice 5403
│   │   ├── check_quorum.yml                # Sonde 2 : Votes, pmxcfs, expected 1
│   │   ├── check_ha.yml                    # Sonde 3 : CRM, LRM, watchdogs
│   │   ├── check_replication.yml           # Sonde 4 : Jobs pvesr ZFS
│   │   ├── check_guests.yml                # Sonde 5 : VM/CT, tags home-pveX, onboot, locks
│   │   ├── check_node_activity.yml         # Sonde 6 : Activite locale PVE & eligibilite Idle
│   │   ├── check_ct_activity.yml           # Sonde 7 : Activite CT/VM Web (ss -tlnH, Nginx, SSH)
│   │   ├── check_backups.yml               # Sonde 8 : Planifications et runs vzdump
│   │   └── check_ceph.yml                  # Sonde 9 : MON/MGR/OSD, sante, flags, volumes RBD
│   ├── tasks/                              # Briques atomiques reutilisables
│   │   ├── run_all_checks.yml              # Execute les 9 sondes + ecriture cluster_status.json
│   │   ├── task_wake_nodes.yml             # WoL + attente SSH/API
│   │   ├── task_shutdown_node.yml          # Extinction avec barrieres (HA, Ceph, quorum, locks)
│   │   ├── task_ha_control.yml             # Armement / desarmement ressources HA
│   │   ├── task_replication_control.yml    # Activation / suspension pvesr.timer et jobs
│   │   ├── task_guests_placement.yml       # Consolidation mono-noeud ou repartition nominale
│   │   ├── task_guests_boot_policy.yml     # Gestion onboot=1 / onboot=0
│   │   ├── task_ceph_control.yml           # Start/Stop MON/MGR/OSD, pvesm disable, hdparm
│   │   └── task_guests_storage.yml         # Migration ZFS <-> Ceph + replicate=0 + pvesr
│   └── modes/
│       ├── switch_mode.yml                 # Playbook de transition de mode
│       ├── switch_mode_tasks.yml           # Logique de transition en 6 phases
│       └── daily_maintenance.yml           # Maintenance quotidienne (ZFS + vzdump)
├── scripts/                                # Wrappers CLI (verrouilles par flock)
│   ├── switch_mode.bash / .conf
│   ├── probe_cluster.bash
│   ├── wake_node.bash
│   ├── shutdown_node.bash
│   ├── wake_and_start_guest.bash
│   ├── eco_idle_watcher.bash
│   └── daily_maintenance.bash
├── web/
│   ├── web_controller.py                   # Serveur WSGI (127.0.0.1:8080)
│   └── public/                             # Interface statique (index.html, app.js, style.css)
└── state/                                  # Runtime local (ignore par Git)
```

## Séparation des inventaires

Ansible charge automatiquement tous les fichiers `.yml` de `inventory/group_vars/all/` :

* `hosts.yml` : adresses IP et utilisateurs SSH des nœuds Proxmox.
* `main.yml` : paramètres globaux (adresses MAC WoL, identifiant/secret de token API Proxmox, seuils Idle).
* `web_guests.yml` : liste déclarative des CT/VM applicatifs surveillés par la Sonde 7 et exposés en accès rapide sur le dashboard.
* `ceph.yml` : activation (`ceph_enabled: true|false`), réseaux, pool RBD, politique de migration et chemins `/dev/disk/by-id/...` par nœud.

Chaque fichier privé possède un homologue `.defaults` versionné dans Git. Les fichiers réels sont exclus par `.gitignore`.

## Les 9 sondes et l'état partagé (`state/`)

Toute décision (interface Web, `switch_mode`, `eco_idle_watcher`) s'appuie sur l'état consolidé écrit de façon atomique par `run_all_checks.yml` :

| Fichier dans `state/` | Rôle |
|---|---|
| `cluster_status.json` | Photographie complète produite par les 9 sondes. |
| `current_mode.json` | Mode actif déclaré, état `auto_shutdown_idle_enabled` et horodatage. |
| `running_job.json` | Métadonnées (PID, action, code retour) de la tâche lancée depuis le Web. |
| `probe_running.json` | Indicateur d'exécution en cours de la sonde périodique. |
| `last_action.log` / `.rc` | Journal brut et code de sortie de la dernière action Web. |
| `ceph_saved_repl.json` | Sauvegarde temporaire des jobs `pvesr` et flags `replicate=0` modifiés lors d'un passage en mode `ceph`. |
| `idle_strikes_*` | Compteurs de cycles d'inactivité consécutifs par nœud/mode. |
| `auth_secret.key` | Secret hexadécimal 256 bits utilisé pour signer le cookie HMAC (`chmod 600`). |

## Concurrence et verrous

Tous les scripts d'action partagent un verrou noyau exclusif **`/tmp/pve_controller_action.lock`** géré par `flock -n` :

* Impossible de lancer deux transitions, une maintenance et une extinction simultanément.
* Le serveur Web vérifie à la fois `running_job.json` (PID actif hors zombie via `/proc/<pid>/stat`) et le verrou noyau via `fcntl.flock(LOCK_EX | LOCK_NB)`. En cas d'action concurrente, l'API renvoie `409 Conflict`.