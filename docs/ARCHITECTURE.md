# Architecture, Inventaire des Fichiers & 10 Sondes

[← Accueil](../README.md) | [Modes, Idle & Ceph →](MODES.md)

*(Toutes les adresses utilisées dans cette documentation relèvent de la plage RFC 2544 `198.18.0.0/15`.)*

## 1. Topologie logique

```text
                [ Navigateur Admin (LAN 198.18.0.0/24 ou VPN 198.18.50.0/24) ]
                                            | HTTPS :443 (Allowlist IP + Cookie HMAC)
                                            v
+------------------------------------------------------------------------------+
| Controleur 24/7 (ctrl-hq-01 — 198.18.10.5, Raspberry Pi ou mini-PC, ~3-5 W)  |
|  - Nginx :80->:443 ---> web_controller.py v1.4.0 (127.0.0.1:8080, WSGI)      |
|  - corosync-qnetd (TCP/5403 : 3e vote Quorum Corosync)                       |
|  - Timers systemd : pve-eco-watcher (5 min), pve-daily-maintenance (07h00)   |
|  - Verrou noyau exclusif : /tmp/pve_controller_action.lock (flock)           |
|  - Scripts Bash ---> 35 playbooks Ansible (user: ansible + Vault become)     |
|  - Client local_push : /usr/local/sbin/bkp-pull-stream.bash v3.2.0           |
+------------------------------------------------------------------------------+
          | SSH :22 (ed25519) + API :8006 + WoL UDP/9 + rsync local_push
          +------------------------------------+
          v                                    v
+-------------------------------+    +-------------------------------+
| pve1 (198.18.10.1)            |    | pve2 (198.18.10.2)            |
|  - ZFS local (zfs-ssd-fast)   |<-->|  - ZFS local (zfs-ssd-fast)   |
|  - ZFS BULK + pbs-staging     |pvesr  - Stockage backup vzdump     |
|  - Ceph MON/MGR/OSD (opt.)    |Ceph|  - Ceph MON/MGR/OSD (opt.)    |
|  - CT 100 Web (198.18.20.1)   |    |  - Eteint en eco_plus / pve1  |
+-------------------------------+    +-------------------------------+
          | SSH :22 via VPN (remote_pull : bkp-pull@198.18.99.10, rrsync -ro /)
          v
+------------------------------------------------------------------------------+
| VM Externe optionnelle (VPS-Externe-01 — 198.18.99.10)                       |
|  - Compte dedie bkp-pull (ForceCommand -> bkp-pull-stream.bash lecture seule)|
+------------------------------------------------------------------------------+
```

Le contrôleur est volontairement découplé du cluster de calcul : il reste allumé 24/7, arbitre le quorum (`qnetd:5403`) et peut réveiller ou éteindre `pve1` et `pve2` en toute sécurité.

## 2. Flux réseau requis

| Source | Destination | Port / Proto | Usage |
| :--- | :--- | :---: | :--- |
| Poste admin / VPN | Contrôleur (`198.18.10.5`) | `TCP/443` (`80`→`443`) | Tableau de bord Web HTTPS. |
| Contrôleur (`198.18.10.5`) | `pve1`, `pve2` (`198.18.10.1-2`) | `TCP/22` | Exécution Ansible et `rsync local_push` vers le nœud de stockage. |
| Contrôleur (`198.18.10.5`) | `pve1`, `pve2` (`198.18.10.1-2`) | `TCP/8006` | Sondage disponibilité API Proxmox (Sonde 1 / réveil). |
| Contrôleur (`198.18.10.5`) | `pve1`, `pve2` (`198.18.10.1-2`) | `UDP/9` + ICMP | Magic Packets Wake-on-LAN et contrôle d'extinction. |
| `pve1`, `pve2` | Contrôleur (`198.18.10.5`) | `TCP/5403` | Arbitrage Quorum `corosync-qdevice` ↔ `corosync-qnetd`. |
| `pve1` (`198.18.10.1`) | VM externe (`198.18.99.10`) | `TCP/22` | Sauvegardes Zero-Transit `remote_pull` (si activées). |

## 3. Arborescence complète du dépôt

