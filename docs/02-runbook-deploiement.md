# RunBook 2 : déploiement de l'API sur le VPS

> **Prérequis** : phase 1 terminée ([01-runbook-vps.md](01-runbook-vps.md)).
> **Durée** : 45 min · **Résultat** : l'API répond en HTTPS sur `https://API_DOMAIN`, et redémarre seule après un reboot.

## Architecture

```
Internet ──443──▶ Nginx de l'HÔTE (HTTPS Let's Encrypt, HSTS)
                      │ proxy vers 127.0.0.1:7700 (non exposé sur Internet)
                      ▼
          ┌──── docker compose (/home/deploy/app) ─────────────────┐
          │ nginx (rate limit /auth, en-têtes de sécurité, 404 par │
          │        défaut)  ──▶  api (Node/Express, user "node")   │
          │                         ──▶  db (PostgreSQL, volume    │
          │                                  pgdata, non exposé)    │
          │ adminer : profil "tools", éteint par défaut            │
          └─────────────────────────────────────────────────────────┘
```

| Variable | Exemple |
|---|---|
| `API_DOMAIN` | `api-lefevre.pixelforge.fr`, ou sans domaine : `51-91-x-x.sslip.io` (gratuit, voir étape 5) |
| `APP_DIR` | `/home/deploy/app` |
| `REPO_SSH` | `git@github.com:<org>/<repo>.git` |

---

## 1. DNS

Chez le registrar : enregistrement **A** `API_DOMAIN → VPS_IP` (et AAAA si IPv6).
✅ `dig +short API_DOMAIN` renvoie `VPS_IP`.

> Pas de domaine ? `sslip.io` résout `51-91-12-34.sslip.io` vers `51.91.12.34` sans configuration, et Let's Encrypt l'accepte.

## 2. Accès du serveur au dépôt GitHub (deploy key en lecture seule)

> Repo public : passer cette étape et cloner en `https://`.

```bash
ssh ADMIN_USER@VPS_IP
sudo -iu deploy                                          # on travaille en tant que "deploy"
ssh-keygen -t ed25519 -f ~/.ssh/github_deploy -N "" -C "vps-lefevre-readonly"
cat >> ~/.ssh/config <<'EOF'
Host github.com
  IdentityFile ~/.ssh/github_deploy
  IdentitiesOnly yes
EOF
chmod 600 ~/.ssh/config
cat ~/.ssh/github_deploy.pub
```

GitHub → repo → **Settings → Deploy keys → Add deploy key** : coller la clé, **ne pas** cocher *Allow write access*.

```bash
ssh -T git@github.com
# Vérifier que l'empreinte affichée correspond à celle publiée par GitHub :
# https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints
# puis "yes". Message attendu : "Hi <repo>! You've successfully authenticated..."
```

## 3. Cloner le projet et créer le `.env` de production

```bash
git clone REPO_SSH ~/app && cd ~/app

# Secrets générés aléatoirement : rien n'est réutilisé depuis le poste de dev ou la CI
umask 077
cat > .env <<EOF
DB_PASSWORD=$(openssl rand -hex 24)
JWT_SECRET=$(openssl rand -hex 32)
SEED_ADMIN_PASSWORD=Adm-$(openssl rand -hex 10)-A1
SEED_USER_PASSWORD=Usr-$(openssl rand -hex 10)-A1
EOF
ls -l .env            # -rw------- deploy deploy
```

> 🔐 Copier les deux mots de passe `SEED_*` dans le gestionnaire de mots de passe de l'équipe (ce sont les comptes de démo). Le `.env` **ne quitte jamais le serveur** et n'est jamais commité (`.gitignore`).
> ⚠️ `DB_PASSWORD` n'est lu par PostgreSQL **qu'à la création du volume**. Le changer plus tard dans `.env` ne change pas le mot de passe en base (voir "Rotation des secrets").

## 4. Premier lancement

```bash
bash deploy.sh
```

Le script construit l'image, démarre les containers, recharge Nginx, puis teste `http://127.0.0.1:7700/auth`. Sortie attendue : `OK : version xxxxxxx en ligne`.

✅ **Vérifs** :

```bash
docker compose ps                                  # db (healthy), api, nginx : Up
curl -s http://127.0.0.1:7700/auth                 # {"message":"Health check successful"}
curl -s http://127.0.0.1:7700/categories           # 4 catégories
sudo ss -tlnp | grep -E '7700|5432|8080'           # 7700 sur 127.0.0.1 uniquement, 5432 et 8080 absents
```

## 5. Nginx de l'hôte + HTTPS (Let's Encrypt)

```bash
exit                                             # retour sur ADMIN_USER
sudo apt install -y nginx certbot python3-certbot-nginx
sudo sed -i 's/# server_tokens off;/server_tokens off;/' /etc/nginx/nginx.conf
sudo rm -f /etc/nginx/sites-enabled/default

sudo cp /home/deploy/app/infra/nginx/maison-lefevre-api.conf /etc/nginx/sites-available/
sudo sed -i 's/API_DOMAIN/api-lefevre.pixelforge.fr/' /etc/nginx/sites-available/maison-lefevre-api.conf
sudo ln -s /etc/nginx/sites-available/maison-lefevre-api.conf /etc/nginx/sites-enabled/
sudo nginx -t && sudo systemctl reload nginx

# Certificat + redirection automatique HTTP -> HTTPS
sudo certbot --nginx -d api-lefevre.pixelforge.fr --redirect \
     -m tech@pixelforge.fr --agree-tos --no-eff-email
sudo certbot renew --dry-run                     # le renouvellement auto (timer systemd) fonctionne
```

