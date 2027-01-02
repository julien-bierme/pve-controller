# Guide de Contribution (`pve-controller`)

Merci de votre intérêt pour `pve-controller`. Ce dépôt suit une discipline stricte d'ingénierie système et de lisibilité.

## Structure du dépôt

* `playbooks/` : 35 playbooks Ansible (`checks/`, `tasks/`, `modes/`, `power/`, `guests/`, `ha/`, `replication/`).
* `scripts/` : wrappers CLI Bash + fichiers `.conf.example`, `install_wizard.bash` et `external-backups/`.
* `web/` : serveur WSGI Python stdlib (`web_controller.py`) et interface statique (`web/public/`).
* `systemd/` : unités `.service` et `.timer` de référence.
* `inventory/` : modèles anonymisés `.defaults` (aucune donnée réelle ne doit jamais être commitée).
* `docs/` : documentation technique complète (100 % anonymisée, adresses RFC 2544 `198.18.0.0/15`).

## Conventions de code obligatoires

* **Encodage :** 100 % ASCII dans tout le code source, les commentaires, les journaux et les messages CLI (aucun accent dans les scripts/playbooks/Python).
* **Style Bash / Python / JS :** indentation stricte de 2 espaces, style Allman (`then`, `do` et `{` sur la ligne suivante), longueur cible 80 caractères, variables en `MAJUSCULES_SNAKE_CASE`, fonctions préfixées en `FN_MAJUSCULES` documentées au format shdoc (`@description`, `@arg`, `@stdout`/`@return`, `@exitcode`, `@example`).
* **Codes retour :** conformes à `sysexits.h` (`0` OK, `64` usage, `66` fichier absent, `70` erreur logicielle, `74` I/O).
* **Zéro dépendance externe côté Web :** `web_controller.py` n'utilise que la bibliothèque standard Python 3 ; `web/public/` n'utilise aucun CDN ni framework externe.
* **Confidentialité :** toute nouvelle documentation ou fichier `.defaults` doit utiliser exclusivement des adresses RFC 2544 (`198.18.x.x`) et des noms génériques (`apps.acme-lab.example`, `ctrl-hq-01`).

## Contrôles obligatoires avant Pull Request

```bash
# 1. Compilation Python
python3 -m py_compile web/web_controller.py

# 2. Syntaxe Bash sur tous les scripts
for S in scripts/*.bash scripts/external-backups/*.bash; do bash -n "$S" || exit 1; done

# 3. Validite YAML de tous les playbooks et modeles .defaults
python3 -c 'import yaml, glob; fs=glob.glob("playbooks/**/*.yml", recursive=True)+glob.glob("inventory/**/*.defaults", recursive=True); [yaml.safe_load(open(f)) for f in fs]; print(f"OK ({len(fs)} YAML)")'
```
