# API Books (Express + TypeORM + PostgreSQL)

API REST de gestion de livres, support de l'atelier **Déploiement, CI/CD et tests de pénétration**.

## Lancer en local

    cp .env.example .env        # puis adapte les valeurs
    docker compose up --build

L'application est exposée sur http://localhost:7700 (via Nginx). Adminer : http://localhost:8080.

## Comptes de test (créés par le seed)

| Email | Rôle | Mot de passe |
|---|---|---|
| `admin@example.com` | admin | `SEED_ADMIN_PASSWORD` du `.env` |
| `user@example.com` | user | `SEED_USER_PASSWORD` du `.env` |

## Production et tests

Voir [`docs/README.md`](docs/README.md) : index des phases, secrets GitHub et adaptations de la VM.
