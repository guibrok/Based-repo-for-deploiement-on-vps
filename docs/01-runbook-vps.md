# RunBook 1 : prise en main et sécurisation du VPS

> **Objectif** : passer d'un VPS livré nu (accès root/mot de passe) à un serveur durci, prêt à recevoir Docker.
> **Durée** : 45 min à 1 h · **Cible** : Ubuntu 24.04 LTS (Debian 12 : mêmes commandes, sauf le dépôt Docker, voir étape 8)
> **Résultat** : connexion par clé uniquement, root interdit, pare-feu 22/80/443, fail2ban, mises à jour de sécurité automatiques, Docker installé.

## Variables utilisées dans ce document

| Variable | Exemple | Où la trouver |
|---|---|---|
| `VPS_IP` | `51.91.x.x` | e-mail ou espace client de l'hébergeur |
| `ADMIN_USER` | `yanis` | ton compte d'administration (sudo) |
| `DEPLOY_USER` | `deploy` | compte technique utilisé par GitHub Actions (pas de sudo) |

> ⚠️ **Règle d'or** : pendant toute la phase SSH (étapes 3 à 5), **garde une session ouverte** et teste dans un **second terminal**. Si tu te bloques dehors, il reste la **console KVM/VNC** de l'espace client de l'hébergeur.

---

## 1. Premier accès et mise à jour

```bash
# Depuis ton poste
ssh root@VPS_IP            # ou ubuntu@VPS_IP selon l'hébergeur (puis sudo -i)

# Sur le VPS
apt update && apt full-upgrade -y
apt install -y curl git ufw fail2ban unattended-upgrades ca-certificates
timedatectl set-timezone Europe/Paris
hostnamectl set-hostname pixelforge-lefevre-prod
[ -f /var/run/reboot-required ] && reboot   # redémarre si le noyau a été mis à jour
```

✅ **Vérif** : `lsb_release -a` affiche bien la version attendue, `date` est à l'heure de Paris.

## 2. Créer les utilisateurs

```bash
# Compte d'administration (humain)
adduser ADMIN_USER                # choisir un mot de passe fort (utile pour sudo)
usermod -aG sudo ADMIN_USER

# Compte de déploiement (CI) : pas de mot de passe, pas de sudo
adduser --disabled-password --gecos "" DEPLOY_USER
```

## 3. Authentification par clé SSH

**Sur ton poste** (une seule fois) :

```bash
ssh-keygen -t ed25519 -C "yanis@pixelforge"        # si tu n'as pas déjà ~/.ssh/id_ed25519
ssh-copy-id -i ~/.ssh/id_ed25519.pub ADMIN_USER@VPS_IP
```

✅ **Vérif (second terminal)** : `ssh ADMIN_USER@VPS_IP` se connecte **sans demander le mot de passe du compte**, puis `sudo whoami` répond `root`.

> La clé de `DEPLOY_USER` (utilisée par GitHub Actions) est créée en phase 3 : voir [03-cicd-deploiement-auto.md](03-cicd-deploiement-auto.md).

## 4. Durcir le serveur SSH

On ajoute un fichier dans `sshd_config.d` (plus propre que de modifier le fichier principal).

```bash
sudo tee /etc/ssh/sshd_config.d/00-hardening.conf > /dev/null <<'EOF'
# Pixelforge : durcissement SSH
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
AuthenticationMethods publickey
MaxAuthTries 3
LoginGraceTime 30
X11Forwarding no
AllowUsers ADMIN_USER DEPLOY_USER
EOF

sudo sshd -t && sudo systemctl restart ssh     # sshd -t : teste la config AVANT de redémarrer
```

> 💡 **Pourquoi `00-` ?** Sur les images cloud Ubuntu, `50-cloud-init.conf` contient souvent `PasswordAuthentication yes`. sshd garde **la première valeur lue** : notre fichier doit passer avant.

✅ **Vérif (second terminal, sans fermer le premier)** :

```bash
ssh ADMIN_USER@VPS_IP                                   # doit marcher
ssh root@VPS_IP                                         # doit être refusé
ssh -o PubkeyAuthentication=no ADMIN_USER@VPS_IP        # doit être refusé (Permission denied (publickey))
sudo sshd -T | grep -Ei 'permitrootlogin|passwordauthentication'   # no / no
```

## 5. Pare-feu UFW

