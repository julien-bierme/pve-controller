# Architecture & Sondes

[← Accueil](../README.md) | [Modes & Ceph →](MODES.md)

## Topologie logique

```text
                [ Navigateur PC / Mobile ]
                           | HTTPS (TLS 1.2/1.3 + Allowlist IP + Cookie HMAC)
                           v
+------------------------------------------------------------------+
| Hote Controleur (ex: Raspberry Pi - 198.18.10.254)               |
|  - Nginx (443)  ---> web_controller.py (127.0.0.1:8080, WSGI)    |
|  - corosync-qnetd (TCP 5403 : 3e vote Quorum Proxmox)            |
|  - Timers systemd : pve-eco-watcher (5 min),                     |
|                     pve-daily-maintenance (07h00)                |
|  - Scripts Bash (flock) ---> Playbooks Ansible (user: ansible)   |
|  - Coffre ansible-vault (/etc/ansible/.vault_pass, chmod 400)    |
+------------------------------------------------------------------+
          | SSH (cles Ed25519) + API PVE (8006) + WoL (UDP 9)
          +-----------------------------+
          v                             v
+-----------------------+     +-----------------------+
| pve1 (198.18.10.1)    |     | pve2 (198.18.10.2)    |
|  - ZFS local (+ BULK) |<--->|  - ZFS local          |
|  - Ceph MON/MGR/OSD   |     |  - Ceph MON/MGR/OSD   |
|    (optionnel)        |     |    (optionnel)        |
+-----------------------+     +-----------------------+
          | SSH Pull lecture seule (WireGuard, compte bkp-pull)
          v
+-----------------------+
| VM Externe(s)         |
|  - bkp-pull-stream    |
+-----------------------+
```

Le contrôleur est hors du cluster de calcul Proxmox : il reste allumé 24/7 (~3–5 W), porte le 3e vote Corosync (`qnetd`) et peut réveiller ou éteindre `pve1` et `pve2` indépendamment.

## Arborescence du dépôt

