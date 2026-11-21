# Modèle de Sécurité & Durcissement

[← Installation](INSTALLATION.md) | [Exploitation & Sauvegarde →](OPERATIONS.md)

## Défense en profondeur du contrôleur Web

L'accès au tableau de bord repose sur 4 couches cumulées (sans mot de passe à saisir et sans certificat client mTLS) :

1. **Filtrage réseau strict (Nginx + pare-feu)** : liste blanche `allow` limitée aux sous-réseaux d'administration et VPN (`deny all` par défaut).
2. **Cookie HMAC persistant (1 an)** : généré à partir de `state/auth_secret.key` (`HMAC-SHA256`), comparé en temps constant (`hmac.compare_digest`), posé avec les drapeaux `HttpOnly; Secure; SameSite=Strict`.
3. **Garde-fous applicatifs (`web_controller.py`)** :
   * Écoute strictement locale sur `127.0.0.1:8080`.
   * Liste blanche stricte des actions, modes et noms de nœuds (aucune commande shell arbitraire).
   * `POST /api/action` exige `Content-Type: application/json` (bloque les CSRF par formulaire HTML, renvoie `415`) et limite le corps à 4096 octets (`413`).
   * Masquage de `/login` dans les journaux WSGI (`HANDLER_SANS_SECRET`) et `access_log off` côté Nginx pour qu'aucune clé ne soit écrite sur disque.
4. **Sandboxing `systemd`** : `ProtectSystem=strict`, `NoNewPrivileges=true`, `PrivateDevices=true`, écriture limitée à `state/`, `~/.ansible/` et `/tmp` (score d'exposition `systemd-analyze security` < 2.5 SAFE).

## Configuration Nginx

### Limites globales (`/etc/nginx/conf.d/00-security-limits.conf`)

*(Vérifier que `server_tokens off;` est défini dans `/etc/nginx/nginx.conf` sans doublon.)*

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

    # Adapter aux sous-reseaux admin / VPN autorises
    allow 127.0.0.1;
    allow 192.168.10.0/24;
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

## Durcissement SSH universel (`00-hardening.conf`)

OpenSSH applique la **première directive lue** : nommer le fichier `/etc/ssh/sshd_config.d/00-hardening.conf` garantit sa priorité sur tout drop-in ultérieur (`50-cloud-init.conf`, etc.).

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

KexAlgorithms sntrup761x25519-sha512@openssh.com,curve25519-sha256,curve25519-sha256@libssh.org,diffie-hellman-group16-sha512,diffie-hellman-group18-sha512
Ciphers chacha20-poly1305@openssh.com,aes256-gcm@openssh.com,aes128-gcm@openssh.com
MACs hmac-sha2-512-etm@openssh.com,hmac-sha2-256-etm@openssh.com
HostKeyAlgorithms ssh-ed25519,rsa-sha2-512,rsa-sha2-256
PubkeyAcceptedAlgorithms ssh-ed25519,sk-ssh-ed25519@openssh.com,rsa-sha2-512,rsa-sha2-256
```

**Exception requise sur les nœuds Proxmox (`pve1`, `pve2`)** : les migrations (`pct`/`qm migrate`) et `pvesr` utilisent SSH en tant que `root` par clé entre nœuds. Sur les PVE uniquement, adapter `AllowUsers` et ajouter le bloc `Match` en fin de fichier :

```sshconfig
AllowUsers admin ansible root@192.168.10.1 root@192.168.10.2

Match Address 192.168.10.1,192.168.10.2
    PermitRootLogin prohibit-password
    AllowTcpForwarding local
```

## Audit rapide Bash (à exécuter sur chaque machine)

Permet de vérifier sans outil tiers la conformité SSH, `sudoers`, verrouillage des mots de passe (`passwd -l`, jamais `passwd -d`) et présence des clés :

```bash
echo "=== 1. SSH ==="
ls -la /etc/ssh/sshd_config.d/
sudo sshd -T | grep -E '^(permitrootlogin|passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication|authenticationmethods|allowusers) '

echo "=== 2. SUDOERS (aucun point dans le nom de fichier) ==="
sudo ls -la /etc/sudoers.d/
sudo visudo -c

echo "=== 3. MOTS DE PASSE (attendu: L ou NP en 2e colonne, jamais P) ==="
sudo passwd -S root admin 2>/dev/null

echo "=== 4. CLES SSH ==="
sudo ls -la /home/admin/.ssh/authorized_keys /home/ansible/.ssh/authorized_keys 2>/dev/null
```