## 6. Recette depuis l'extérieur (ton poste)

```bash
D=https://api-lefevre.pixelforge.fr
curl -s $D/auth                                          # 200 Health check
curl -sI http://api-lefevre.pixelforge.fr/auth | head -1 # 301 -> HTTPS
curl -sI $D/auth | grep -Ei 'strict-transport|x-content-type|x-frame|server'
curl -s -o /dev/null -w '%{http_code}\n' $D/books        # 401 (jeton requis)
curl -s -X POST $D/auth/login -H 'Content-Type: application/json' \
  -d '{"email":"user@example.com","password":"<SEED_USER_PASSWORD>"}'   # renvoie un token
nc -zv VPS_IP 5432 ; nc -zv VPS_IP 7700 ; nc -zv VPS_IP 8080           # tous refusés / timeout
```

Bonus : passer `$D` dans <https://www.ssllabs.com/ssltest/> (note A attendue).

On peut aussi rejouer la batterie de tests de sécurité de la CI contre la prod (lecture + quelques inscriptions de test) :

```bash
BASE_URL=$D USER_PASSWORD='...' ADMIN_PASSWORD='...' bash scripts/security-tests.sh
```

---

## Exploitation au quotidien (en tant que `deploy`, dans `~/app`)

| Besoin | Commande |
|---|---|
| État des services | `docker compose ps` |
| Logs API en direct | `docker compose logs -f --tail=100 api` |
| Logs Nginx | `docker compose logs --tail=100 nginx` |
| Redémarrer l'API | `docker compose restart api` |
| Redéployer `main` à la main | `bash deploy.sh` |
| Historique des déploiements | `cat .deploy-history` |
| Version en ligne | `git log --oneline -1` |
| Adminer (depuis ton poste) | `docker compose --profile tools up -d adminer` sur le VPS, puis `ssh -L 8080:127.0.0.1:8080 deploy@VPS_IP` et <http://localhost:8080>. Éteindre ensuite : `docker compose stop adminer` |
| Console SQL | `docker compose exec db psql -U postgres -d app` |

### Revenir à une version précédente (rollback manuel)

```bash
cat .deploy-history                    # repérer le SHA de la dernière version saine
bash deploy.sh <sha>
```

`deploy.sh` fait déjà un **rollback automatique** si la nouvelle version ne répond pas au health check.
⚠️ Les **migrations de base de données ne sont pas annulées** : une migration qui supprime une colonne casse l'ancienne version. Règle d'équipe : migrations *additives* uniquement (ajouter, puis supprimer dans une version ultérieure).

### Sauvegarde de la base (cron quotidien, 7 jours conservés)

```bash
mkdir -p ~/backups
( crontab -l 2>/dev/null; echo '0 3 * * * cd $HOME/app && docker compose exec -T db pg_dump -U postgres app | gzip > $HOME/backups/app-$(date +\%F).sql.gz && find $HOME/backups -name "*.sql.gz" -mtime +7 -delete' ) | crontab -
```

Restauration : `gunzip -c ~/backups/app-AAAA-MM-JJ.sql.gz | docker compose exec -T db psql -U postgres -d app`
> Les sauvegardes restent sur le même disque : pour la phase 2, prévoir une copie hors serveur (snapshot hébergeur ou `rsync` vers un stockage externe).

### Rotation des secrets

| Secret | Procédure | Effet |
|---|---|---|
| `JWT_SECRET` | modifier `.env` puis `docker compose up -d api` | tous les utilisateurs sont déconnectés |
| `DB_PASSWORD` | `docker compose exec db psql -U postgres -c "ALTER USER postgres PASSWORD 'nouveau';"` puis modifier `.env` puis `docker compose up -d` | aucun |
| Comptes de démo | le seed ne recrée pas un compte existant : changer le mot de passe via SQL/Adminer | — |

## Dépannage

| Symptôme | Diagnostic | Solution |
|---|---|---|
| `502 Bad Gateway` en HTTPS | `curl 127.0.0.1:7700/auth` sur le VPS | stack arrêtée : `docker compose up -d` ; voir `docker compose logs api` |
| L'API redémarre en boucle | `docker compose logs api` | souvent une variable manquante dans `.env` (`JWT_SECRET` < 32 caractères…) |
| `password authentication failed` (db) | `DB_PASSWORD` changé après création du volume | remettre l'ancien, ou procédure de rotation ci-dessus |
| Build tué (`Killed`, exit 137) | manque de RAM | ajouter du swap (runbook 1, étape 9) |
| Certbot échoue | `dig +short API_DOMAIN`, `sudo ufw status` | DNS pas encore propagé ou port 80 fermé |
| Tous les clients reçoivent des 429 | — | vérifier que le Nginx de l'hôte envoie bien `X-Real-IP` (fichier `infra/nginx/…`) |
