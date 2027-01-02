# Modèle de Sécurité & Durcissement

[← Sauvegardes externes](EXTERNAL-BACKUPS.md) | [Exploitation & Dépannage →](OPERATIONS.md)

## 1. Défense en profondeur du contrôleur Web (4 couches)

1. **Filtrage réseau strict (Nginx + pare-feu) :** liste blanche `allow` limitée aux sous-réseaux d'administration/VPN (`deny all` par défaut) et rate-limiting par zone.
2. **Cookie HMAC persistant (`pve_ctrl_auth`, 1 an) :** signé via `HMAC-SHA256` depuis `state/auth_secret.key` (`0600`), comparé en temps constant (`hmac.compare_digest`), posé avec `HttpOnly; Secure; SameSite=Strict`.
3. **Garde-fous applicatifs (`web_controller.py` `v1.4.0`) :**
   * Écoute strictement locale sur `127.0.0.1:8080`.
   * Whitelist stricte des actions (`probe`, `switch_mode`, `wake_node`, `shutdown_node`, `wake_guest`, `daily_maintenance`, `clear_locks`, `stop_job`), modes et nœuds.
   * `POST /api/action` impose `Content-Type: application/json` (`415` sinon, anti-CSRF) et payload `<= 4096` octets (`413`).
   * Masquage de `/login` dans les journaux WSGI (`HANDLER_SANS_SECRET`) et `access_log off` côté Nginx.
4. **Sandboxing `systemd` (`pve-controller-web.service`) :**
   * `ProtectSystem=strict`, `PrivateDevices=true`, `ProtectKernelTunables/Modules/Logs/Clock=true`, `RestrictNamespaces=true`, `UMask=0077`.
   * **`ReadWritePaths=/home/ansible/pve-controller/state /home/ansible/.ansible /tmp -/var/log/sudo-io` :** inclut `-/var/log/sudo-io` afin que l'audit `sudo` (`log_input, log_output`) ne bloque pas les actions lancées depuis le dashboard Web.
   * `NoNewPrivileges=false` et `RestrictSUIDSGID=false` sur `pve-controller-web.service` et `pve-daily-maintenance.service` pour permettre l'appel `sudo -n /usr/local/sbin/bkp-pull-stream.bash` (`pve-eco-watcher.service` conserve `NoNewPrivileges=true`).

## 2. Modèle `sudoers` (moindre privilège & ordre lexical ASCII)

> **Règle d'or `/etc/sudoers.d/` :** `sudo` évalue les fichiers dans l'ordre ASCII (`0-9` avant `a-z`) et applique **la dernière règle correspondante**. Tout fichier contenant un point (`.`) est ignoré.

* **Règle générale (`/etc/sudoers.d/ansible`, `0440`) :**
  ```text
  Defaults:ansible log_input, log_output, syslog=authpriv, timestamp_timeout=0
  ansible ALL=(ALL:ALL) ALL
  ```
  Le mot de passe unique de chaque nœud PVE est stocké dans `inventory/host_vars/pve{1,2}/vault.yml` (chiffré `ansible-vault`, lu via `vault_password_file = /etc/ansible/.vault_pass` en `0400`).
* **Exceptions `NOPASSWD` ciblées (si sauvegardes externes activées) :** placées dans **`/etc/sudoers.d/pull_ansible_bkp`** (`p` > `a`, évalué **après** `ansible`) :
  * Contrôleur : `scripts/external-backups/pull_ansible_bkp.sudoers.example`
  * Nœud de stockage `pve1` : `scripts/external-backups/pull_ansible_bkp_pve1.sudoers.example`
  * VM externe : `/etc/sudoers.d/bkp-pull` depuis `scripts/external-backups/bkp-pull.sudoers.example`

## 3. Configuration Nginx de référence (RFC 2544)

### Limites globales (`/etc/nginx/conf.d/00-security-limits.conf`)
```nginx
limit_req_zone $binary_remote_addr zone=pve_global:10m rate=10r/s;
limit_req_zone $binary_remote_addr zone=pve_actions:10m rate=2r/s;
limit_req_zone $binary_remote_addr zone=pve_login:10m rate=5r/m;
limit_conn_zone $binary_remote_addr zone=pve_conn:10m;
```