```text
pve-controller/
├── ansible.cfg                             # Configuration Ansible (inventaire, become, vault_password_file)
├── README.md                               # Presentation generale et synthese des 7 modes
├── EXTERNAL-BACKUPS.md                     # Documentation des sauvegardes externes Zero-Transit
├── demo/
│   └── index.html                          # Console statique simulee (deployee via GitLab Pages)
├── docs/                                   # Documentation complete (ARCHITECTURE, MODES, INSTALLATION, SECURITY, OPERATIONS)
├── inventory/
│   ├── hosts.yml.defaults                  # Modele d'inventaire Ansible (hosts.yml ignore par Git)
│   ├── host_vars/                          # (Optionnel Zero-Trust, ignore par Git) vault.yml par noeud (ansible_become_password)
│   └── group_vars/all/
│       ├── main.yml.defaults               # Parametres cluster, MAC WoL, token API, seuils Idle, maintenance
│       ├── web_guests.yml.defaults         # Inventaire declaratif des CT/VM Web surveilles (LXC & QEMU)
│       ├── ceph.yml.defaults               # Topologie Ceph (noeuds, disques by-id, politique de migration)
│       ├── external_backups.yml.defaults   # Cibles de sauvegardes externes (local_push & remote_pull)
│       └── vault.yml                       # (Optionnel Zero-Trust, ignore par Git) Secrets chiffres (pve_api_token_secret)
├── playbooks/
│   ├── audit_global.yml                    # Point d'entree des 10 sondes
│   ├── setup_ceph.yml                      # Installation initiale idempotente de Ceph
│   ├── checks/                             # 10 sondes unitaires (sortie JSON consolidee)
│   │   ├── check_reachability.yml          # Sonde 1 : Ping, SSH (22), API (8006), QDevice (5403)
│   │   ├── check_quorum.yml                # Sonde 2 : Votes, pmxcfs RW, QDevice A,V, auto-heal & restauration
│   │   ├── check_ha.yml                    # Sonde 3 : CRM, LRM, mode maintenance, watchdogs
│   │   ├── check_replication.yml           # Sonde 4 : Timers et jobs pvesr ZFS
│   │   ├── check_guests.yml                # Sonde 5 : VM/CT, tags home-pveX, onboot, startup order, locks, taches
│   │   ├── check_node_activity.yml         # Sonde 6 : Activite locale PVE & eligibilite Idle globale
│   │   ├── check_ct_activity.yml           # Sonde 7 : Activite CT/VM Web (LXC pct exec & QEMU qm guest exec)
│   │   ├── check_backups.yml               # Sonde 8 : Planifications et historique des runs vzdump
│   │   ├── check_ceph.yml                  # Sonde 9 : MON/MGR/OSD, sante, flags noout, volumes RBD
│   │   └── check_external_backups.yml      # Sonde 10 : Fraicheur et integrite des sauvegardes externes
│   ├── guests/                             # Playbooks unitaires de pilotage des invites
│   │   ├── guests_boot_policy.yml          # Politique onboot=1 / onboot=0
│   │   ├── guests_placement.yml            # Consolidation mono-noeud ou repartition nominale
│   │   └── wake_and_start_guest.yml        # Smart Wake-to-Web (reveil PVE + demarrage CT/VM + attente port)
│   ├── ha/
│   │   ├── ha_control.yml                  # Point d'entree armement / desarmement HA
│   │   └── ha_tasks.yml                    # Taches HA historiques
│   ├── power/
│   │   ├── node_wake_and_wait.yml          # Reveil WoL + attente Ping/SSH/API/Quorum
│   │   └── node_safe_shutdown.yml          # Extinction securisee avec barrieres
│   ├── replication/
│   │   └── replication_control.yml         # Activation, suspension et sync immediate pvesr
│   ├── tasks/                              # Briques atomiques reutilisables
│   │   ├── run_all_checks.yml              # Execute les 10 sondes + cache hors-ligne + ecriture cluster_status.json
│   │   ├── task_heal_quorum.yml            # Auto-deblocage Quorum mono-noeud (expected 1) et rafraichissement HA
│   │   ├── task_wait_and_unlock.yml        # Attente des vraies taches Proxmox, deverrouillage orphelins, resume paused
│   │   ├── task_wake_nodes.yml             # WoL + attente SSH/API/Quorum RW
│   │   ├── task_shutdown_node.yml          # Extinction avec 5 barrieres (taches, HA, Ceph, quorum, invites, pvesr)
│   │   ├── task_ha_control.yml             # Armement / desarmement ressources HA et standby LRM
│   │   ├── task_replication_control.yml    # Activation / suspension / sync pvesr.timer et jobs
│   │   ├── task_guests_placement.yml       # Consolidation mono-noeud ou repartition nominale
│   │   ├── task_guests_boot_policy.yml     # Arret ordre inverse onboot=0 et demarrage ordonne onboot=1
│   │   ├── task_ceph_control.yml           # Start/Stop MON/MGR/OSD, masquage systemd, pvesm disable, hdparm
│   │   ├── task_guests_storage.yml         # Migration ZFS <-> Ceph + replicate=0 + sauvegarde/restauration pvesr
│   │   ├── task_external_backups.yml       # Orchestrateur des sauvegardes externes (horodatage, boucle, ecriture JSON)
│   │   └── task_external_backups_target.yml# Execution par cible (zfs_sync, projects, full_img) via delegate_to
│   └── modes/
│       ├── switch_mode.yml                 # Playbook de transition de mode
│       ├── switch_mode_tasks.yml           # Logique de transition en 6 phases + assertion finale
│       └── daily_maintenance.yml           # Maintenance quotidienne (ZFS + vzdump + external_backups + restauration)
├── scripts/                                # Wrappers CLI (verrouilles par flock + .conf.example)
│   ├── job_tracker.inc.bash                # Bibliotheque partagee de suivi temps reel pour le dashboard Web
│   ├── switch_mode.bash / .conf.example
│   ├── probe_cluster.bash / .conf.example
│   ├── wake_node.bash / .conf.example
│   ├── shutdown_node.bash / .conf.example
│   ├── wake_and_start_guest.bash / .conf.example
│   ├── eco_idle_watcher.bash / .conf.example
│   ├── daily_maintenance.bash / .conf.example
│   ├── place_guests.bash / .conf.example
│   ├── enforce_guests_boot.bash / .conf.example
│   ├── manage_ha.bash / .conf.example
│   ├── manage_replication.bash / .conf.example
│   ├── web_controller.bash / .conf.example
│   └── external-backups/
│       ├── bkp-pull-stream.bash            # Script v3.1.0 multi-modes (projects, full_img, rrsync, push_rsync, push_projects)
│       ├── bkp-pull-stream.conf.defaults   # Modele de configuration pour bkp-pull-stream.bash
│       ├── bkp-pull.sudoers.example        # Regle sudoers minimale sur VM externe
│       └── 02_ansible_bkp.sudoers.example  # Regle sudoers minimale sur le controleur
├── systemd/                                # 5 unites systemd pretes a deployer
│   ├── pve-controller-web.service
│   ├── pve-daily-maintenance.service / .timer
│   └── pve-eco-watcher.service / .timer
├── web/
│   ├── web_controller.py                   # Serveur WSGI (127.0.0.1:8080, stdlib uniquement)
│   └── public/                             # Interface statique (index.html, app.js, style.css)
└── state/                                  # Runtime local (ignore par Git, chmod 700)
```

