#!/usr/bin/env bash
# =============================================================================
# deploy.sh — Déploiement de l'API sur le VPS (appelé par GitHub Actions via SSH,
# ou à la main en cas de besoin).
#
# Usage :
#   bash deploy.sh            -> déploie la dernière version de origin/main
#   bash deploy.sh <sha>      -> déploie un commit précis (c'est ce que fait la CI)
#
# Ce que fait le script :
#   1. vérifie les prérequis (.env, docker, git)
#   2. pose un verrou (deux déploiements ne peuvent pas se chevaucher)
#   3. place le code exactement sur le commit demandé
#   4. reconstruit et redémarre les containers
#   5. vérifie que l'API répond (health check)
#   6. en cas d'échec : revient automatiquement au commit précédent (rollback)
#
# Code de sortie : 0 = déployé et en bonne santé, 1 = échec (la CI passe au rouge)
# =============================================================================

# Tout le script est dans une fonction : bash la lit en entier avant de
# l'exécuter. Indispensable, car "git reset" peut réécrire ce fichier pendant
# qu'il tourne.
main() {
  set -Eeuo pipefail

  # Réglages surchargeables par variables d'environnement
  APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  BRANCH="${DEPLOY_BRANCH:-main}"
  HEALTH_URL="${HEALTH_URL:-http://127.0.0.1:7700/auth}"
  HEALTH_RETRIES="${HEALTH_RETRIES:-30}" # x 2 s = 60 s max
  local TARGET PREVIOUS

  # Commit à déployer : argument, ou commande SSH forcée (voir docs/03), ou tête de branche
  TARGET="${1:-${SSH_ORIGINAL_COMMAND:-}}"
  TARGET="${TARGET##* }"   # garde le dernier mot (cas "bash deploy.sh <sha>" en commande forcée)
  [ "$TARGET" = "deploy.sh" ] && TARGET=""

  cd "$APP_DIR"
  log "Déploiement dans $APP_DIR"

  # --- 1. Prérequis -----------------------------------------------------------
  [ -f .env ] || die "fichier .env manquant dans $APP_DIR (voir docs/02-runbook-deploiement.md)"
  command -v docker >/dev/null || die "docker n'est pas installé"
  docker compose version >/dev/null 2>&1 || die "le plugin docker compose est absent"

  # --- 2. Verrou ---------------------------------------------------------------
  exec 9>"$APP_DIR/.deploy.lock"
  flock -n 9 || die "un autre déploiement est déjà en cours"

  # --- 3. Code -----------------------------------------------------------------
  PREVIOUS="$(git rev-parse HEAD)"
  log "Version actuelle : ${PREVIOUS:0:7}"

  git fetch --prune --quiet origin "$BRANCH"
  if [ -z "$TARGET" ]; then
    TARGET="$(git rev-parse "origin/$BRANCH")"
  fi
  # On n'accepte qu'un SHA de commit (évite toute injection via l'argument)
  [[ "$TARGET" =~ ^[0-9a-f]{7,40}$ ]] || die "référence invalide : '$TARGET' (SHA attendu)"
  git cat-file -e "$TARGET^{commit}" 2>/dev/null || die "commit $TARGET introuvable après fetch"
  # Sécurité : on ne déploie que des commits présents sur la branche de prod
  git merge-base --is-ancestor "$TARGET" "origin/$BRANCH" \
    || die "le commit $TARGET n'est pas sur origin/$BRANCH"

  log "Passage sur ${TARGET:0:7}"
  # Le serveur est un miroir du dépôt : les modifs locales sont écrasées (.env est ignoré par git)
  git reset --hard --quiet "$TARGET"

  # --- 4. Build + démarrage ----------------------------------------------------
  if ! start_stack; then
    rollback "$PREVIOUS"
    die "échec du build ou du démarrage — rollback effectué vers ${PREVIOUS:0:7}"
  fi

  # --- 5. Health check ---------------------------------------------------------
  if ! wait_healthy; then
    log "Derniers logs de l'API :"
    docker compose logs --tail=40 api || true
    rollback "$PREVIOUS"
    die "l'API ne répond pas — rollback effectué vers ${PREVIOUS:0:7}"
  fi

  # --- 6. Ménage ---------------------------------------------------------------
  docker image prune -f >/dev/null || true
  echo "$(date -Iseconds) ${TARGET}" >> "$APP_DIR/.deploy-history"
  log "OK : version ${TARGET:0:7} en ligne"
}

log() { echo "[deploy $(date +%H:%M:%S)] $*"; }
die() { echo "[deploy] ERREUR : $*" >&2; exit 1; }

start_stack() {
  log "Build de l'image"
  docker compose build --pull api || return 1
  log "Démarrage des containers"
  docker compose up -d --remove-orphans || return 1
  # La config Nginx est un fichier monté : docker ne voit pas ses changements
  docker compose exec -T nginx nginx -t >/dev/null 2>&1 || return 1
  docker compose exec -T nginx nginx -s reload >/dev/null || return 1
}

wait_healthy() {
  log "Vérification de $HEALTH_URL"
  local i
  for ((i = 1; i <= HEALTH_RETRIES; i++)); do
    if curl -fsS --max-time 3 "$HEALTH_URL" >/dev/null 2>&1; then
      log "API en bonne santé (tentative $i)"
      return 0
    fi
    sleep 2
  done
  return 1
}

rollback() {
  local prev="$1"
  log "ROLLBACK vers ${prev:0:7}"
  git reset --hard --quiet "$prev"
  # Remarque : les migrations de BDD ne sont pas annulées (voir docs/02, section rollback)
  start_stack && wait_healthy || log "ATTENTION : le rollback lui-même a échoué, intervention manuelle requise"
}

main "$@"
exit
