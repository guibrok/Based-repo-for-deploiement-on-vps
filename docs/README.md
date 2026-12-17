# Déploiement de l'API Maison Lefèvre : index

Les quatre guides du formateur sont la référence. Ce dépôt contient les fichiers à produire.

| Phase | Guide | Fichiers dans ce dépôt |
|---|---|---|
| 1. Prise en main du VPS | SSH, clés, fail2ban | (aucun fichier : le RunBook est à rédiger par l'élève) |
| 2. Déploiement manuel | Docker Compose, Nginx de l'hôte | `docker-compose.yml`, `Dockerfile`, `default.conf`, `.env.example` |
| 3. Déploiement automatique | `deploy.sh` + GitHub Actions | `deploy.sh`, `.github/workflows/deploy.yml` |
| 4. Pentest en CI | Postman + Newman | `postman/`, `.github/workflows/pentest.yml` |

## Secrets GitHub attendus (guide 3)

`SSH_HOST`, `SSH_PORT`, `SSH_USER`, `SSH_PRIVATE_KEY`, `SSH_KNOWN_HOSTS`, `APP_DIR`
(ex. `/home/ubuntu/apps/<fork>`).

## Adaptations pour la VM vm-06

Ces points viennent de l'infrastructure de l'atelier. Ils ne sont pas dans les guides.

- **SSH** : `ssh -p 2206 ubuntu@<IP>`. Le port public 2206 est redirigé vers le port 22 de la VM. **Ne change pas le port SSH dans la VM** : tu perdrais l'accès.
- **Pare-feu** : pas d'UFW dans le guide. Si tu l'actives, autorise le port 22 dans la VM avant, sinon tu te coupes l'accès.
- **HTTP** : l'application est joignable sur `http://<IP>:8106`. Il n'y a pas de domaine, donc pas de Let's Encrypt. `PUBLIC_URL` vaut `http://<IP>:8106`.
- **Serveur partagé** : ne désactive pas l'authentification par mot de passe sans prévenir le formateur, si d'autres élèves s'en servent.
- **fail2ban** : vérifie les IP vues dans `/var/log/auth.log`. Si toutes les connexions viennent de la même IP (celle de l'hôte), parles-en au formateur avant de garder fail2ban actif.

## Ce qui reste à faire par l'élève

- Rédiger les RunBooks (phase 1 et 2) à partir des commandes réellement tapées.
- Répondre aux questions du §4.8 du guide 2, par écrit.
- Faire les captures d'écran demandées par le guide 4 : un run vert, puis un run rouge après avoir cassé la sécurité.
- Noter les failles trouvées dans la collection, et ce qui les corrige.

## Résultats mesurés

- La collection Postman passe entièrement (51 requêtes, 75 assertions) contre la stack locale.
- Une faille volontaire (suppression de `requireAdmin` sur DELETE) fait passer la collection au rouge.
- Le rate limiting bloque une attaque parallèle (36 réponses 429 sur 60). Une attaque **séquentielle** n'est pas bloquée, elle est seulement ralentie par le hachage argon2. C'est une observation à rapporter dans les failles.