## Séparation des inventaires

Ansible charge automatiquement tous les fichiers `.yml` de `inventory/group_vars/all/` ainsi que les variables par hôte dans `inventory/host_vars/<hote>/` :

* `hosts.yml` : adresses IP, adresses MAC WoL, tags nominaux (`expected_home_tag`) et utilisateurs SSH des nœuds Proxmox.
* `main.yml` : paramètres globaux (identifiant/secret ou référence Vault du token API Proxmox, QDevice, temporisations, seuils Idle et paramètres de maintenance quotidienne).
* `web_guests.yml` : liste déclarative des CT/VM applicatifs surveillés par la Sonde 7 et exposés en accès rapide sur le dashboard.
* `ceph.yml` : activation (`ceph_enabled: true|false`), réseaux, pool RBD, politique de migration (`ha`, `all`, `tagged`, `none`) et chemins `/dev/disk/by-id/...` par nœud.
* `external_backups.yml` : activation (`external_backups_enabled`), nœud de stockage ZFS BULK, datasets `pbs-staging`, chemins Projets et rétentions par machine.
* `vault.yml` & `host_vars/<hote>/vault.yml` *(optionnel, recommandé Zero-Trust)* : fichiers chiffrés via `ansible-vault` stockant respectivement le secret API Proxmox et les mots de passe `ansible_become_password` uniques par nœud (déchiffrés en RAM via `vault_password_file` dans `ansible.cfg`).

Chaque fichier privé possède un homologue `.defaults` (ou `.conf.example` pour `scripts/`) versionné dans Git. Les fichiers réels sont exclus par `.gitignore`.

## Les 10 sondes, cache hors-ligne et état partagé (`state/`)

Toute décision (interface Web, `switch_mode`, `eco_idle_watcher`, `daily_maintenance`) s'appuie sur l'état consolidé écrit de façon atomique par `run_all_checks.yml` :