```text
pve-controller/
├── ansible.cfg                             # Inventaire, Vault, cle SSH, pipelining, ControlMaster
├── inventory/
│   ├── hosts.yml.defaults                  # Modele IP, MAC WoL et tag nominal par noeud PVE
│   ├── host_vars/pve{1,2}/vault.yml        # (Hors Git) ansible_become_password unique par PVE
│   └── group_vars/all/
│       ├── main.yml.defaults               # API PVE, QDevice, seuils Idle, maintenance
│       ├── web_guests.yml.defaults         # Profils Sonde 7 v2.0.0 (Nginx, HTTPS, Forgejo)
│       ├── ceph.yml.defaults               # Topologie Ceph, disques by-id, politique RBD
│       ├── external_backups.yml.defaults   # Cibles Zero-Transit (deploy_map ou conf)
│       └── vault.yml                       # (Hors Git) VAULT_PVE_API_TOKEN_SECRET
├── playbooks/                              # 35 playbooks Ansible
│   ├── audit_global.yml                    # Point d'entree des 10 sondes
│   ├── setup_ceph.yml                      # Installation initiale idempotente de Ceph
│   ├── checks/                             # 10 sondes unitaires (JSON)
│   │   ├── check_reachability.yml          # Sonde 1  : Ping, SSH :22, API :8006, QDevice :5403
│   │   ├── check_quorum.yml                # Sonde 2  : Votes, A,V, pmxcfs RW, auto-heal/restore
│   │   ├── check_ha.yml                    # Sonde 3  : CRM, LRM, maintenance, watchdogs
│   │   ├── check_replication.yml           # Sonde 4  : Timers et jobs ZFS pvesr
│   │   ├── check_guests.yml                # Sonde 5  : VM/CT, home-pveX, onboot, order, locks
│   │   ├── check_ct_activity.yml           # Sonde 7  : Web Nginx/HTTPS + Forgejo CI/Git (v2.0.0)
│   │   ├── check_node_activity.yml         # Sonde 6  : Activite locale PVE + consolidation Idle
│   │   ├── check_backups.yml               # Sonde 8  : Planifications et runs vzdump
│   │   ├── check_ceph.yml                  # Sonde 9  : MON/MGR/OSD, sante, flags, guests RBD
│   │   └── check_external_backups.yml      # Sonde 10 : Conformite sauvegardes externes
│   ├── tasks/                              # 13 briques atomiques reutilisables
│   │   ├── run_all_checks.yml              # Execute les 10 sondes + cache hors-ligne + JSON
│   │   ├── task_wake_nodes.yml             # WoL + attente SSH/API/Quorum RW
│   │   ├── task_shutdown_node.yml          # Extinction avec 5 barrieres + heal survivant
│   │   ├── task_heal_quorum.yml            # Deblocage Quorum mono-noeud (expected 1)
│   │   ├── task_wait_and_unlock.yml        # Attente taches + unlock orphelins + resume VM
│   │   ├── task_ha_control.yml             # Armement / desarmement HA et watchdogs LRM
│   │   ├── task_replication_control.yml    # Enable / disable / sync pvesr
│   │   ├── task_guests_placement.yml       # Consolidation pve1/pve2 ou repartition nominale
│   │   ├── task_guests_boot_policy.yml     # Arret onboot=0 / demarrage ordonne onboot=1
│   │   ├── task_ceph_control.yml           # Start/Stop MON/MGR/OSD, pvesm disable, hdparm
│   │   ├── task_guests_storage.yml         # Migration ZFS <-> Ceph + replicate=0 + pvesr
│   │   ├── task_external_backups.yml       # Orchestrateur sauvegardes externes
│   │   └── task_external_backups_target.yml# Execution 3 piliers (delegate_to + become: true)
│   ├── modes/                              # switch_mode.yml, switch_mode_tasks.yml, daily_maintenance.yml
│   ├── power/                              # node_wake_and_wait.yml, node_safe_shutdown.yml
│   ├── guests/                             # guests_placement.yml, guests_boot_policy.yml, wake_and_start_guest.yml
│   ├── ha/                                 # ha_control.yml
│   └── replication/                        # replication_control.yml
├── scripts/                                # 13 wrappers CLI (.bash + .conf.example) + assistant
│   ├── install_wizard.bash                 # Assistant interactif de configuration initiale
│   ├── job_tracker.inc.bash                # Suivi partage des jobs/sondes pour l'UI Web
│   └── external-backups/
│       ├── bkp-pull-stream.bash            # Flux Zero-Transit v3.2.0 (deploy_map ou conf)
│       ├── bkp-pull-stream.conf.defaults   # Modele de configuration bkp-pull-stream
│       ├── pull_ansible_bkp.sudoers.example# Sudoers controleur (ordre ASCII apres 'ansible')
│       ├── pull_ansible_bkp_pve1.sudoers.example # Sudoers noeud stockage PVE (rsync --server)
│       └── bkp-pull.sudoers.example        # Sudoers VM externe (compte bkp-pull lecture seule)
├── systemd/                                # 5 unites systemd (web, eco-watcher, daily-maintenance)
├── web/
│   ├── web_controller.py                   # Serveur WSGI v1.4.0 (127.0.0.1:8080, stdlib)
│   └── public/                             # Interface statique (index.html, app.js, style.css)
└── state/                                  # Etat runtime local (ignore par Git, 0700)
```