```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw limit OpenSSH          # SSH autorisé, mais limité (6 connexions / 30 s par IP)
sudo ufw allow 80/tcp           # HTTP (redirection + renouvellement Let's Encrypt)
sudo ufw allow 443/tcp          # HTTPS
sudo ufw enable
sudo ufw status verbose
```

> ⚠️ **Piège Docker + UFW** : un port publié par Docker (`ports: "8080:8080"`) **contourne UFW**. C'est pourquoi, dans `docker-compose.yml`, tous les ports sont liés à `127.0.0.1` (`127.0.0.1:7700:80`). Ne jamais publier un port sans `127.0.0.1:` devant.

> Le port SSH reste 22 : GitHub Actions s'y connecte depuis des IP qui changent, on ne peut donc pas filtrer par IP. La protection repose sur clé uniquement + fail2ban + `ufw limit`.

## 6. Fail2ban (bannissement des IP qui attaquent SSH)

```bash
sudo tee /etc/fail2ban/jail.local > /dev/null <<'EOF'
[DEFAULT]
bantime  = 1h
findtime = 10m
maxretry = 5
backend  = systemd

[sshd]
enabled = true
EOF
sudo systemctl enable --now fail2ban
sudo systemctl restart fail2ban
```

✅ **Vérif** : `sudo fail2ban-client status sshd` affiche la jail active (et déjà quelques IP bannies après quelques heures en ligne).
🔓 **Débannir une IP** (ex. ta box après des erreurs) : `sudo fail2ban-client set sshd unbanip 1.2.3.4`

## 7. Mises à jour de sécurité automatiques

```bash
sudo dpkg-reconfigure -plow unattended-upgrades     # répondre "Oui"
cat /etc/apt/apt.conf.d/20auto-upgrades             # les deux valeurs doivent être "1"
sudo unattended-upgrade --dry-run --debug | tail -5
```

> Les containers ont `restart: unless-stopped` : ils redémarrent seuls si le serveur reboote.

## 8. Installer Docker (dépôt officiel)

```bash
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] \
https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
  | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
sudo apt update
sudo apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

# Le compte de déploiement pilote Docker sans sudo
sudo usermod -aG docker DEPLOY_USER
```

> Debian 12 : remplacer `linux/ubuntu` par `linux/debian` dans les deux URL.
> ⚠️ Être dans le groupe `docker` équivaut à être root sur la machine : seul `DEPLOY_USER` y est, et sa clé SSH ne sert qu'à la CI.

**Limiter la taille des logs Docker** (sinon le disque se remplit en quelques mois) :

```bash
echo '{ "log-driver": "json-file", "log-opts": { "max-size": "10m", "max-file": "3" } }' \
  | sudo tee /etc/docker/daemon.json
sudo systemctl restart docker
```

✅ **Vérif** : `sudo -u DEPLOY_USER docker run --rm hello-world` affiche "Hello from Docker!"

## 9. (Si VPS ≤ 2 Go de RAM) Ajouter du swap

Le build de l'image (npm ci + TypeScript) peut manquer de mémoire sur un petit VPS.

```bash
sudo fallocate -l 2G /swapfile && sudo chmod 600 /swapfile
sudo mkswap /swapfile && sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
free -h
```

---

## Checklist de fin de phase 1

| Contrôle | Commande | Attendu |
|---|---|---|
| Root interdit | `ssh root@VPS_IP` | `Permission denied` |
| Mot de passe interdit | `ssh -o PubkeyAuthentication=no ADMIN_USER@VPS_IP` | `Permission denied (publickey)` |
| Pare-feu | `sudo ufw status` | 22 (LIMIT), 80, 443 uniquement |
| Fail2ban | `sudo fail2ban-client status sshd` | jail active |
| MAJ auto | `systemctl is-active unattended-upgrades` | `active` |
| Docker | `docker compose version` | v2.x |
| Ports ouverts | `sudo ss -tlnp` | seuls 22 (et 80/443 après la phase 2) écoutent sur `0.0.0.0` |

## Dépannage

| Symptôme | Cause probable | Solution |
|---|---|---|
| `Permission denied (publickey)` pour ton compte | clé non copiée ou mauvais droits | via la console KVM : `chmod 700 ~/.ssh && chmod 600 ~/.ssh/authorized_keys` |
| Connexion qui expire d'un coup | IP bannie par fail2ban | attendre 1 h ou débannir via la console KVM |
| `sshd -t` affiche une erreur | faute de frappe dans `00-hardening.conf` | corriger **avant** tout redémarrage |
| `docker: permission denied` | groupe pas encore pris en compte | se déconnecter / reconnecter |