### Vhost HTTPS (`/etc/nginx/sites-available/pve-controller`)
```nginx
server {
    listen 80;
    server_name _;
    return 301 https://$host$request_uri;
}

server {
    listen 443 ssl;
    http2 on;
    server_name _;

    ssl_certificate     /etc/ssl/pve-controller/pve-ctrl.crt;
    ssl_certificate_key /etc/ssl/pve-controller/pve-ctrl.key;
    ssl_protocols       TLSv1.2 TLSv1.3;
    ssl_ciphers         ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-CHACHA20-POLY1305:ECDHE-RSA-CHACHA20-POLY1305;
    ssl_prefer_server_ciphers on;
    ssl_session_tickets off;
    ssl_session_timeout 10m;

    access_log /var/log/nginx/pve-controller-access.log;
    error_log  /var/log/nginx/pve-controller-error.log warn;

    # Adapter a vos sous-reseaux d'administration / VPN
    allow 127.0.0.1;
    allow 198.18.10.0/24;
    allow 198.18.50.0/24;
    deny all;

    client_max_body_size 16k;
    client_body_timeout 10s;
    client_header_timeout 10s;
    limit_conn pve_conn 15;

    add_header Strict-Transport-Security "max-age=63072000; includeSubDomains" always;
    add_header X-Frame-Options "DENY" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "no-referrer" always;
    add_header Permissions-Policy "camera=(), microphone=(), geolocation=(), usb=()" always;
    add_header Content-Security-Policy "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self'; connect-src 'self'; object-src 'none'; base-uri 'self'; frame-ancestors 'none'; form-action 'self';" always;

    location = /login {
        limit_except GET { deny all; }
        limit_req zone=pve_login burst=3 nodelay;
        access_log off;
        proxy_pass [http://127.0.0.1:8080](http://127.0.0.1:8080);
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-Proto https;
    }

    location = /api/action {
        limit_except POST { deny all; }
        limit_req zone=pve_actions burst=4 nodelay;
        proxy_pass [http://127.0.0.1:8080](http://127.0.0.1:8080);
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-Proto https;
        proxy_read_timeout 30s;
    }

    location / {
        limit_except GET HEAD { deny all; }
        limit_req zone=pve_global burst=20 nodelay;
        proxy_pass [http://127.0.0.1:8080](http://127.0.0.1:8080);
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-Proto https;
        proxy_read_timeout 30s;
    }
}
```

## 4. Durcissement SSH (`/etc/ssh/sshd_config.d/00-hardening.conf`)

OpenSSH applique la **première directive rencontrée** :

```sshconfig
PermitRootLogin no
PubkeyAuthentication yes
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
UsePAM yes
HostbasedAuthentication no
IgnoreRhosts yes
GSSAPIAuthentication no
KerberosAuthentication no

AllowUsers admin ansible

LoginGraceTime 30
MaxAuthTries 3
MaxSessions 5
MaxStartups 10:30:60
LogLevel VERBOSE
SyslogFacility AUTH

X11Forwarding no
AllowTcpForwarding no
AllowAgentForwarding no
AllowStreamLocalForwarding no
PermitTunnel no
GatewayPorts no
PermitUserEnvironment no
DebianBanner no
PrintMotd no
Compression no

ClientAliveInterval 300
ClientAliveCountMax 2
TCPKeepAlive no
```

**Exception requise sur `pve1` et `pve2` uniquement** (migrations `pct`/`qm migrate` et `pvesr` entre nœuds) :

```sshconfig
AllowUsers admin ansible root@198.18.10.1 root@198.18.10.2

Match Address 198.18.10.1,198.18.10.2
    PermitRootLogin prohibit-password
    AllowTcpForwarding local
```

## 5. Audit rapide de conformité (sur chaque machine)

```bash
echo "=== 1. SSH ==="
sudo sshd -T | grep -E '^(permitrootlogin|passwordauthentication|pubkeyauthentication|authenticationmethods|allowusers) '

echo "=== 2. SUDOERS (ordre ASCII : pull_ansible_bkp APRES ansible) ==="
sudo ls -la /etc/sudoers.d/
sudo visudo -c
sudo -l -U ansible

echo "=== 3. SANDBOX SYSTEMD & PERMISSIONS SECRETS ==="
grep 'ReadWritePaths=' /etc/systemd/system/pve-controller-web.service 2>/dev/null || true
ls -la /etc/ansible/.vault_pass /home/ansible/pve-controller/state/auth_secret.key 2>/dev/null || true
```