## 4. Ordre des 10 sondes et état partagé (`state/`)

`run_all_checks.yml` exécute les 10 sondes dans l'ordre **`1 → 2 → 3 → 4 → 5 → 7 → 6 → 8 → 9 → 10`** (la Sonde 7 précède la Sonde 6 pour que l'éligibilité Idle de chaque nœud PVE reflète l'activité réelle de ses CT/VM Web). Lorsque tous les PVE sont éteints, `replication` et `backups` conservent leur dernier relevé (`from_cache: true`).

| Fichier dans `state/` | Rôle |
| :--- | :--- |
| `cluster_status.json` | Photographie JSON atomique des **10 sondes**. |
| `current_mode.json` | Mode actif déclaré, `auto_shutdown_idle_enabled`, `allow_quorum_loss_used` et horodatage. |
| `external_backups_status.json` | Statut détaillé des sauvegardes externes (lu par la Sonde 10 même PVE éteints). |
| `running_job.json` | PID, action, libellé, durée et code retour de la tâche en cours ou terminée. |
| `probe_running.json` | Indicateur d'exécution d'une sonde périodique (badge en temps réel sur l'UI). |
| `last_action.log` / `.rc` | Journal complet affiché en Section 7 du dashboard et code de sortie. |
| `last_action_epoch` | Horodatage de la dernière action volontaire (protège contre l'extinction auto pendant la fenêtre de grâce). |
| `ceph_saved_repl.json` | Sauvegarde temporaire des jobs `pvesr` et flags `replicate=0` pendant le mode `ceph`. |
| `idle_strikes_*` | Compteurs de cycles d'inactivité consécutifs (`pve1`, `pve2`, `eco`, `ct_<VMID>`). |
| `auth_secret.key` | Secret hexadécimal 256 bits (`0600`) signant le cookie HMAC Web. |

## 5. Concurrence et verrous noyau (`flock`)

* **`/tmp/pve_controller_action.lock` :** verrou exclusif partagé par tous les scripts d'action et `web_controller.py`.
  * En mode non-bloquant (`flock -n`) pour les actions Web (`HTTP 409`), CLI manuels et `eco_idle_watcher.bash` (passe son tour).
  * En attente bloquante (`flock -w 3600`) pour `daily_maintenance.bash` afin d'exécuter la maintenance dès la fin d'une éventuelle action en cours.
* **`/tmp/pve_probe_cluster.lock` :** verrou dédié uniquement à `probe_cluster.bash`.
* En `v1.4.0`, `clear_locks` vérifie `fcntl.flock(LOCK_EX | LOCK_NB)` et renvoie `HTTP 409` avec le PID actif si un job tourne encore ; l'opérateur peut alors l'interrompre proprement via le bouton séparé **Arrêter le job** (`stop_job` → `SIGTERM` sur le groupe de processus).
