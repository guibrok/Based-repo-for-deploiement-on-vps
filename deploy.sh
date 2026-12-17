#!/usr/bin/env bash
# =============================================================================
# deploy.sh : met à jour et relance l'API sur le VPS.
#
# Usage (depuis n'importe quel dossier) :
#   bash deploy.sh
#
# Déroulé :
#   1. vérifie .env, docker, le plugin compose, et le verrou (un seul déploiement à la fois)
#   2. refuse de continuer s'il y a du travail local non commité (rien n'est écrasé)
#   3. met le code à jour depuis origin/main (fast-forward seulement)
#   4. build de l'image AVANT tout redémarrage : si le build casse, l'ancienne version reste en ligne
#   5. recrée nginx si default.conf a changé (fichier monté : Docker ne voit pas la modification)
#   6. démarre / met à jour les containers, sans arrêter les autres
#   7. health check : code d'erreur + logs si l'API ne répond pas
#   8. supprime les images orphelines (jamais les volumes : pas de données perdues)
#
# Code de sortie : 0 = en ligne, 1 = échec (le job GitHub Actions passe au rouge)
# =============================================================================

# Tout est dans une fonction : bash lit le fichier en entier avant de l'exécuter,
# donc un "git pull" qui modifie ce script pendant le run ne casse pas l'exécution.
main() {
  set -Eeuo pipefail

  local APP_DIR OLD_HEAD NEW_HEAD
  APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  HEALTH_URL="${HEALTH_URL:-http://127.0.0.1:7700/auth}"
  cd "$APP_DIR"

  log "Dossier de l'application : $APP_DIR"

  # --- 1. Prérequis -----------------------------------------------------------
  [ -f .env ] || die ".env absent. Fais : cp .env.example .env, puis remplis les valeurs."
  command -v docker >/dev/null || die "docker n'est pas installé"
  docker compose version >/dev/null 2>&1 || die "le plugin docker compose est absent"

  exec 9>"$APP_DIR/.deploy.lock"
  flock -n 9 || die "un autre déploiement est déjà en cours"

  # --- 2. Pas de travail local écrasé -------------------------------------------
  if [ -n "$(git status --porcelain)" ]; then
    git status --short >&2
    die "modifications locales non commitées sur le serveur. Je ne touche à rien."
  fi

  # --- 3. Code à jour depuis main ---------------------------------------------
  OLD_HEAD="$(git rev-parse HEAD)"
  git checkout -q main
  git pull --ff-only -q origin main || die "mise à jour impossible (historique divergent de origin/main)"
  NEW_HEAD="$(git rev-parse HEAD)"

  if [ "$OLD_HEAD" = "$NEW_HEAD" ]; then
    log "Code déjà à jour ($(git rev-parse --short HEAD))"
  else
    log "Code mis à jour : ${OLD_HEAD:0:7} -> ${NEW_HEAD:0:7}"
  fi

  # --- 4. Build d'abord -------------------------------------------------------
  log "Build de l'image API"
  docker compose build api || die "le build a échoué. Les containers en cours n'ont PAS été touchés."

  # --- 5. Nginx si sa config a changé ------------------------------------------
  if ! git diff --quiet "$OLD_HEAD" "$NEW_HEAD" -- default.conf; then
    log "default.conf modifié : recréation du container nginx"
    docker compose up -d --force-recreate nginx
  fi

  # --- 6. Démarrage -----------------------------------------------------------
  log "Démarrage des containers (sans arrêt des autres)"
  docker compose up -d

  # --- 7. Health check ---------------------------------------------------------
  wait_healthy "$HEALTH_URL" || {
    log "Derniers logs :"
    docker compose logs --tail=60 api nginx || true
    die "l'API ne répond pas sur $HEALTH_URL après 60 s"
  }

  # --- 8. Ménage (images seulement, jamais les volumes) ------------------------
  docker image prune -f >/dev/null || true

  log "OK : version $(git rev-parse --short HEAD) en ligne"
}

log() { echo "[deploy $(date +%H:%M:%S)] $*"; }
die() { echo "[deploy] ERREUR : $*" >&2; exit 1; }

wait_healthy() {
  local url="$1" i
  for ((i = 1; i <= 30; i++)); do
    if curl -fsS --max-time 3 "$url" >/dev/null 2>&1; then
      log "API en bonne santé (tentative $i)"
      return 0
    fi
    sleep 2
  done
  return 1
}

main "$@"; exit $?