| Sonde | Fichier | Périmètre vérifié |
|---|---|---|
| **Sonde 1** | `check_reachability.yml` | État `corosync-qnetd` (port 5403), Ping, SSH (22) et API Proxmox (8006) de `pve1` et `pve2`. |
| **Sonde 2** | `check_quorum.yml` | Quorum (`Quorate: Yes`), montage `/etc/pve` en écriture (`pmxcfs_writable`), drapeaux QDevice (`A,V`) et auto-restauration `corosync.conf` au retour du QDevice. |
| **Sonde 3** | `check_ha.yml` | État CRM, LRM par nœud, détection de `node-maintenance`, watchdogs `active` vs `standby` et LRM restés actifs à vide (`lrm_stuck_active_nodes`). |
| **Sonde 4** | `check_replication.yml` | État `pvesr.timer` par nœud, jobs configurés/actifs/suspendus, syncs en cours et `fail_count`. |
| **Sonde 5** | `check_guests.yml` | Inventaire complet CT/VM (hors templates), `onboot`, `startup_order`, tags `home-pve1`/`home-pve2`, verrous (dont `is_orphan_lock`) et vraies tâches actives (excluant `vncproxy`/`termproxy`). |
| **Sonde 6** | `check_node_activity.yml` | Activité locale PVE (sessions SSH hors `ansible`, consoles Web, scrub/resilver ZFS, opérations admin dans les autres CT, uptime et délai de grâce `last_action_epoch`) et synthèse `idle_ready_for_shutdown`. |
| **Sonde 7** | `check_ct_activity.yml` | Activité applicative des invités déclarés dans `web_guests.yml` (LXC via `pct exec` et VM QEMU via `qm guest exec`) : port Web passif `ss -tlnH`, SSH humain, processus admin, débit réseau (Ko/s), logs Nginx filtrés en Python, connexions établies et sonde personnalisée `custom_busy_cmd`. |
| **Sonde 8** | `check_backups.yml` | Planifications `/cluster/backup` et 8 dernières exécutions `vzdump` du cluster. |
| **Sonde 9** | `check_ceph.yml` | Services `ceph-mon`/`mgr`/`osd` par nœud, `ceph status`, flags `noout`, et inventaire de tous les volumes encore présents sur le pool RBD (`guests_on_ceph`). |
| **Sonde 10** | `check_external_backups.yml` | Conformité et fraîcheur (`OK`, `EXPIRED`, `FAILED`, `NEVER`, `DISABLED`) des 3 piliers (`full_img`, `zfs_sync`, `projects`) depuis `state/external_backups_status.json`, opérationnelle même quand les 2 PVE sont éteints. |

**Cache hors-ligne (`from_cache: true`) :** lorsque tous les nœuds Proxmox sont éteints (`online_pve_nodes == []`), `run_all_checks.yml` relit le précédent `state/cluster_status.json` pour préserver l'affichage des réplications `pvesr` et des sauvegardes `vzdump` dans le tableau de bord avec l'horodatage de capture (`cached_at`).

| Fichier dans `state/` | Rôle |
|---|---|
| `cluster_status.json` | Photographie complète produite par les 10 sondes. |
| `current_mode.json` | Mode actif déclaré, état `auto_shutdown_idle_enabled`, `allow_quorum_loss_used` et horodatage. |
| `external_backups_status.json` | Historique et statut vérifié des sauvegardes externes (lu par la Sonde 10). |
| `running_job.json` | Métadonnées (PID, action, libellé, durée, code retour) de la tâche en cours (Web ou CLI via `job_tracker.inc.bash`). |
| `probe_running.json` | Indicateur d'exécution en cours de la sonde périodique (affiché en badge temps réel sur le dashboard). |
| `last_action.log` / `.rc` | Journal brut et code de sortie de la dernière action exécutée. |
| `last_action_epoch` | Horodatage Unix de la dernière action contrôleur (alimente la fenêtre de grâce `min_grace_after_action_sec`). |
| `ceph_saved_repl.json` | Sauvegarde temporaire des jobs `pvesr` et flags `replicate=0` modifiés lors d'un passage en mode `ceph`. |
| `idle_strikes_*` | Compteurs de cycles d'inactivité consécutifs (`pve1`, `pve2`, `eco`, `ct_<VMID>`). |
| `auth_secret.key` | Secret hexadécimal 256 bits utilisé pour signer le cookie HMAC (`chmod 600`). |
| `web_controller.pid` / `web_server.log` | PID et journal du serveur WSGI lors d'un lancement via `scripts/web_controller.bash`. |

