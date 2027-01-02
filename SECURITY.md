# Politique de Sécurité (`pve-controller`)

## Modèle de confiance

`pve-controller` orchestre un cluster Proxmox VE critique et doit être déployé exclusivement sur un réseau d'administration isolé (VLAN d'administration ou VPN WireGuard) :

* **Aucune exposition publique directe :** le serveur WSGI écoute uniquement sur `127.0.0.1:8080`, derrière Nginx HTTPS muni d'une allowlist IP stricte (`deny all` par défaut) et d'un rate-limiting dédié.
* **Moindre privilège et zéro mot de passe en clair :** les secrets (`ansible_become_password`, token API Proxmox, secret HMAC) sont protégés par `ansible-vault` et exclus de Git via `.gitignore`.
* **Audit `sudo-io` et exceptions ciblées :** aucune règle `NOPASSWD: ALL` n'est requise ; seules les commandes de flux backup sont autorisées via `/etc/sudoers.d/pull_ansible_bkp` (évalué après `ansible` en ordre ASCII).
* **Sandboxing `systemd` :** le service Web tourne sous `ProtectSystem=strict` avec écriture limitée à `state/`, `~/.ansible`, `/tmp` et `-/var/log/sudo-io`.

Pour le détail complet des règles `sudoers`, clés SSH, Nginx et l'audit de conformité, consulter [docs/SECURITY.md](docs/SECURITY.md).

## Versions maintenues

| Version | Statut de support sécurité |
| :---: | :--- |
| `v2.x` (`main`) | Maintenue activement |
| `< v2.0` | Non maintenue |

## Signaler une vulnérabilité

Ne pas ouvrir d'issue publique contenant un exploit ou une faille non corrigée. Utiliser les canaux privés de sécurité du dépôt (ou contacter le mainteneur) en précisant :

1. Le composant affecté (`web_controller.py`, playbook, script Bash ou configuration Nginx/`sudoers`).
2. Les étapes minimales de reproduction et l'impact estimé.
3. Toute piste de correctif éventuelle.
