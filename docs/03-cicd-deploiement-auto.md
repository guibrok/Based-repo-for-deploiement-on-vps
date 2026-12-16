# RunBook 3 : déploiement automatique depuis GitHub

> **Prérequis** : phases 1 et 2 terminées (l'API tourne déjà sur le VPS via `bash deploy.sh`).
> **Durée** : 30 min · **Résultat** : chaque `git push` sur `main` est testé, puis déployé automatiquement, sans intervention.

## Le flux

```
git push main ─▶ GitHub Actions : deploy.yml
                  │
                  ├─ job "pentest"  (appelle pentest.yml : Gitleaks, npm audit, Trivy, tests d'attaque, ZAP)
                  │     └─ un seul échec ─▶ ❌ STOP, rien n'est déployé
                  │
                  └─ job "deploy" (needs: pentest)
                        ├─ SSH (clé dédiée, empreinte serveur épinglée) ─▶ deploy@VPS
                        │     └─ bash ~/app/deploy.sh <sha du commit>
                        │           fetch ▸ vérif du SHA ▸ git reset ▸ build ▸ up -d ▸ health check
                        │           └─ health check KO ─▶ rollback auto vers la version précédente, job ❌
                        └─ curl https://API_DOMAIN/auth  (vérification publique)
```

| Fichier | Rôle |
|---|---|
| [`.github/workflows/deploy.yml`](../.github/workflows/deploy.yml) | orchestration : pentest puis déploiement |
| [`deploy.sh`](../deploy.sh) | exécuté **sur le VPS** : met à jour, redémarre, vérifie, rollback |

## 1. Créer la clé SSH de la CI

Une clé **dédiée à GitHub Actions**, jamais ta clé personnelle. À faire **sur ton poste** :

```bash
ssh-keygen -t ed25519 -f ./gha_deploy -N "" -C "github-actions-deploy"
ssh-copy-id -i ./gha_deploy.pub deploy@VPS_IP 2>/dev/null \
  || cat gha_deploy.pub | ssh ADMIN_USER@VPS_IP "sudo tee -a /home/deploy/.ssh/authorized_keys"
```

> Si `ssh-copy-id` échoue (deploy n'a pas encore de clé), utiliser la seconde commande, puis sur le VPS :
> `sudo chown -R deploy:deploy /home/deploy/.ssh && sudo chmod 700 /home/deploy/.ssh && sudo chmod 600 /home/deploy/.ssh/authorized_keys`

✅ `ssh -i ./gha_deploy deploy@VPS_IP "cd app && git log --oneline -1"` fonctionne.

**Empreinte du serveur** (protège contre l'usurpation du VPS) :

```bash
ssh-keyscan -t ed25519 VPS_IP > known_hosts_vps
ssh-keygen -lf known_hosts_vps          # comparer avec, sur le VPS :
ssh ADMIN_USER@VPS_IP "ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub"   # même empreinte SHA256
```

## 2. Déclarer les secrets dans GitHub

GitHub → repo → **Settings → Secrets and variables → Actions**

**Secrets** (valeurs chiffrées, jamais affichées dans les logs) :

| Nom | Valeur |
|---|---|
| `VPS_HOST` | `VPS_IP` (ou le nom DNS) |
| `VPS_USER` | `deploy` |
| `VPS_SSH_KEY` | contenu **complet** de `gha_deploy` (clé privée, lignes BEGIN/END comprises) |
| `VPS_KNOWN_HOSTS` | contenu de `known_hosts_vps` |
| `VPS_PORT` | *(optionnel)* si SSH n'écoute pas sur 22 |

**Variables** (onglet *Variables*, non secrètes) :

| Nom | Valeur |
|---|---|
| `PUBLIC_URL` | `https://api-lefevre.pixelforge.fr` (sans `/` final) |
| `APP_DIR` | *(optionnel)* défaut `/home/deploy/app` |

Puis **supprimer `gha_deploy` et `known_hosts_vps` de ton poste** (`shred -u gha_deploy`) : la clé privée ne vit plus que dans GitHub.

## 3. Protéger la production

- **Settings → Environments → New environment** `production` (le workflow l'utilise) : *Deployment branches* = `main` uniquement. Optionnel : *Required reviewers* pour valider chaque mise en prod à la main.
- **Settings → Branches → Add rule** sur `main` : *Require a pull request before merging* + *Require status checks* : cocher les 3 jobs du **Pentest** (ils tournent sur chaque PR). Résultat : on ne peut même plus merger un code qui échoue aux tests.

## 4. Premier déploiement automatique

```bash
git add .github deploy.sh scripts .zap .gitleaks.toml docs infra
git commit -m "ci: déploiement automatique + pentest bloquant"
git push origin main
```

Onglet **Actions** → workflow *CI/CD - Pentest puis déploiement* : les jobs du pentest passent au vert, puis *Déploiement sur le VPS* affiche les logs de `deploy.sh` et se termine par `OK : version xxxxxxx en ligne`.

✅ Sur le VPS : `cat ~/app/.deploy-history` contient le SHA du commit poussé.

Redéployer sans nouveau commit : Actions → workflow → **Run workflow**.

## 5. Ce qui protège ce déploiement

| Mesure | Où |
|---|---|
| Déploiement impossible si un test de sécurité échoue | `needs: pentest` dans `deploy.yml` |
| Clé SSH dédiée, utilisateur sans sudo | secrets `VPS_SSH_KEY`, compte `deploy` |
| Empreinte du serveur vérifiée (pas de `StrictHostKeyChecking=no`) | secret `VPS_KNOWN_HOSTS` |
| Le serveur ne déploie qu'un SHA valide **présent sur `main`** | `deploy.sh`, étape 3 |
| Pas de déploiements simultanés | `concurrency` (GitHub) + `flock` (VPS) |
| Rollback automatique si l'API ne répond pas | `deploy.sh`, étape 5 |
| `GITHUB_TOKEN` en lecture seule | `permissions: contents: read` |
| Secrets de prod uniquement sur le VPS | `.env` jamais dans git ni dans GitHub |

### Durcissement optionnel : clé CI limitée à `deploy.sh`

Dans `/home/deploy/.ssh/authorized_keys`, préfixer la ligne de la clé CI :

```
command="/home/deploy/app/deploy.sh",no-port-forwarding,no-agent-forwarding,no-X11-forwarding,no-pty ssh-ed25519 AAAA... github-actions-deploy
```

Même volée, cette clé ne peut alors **que** lancer `deploy.sh` (le script lit le SHA dans `SSH_ORIGINAL_COMMAND`). `deploy.sh` doit être exécutable (`chmod +x`, déjà le cas dans git).

## Dépannage

| Erreur dans Actions | Cause | Solution |
|---|---|---|
| `Secret VPS_SSH_KEY manquant` | secret absent ou mal nommé | étape 2 |
| `Host key verification failed` | `VPS_KNOWN_HOSTS` faux, ou VPS réinstallé | refaire `ssh-keyscan` + vérifier l'empreinte |
| `Permission denied (publickey)` | clé publique absente de `authorized_keys`, ou `AllowUsers` sans `deploy` | étape 1 ; `sudo sshd -T \| grep allowusers` |
| `fichier .env manquant` | `.env` pas créé sur le VPS | runbook 2, étape 3 |
| `n'est pas sur origin/main` | workflow lancé depuis une autre branche | ne déployer que `main` |
| `un autre déploiement est déjà en cours` | deux déploiements simultanés (ou verrou d'un run tué) | relancer ; le verrou `flock` saute seul quand le processus meurt |
| `rollback effectué` | la nouvelle version ne démarre pas | lire les logs API affichés dans le job ; corriger et re-pousser |
| Job *deploy* "skipped" | le pentest a échoué | voir [04-pentest-ci.md](04-pentest-ci.md) |