## Auto-guérison du Quorum (`task_heal_quorum.yml`)

En cas d'indisponibilité temporaire du QDevice ou de démarrage d'un seul nœud PVE bloqué sans quorum :
1. Si le QDevice (`5403`) répond, `task_heal_quorum.yml` restaure `/etc/corosync/corosync.conf` depuis `/etc/pve/corosync.conf` et relance `corosync-qdevice`.
2. Si le QDevice est injoignable et que `auto_heal_single_node_quorum` est actif, il sauvegarde `corosync.conf.qdev.bak`, retire temporairement le bloc `device { ... }` en local (validé par `corosync -t`) et applique `pvecm expected 1` pour rendre `/etc/pve` accessible en écriture.
3. Dès que le QDevice (`5403`) redevient joignable, la Sonde 2 (`check_quorum.yml`) restaure automatiquement `corosync.conf` et réattache le 3e vote (`A,V`) sans intervention humaine.

## Interface Web & API HTTP WSGI (`web/web_controller.py`)

Le micro-serveur Python (`wsgiref`, zéro dépendance externe) écoute exclusivement sur `127.0.0.1:8080` derrière Nginx HTTPS et sert l'interface statique (`web/public/`) ainsi que 5 endpoints :

| Route | Méthode | Rôle |
|---|---|---|
| `/login?key=<SECRET>` | `GET` | Valide le secret (`hmac.compare_digest`), pose le cookie HMAC 1 an (`HttpOnly; Secure; SameSite=Strict`) et redirige vers `/`. |
| `/logout` | `GET` | Expire le cookie d'authentification et redirige. |
| `/api/status` | `GET` | Retourne l'état consolidé (`cluster_status.json`), l'état du job/sonde en cours, le résumé du mode actif et le résultat temps réel du moteur de conformité `FN_VERIFIER_CONFORMITE()`. |
| `/api/logs` | `GET` | Retourne le contenu de `state/last_action.log`, le code retour et l'état d'exécution. |
| `/api/action` | `POST` | Exige `Content-Type: application/json` (corps ≤ 4096 octets) et n'accepte que **7 actions sur liste blanche** : `probe`, `switch_mode`, `wake_node`, `shutdown_node`, `wake_guest`, `daily_maintenance`, `clear_locks`. |

Les actions lancées en arrière-plan par le dashboard exportent `PVE_LAUNCHED_BY_WEB=1` et écrivent leur avancement dans `state/running_job.json` et `state/last_action.log` ; les scripts autonomes lancés par les timers `systemd` (`eco_idle_watcher.bash`, `daily_maintenance.bash`) s'appuient sur `scripts/job_tracker.inc.bash` pour offrir exactement la même visibilité en direct sur le tableau de bord.

## Concurrence et verrous

Deux verrous noyau distincts gérés par `flock` évitent toute collision sans bloquer la supervision :

* **`/tmp/pve_controller_action.lock`** : verrou exclusif partagé par toutes les actions modificatrices (`switch_mode`, `wake_node`, `shutdown_node`, `wake_and_start_guest`, `place_guests`, `enforce_guests_boot`, `manage_ha`, `manage_replication`, `eco_idle_watcher`, `daily_maintenance`).
  * Les actions interactives et `eco_idle_watcher.bash` utilisent `flock -n` (non bloquant) : impossible de lancer deux transitions simultanément.
  * `daily_maintenance.bash` utilise `flock -w 3600` (attente bloquante jusqu'à 1 h) afin de ne pas rater la fenêtre quotidienne si une transition est déjà en cours à 07h00.
  * Le serveur Web vérifie à la fois `running_job.json` (PID actif hors zombie via `/proc/<pid>/stat`) et le verrou noyau via `fcntl.flock(LOCK_EX | LOCK_NB)`. En cas d'action concurrente, l'API renvoie `409 Conflict`.
* **`/tmp/pve_probe_cluster.lock`** : verrou dédié à `probe_cluster.bash` (lecture seule) pour éviter de lancer deux sondes manuelles concurrentes.
