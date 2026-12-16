# Documentation d'exploitation : API Maison Lefèvre

À lire dans l'ordre pour reprendre le projet de zéro :

| # | Document | Pour… | Rendu |
|---|---|---|---|
| 1 | [01-runbook-vps.md](01-runbook-vps.md) | prendre en main et sécuriser un VPS nu | RunBook synthétique |
| 2 | [02-runbook-deploiement.md](02-runbook-deploiement.md) | déployer l'API en HTTPS, l'exploiter au quotidien | RunBook du déploiement |
| 3 | [03-cicd-deploiement-auto.md](03-cicd-deploiement-auto.md) | brancher le déploiement automatique GitHub → VPS | `deploy.yml` + `deploy.sh` |
| 4 | [04-pentest-ci.md](04-pentest-ci.md) | comprendre et maintenir les tests de sécurité bloquants | `pentest.yml` + captures |

## Carte des fichiers

```
.github/workflows/deploy.yml     CI/CD : pentest puis déploiement (push sur main)
.github/workflows/pentest.yml    tests de sécurité (PR + appelé avant chaque déploiement)
deploy.sh                        script exécuté sur le VPS (health check + rollback auto)
scripts/security-tests.sh        31 tests d'attaque de l'API
.zap/openapi.yaml, rules.tsv     contrat de l'API et politique de blocage pour OWASP ZAP
.gitleaks.toml                   configuration de la détection de secrets
infra/nginx/…conf                Nginx de l'hôte (HTTPS) à copier sur le VPS
default.conf                     Nginx du compose (rate limit, en-têtes de sécurité)
```

## En cas d'urgence

- L'API ne répond plus : runbook 2, *Dépannage*.
- Revenir à la version précédente : `bash ~/app/deploy.sh <sha>` (SHA dans `~/app/.deploy-history`).
- Bloqué hors du serveur : console KVM de l'hébergeur (runbook 1).
