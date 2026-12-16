#!/usr/bin/env bash
# =============================================================================
# Tests de sécurité "boîte noire" de l'API (joués en CI avant tout déploiement)
#
# Usage : BASE_URL=http://127.0.0.1:7700 \
#         USER_PASSWORD=... ADMIN_PASSWORD=... \
#         bash scripts/security-tests.sh
#
# Variables :
#   BASE_URL        URL de l'API (défaut : http://127.0.0.1:7700, le Nginx du compose)
#   USER_PASSWORD   mot de passe de user@example.com  (SEED_USER_PASSWORD)
#   ADMIN_PASSWORD  mot de passe de admin@example.com (SEED_ADMIN_PASSWORD)
#   CHECK_PROXY     1 = teste aussi ce qui dépend de Nginx (en-têtes, rate limit)
#                   0 = API seule (ex. node lancé en local sans Nginx)
#
# Code de sortie : 0 si tout passe, 1 si au moins un test échoue
#                  -> en CI, un seul échec bloque le déploiement.
# =============================================================================
set -uo pipefail

BASE_URL="${BASE_URL:-http://127.0.0.1:7700}"
USER_EMAIL="user@example.com"
ADMIN_EMAIL="admin@example.com"
USER_PASSWORD="${USER_PASSWORD:?USER_PASSWORD manquant}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:?ADMIN_PASSWORD manquant}"
CHECK_PROXY="${CHECK_PROXY:-1}"

PASS=0
FAIL=0
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

ok()   { echo "  [OK]    $1"; PASS=$((PASS + 1)); }
ko()   { echo "  [ECHEC] $1"; FAIL=$((FAIL + 1)); }
section() { echo; echo "== $1"; }

# req METHOD PATH [curl args...] -> écrit le corps dans $TMP/body, les en-têtes
# dans $TMP/headers, et affiche le code HTTP
req() {
  local method="$1" path="$2"; shift 2
  curl -s -o "$TMP/body" -D "$TMP/headers" -w '%{http_code}' \
    -X "$method" "$BASE_URL$path" "$@"
}

# expect NOM CODE_ATTENDU CODE_OBTENU
expect() {
  if [ "$3" = "$2" ]; then ok "$1 (HTTP $3)"; else ko "$1 : attendu $2, obtenu $3 — $(head -c 200 "$TMP/body")"; fi
}

b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }

json_field() { # json_field FICHIER CHAMP  (sans dépendre de jq)
  node -e 'const o=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));
           const v=process.argv[2].split(".").reduce((a,k)=>a==null?a:a[k],o);
           process.stdout.write(v===undefined?"":String(v));' "$1" "$2" 2>/dev/null
}

login() { # login EMAIL PASSWORD -> affiche le token (vide si échec)
  req POST /auth/login -H 'Content-Type: application/json' \
    -d "{\"email\":\"$1\",\"password\":\"$2\"}" >/dev/null
  json_field "$TMP/body" token
}

echo "Cible : $BASE_URL"

# -----------------------------------------------------------------------------
section "Disponibilité"
code=$(req GET /auth); expect "Health check /auth" 200 "$code"
if [ "$code" != "200" ]; then echo "API injoignable, arrêt."; exit 1; fi

# -----------------------------------------------------------------------------
section "Authentification (A07 - Identification and Authentication Failures)"
code=$(req GET /books); expect "/books sans jeton refusé" 401 "$code"
code=$(req GET /books -H 'Authorization: Bearer nimporte.quoi.ici'); expect "/books avec jeton bidon refusé" 401 "$code"
code=$(req GET /books -H 'Authorization: Basic YWRtaW46YWRtaW4='); expect "Schéma Basic refusé" 401 "$code"

# Jeton "alg: none" qui se prétend admin : doit être rejeté
H=$(printf '{"alg":"none","typ":"JWT"}' | b64url)
P=$(printf '{"sub":"00000000-0000-0000-0000-000000000000","email":"x@x.fr","isAdmin":true,"exp":9999999999}' | b64url)
code=$(req GET /books -H "Authorization: Bearer $H.$P."); expect "JWT alg=none refusé" 401 "$code"

# Jeton HS256 signé avec une mauvaise clé : doit être rejeté
H=$(printf '{"alg":"HS256","typ":"JWT"}' | b64url)
SIG=$(printf '%s' "$H.$P" | openssl dgst -sha256 -hmac "mauvaise-cle-secrete" -binary | b64url)
code=$(req GET /books -H "Authorization: Bearer $H.$P.$SIG"); expect "JWT signé avec une autre clé refusé" 401 "$code"

# Pas d'énumération de comptes : même réponse pour email inconnu et mauvais mot de passe
c1=$(req POST /auth/login -H 'Content-Type: application/json' -d "{\"email\":\"$USER_EMAIL\",\"password\":\"Mauvais-mdp-1\"}"); m1=$(cat "$TMP/body")
c2=$(req POST /auth/login -H 'Content-Type: application/json' -d '{"email":"inconnu@example.com","password":"Mauvais-mdp-1"}'); m2=$(cat "$TMP/body")
if [ "$c1" = "401" ] && [ "$c2" = "401" ] && [ "$m1" = "$m2" ]; then ok "Login : même réponse email inconnu / mauvais mot de passe"; else ko "Énumération de comptes possible ($c1 '$m1' vs $c2 '$m2')"; fi

USER_TOKEN=$(login "$USER_EMAIL" "$USER_PASSWORD")
[ -n "$USER_TOKEN" ] && ok "Login utilisateur simple" || ko "Login utilisateur simple impossible (vérifie USER_PASSWORD)"
ADMIN_TOKEN=$(login "$ADMIN_EMAIL" "$ADMIN_PASSWORD")
[ -n "$ADMIN_TOKEN" ] && ok "Login admin" || ko "Login admin impossible (vérifie ADMIN_PASSWORD)"

# -----------------------------------------------------------------------------
section "Contrôle d'accès (A01 - Broken Access Control)"
code=$(req GET /books -H "Authorization: Bearer $USER_TOKEN"); expect "Utilisateur peut lire /books" 200 "$code"
BOOK='{"title":"Test","author":"Pentest","publishedYear":2020,"categoryId":"00000000-0000-0000-0000-000000000000"}'
code=$(req POST /books -H "Authorization: Bearer $USER_TOKEN" -H 'Content-Type: application/json' -d "$BOOK"); expect "Utilisateur ne peut PAS créer de livre" 403 "$code"
code=$(req DELETE /books/00000000-0000-0000-0000-000000000000 -H "Authorization: Bearer $USER_TOKEN"); expect "Utilisateur ne peut PAS supprimer de livre" 403 "$code"
code=$(req POST /categories -H 'Content-Type: application/json' -d '{"name":"pirate"}'); expect "Aucune route d'écriture sur /categories" 404 "$code"

# Mass assignment : un "isAdmin": true envoyé à l'inscription doit être ignoré
EVIL="pentest-$(date +%s)-$RANDOM@example.com"
req POST /auth/signup -H 'Content-Type: application/json' \
  -d "{\"email\":\"$EVIL\",\"password\":\"Pentest-Passw0rd\",\"isAdmin\":true}" >/dev/null
req POST /auth/login -H 'Content-Type: application/json' -d "{\"email\":\"$EVIL\",\"password\":\"Pentest-Passw0rd\"}" >/dev/null
if [ "$(json_field "$TMP/body" user.isAdmin)" = "false" ]; then ok "Mass assignment isAdmin à l'inscription ignoré"; else ko "Élévation de privilège via isAdmin à l'inscription ! ($(cat "$TMP/body"))"; fi

# -----------------------------------------------------------------------------
section "Injections (A03 - Injection)"
code=$(req GET "/books?categoryId=%27%20OR%201%3D1--" -H "Authorization: Bearer $USER_TOKEN"); expect "SQLi dans ?categoryId rejetée" 400 "$code"
code=$(req GET "/categories/1%27%20OR%20%271%27%3D%271"); expect "SQLi dans /categories/:id rejetée" 400 "$code"
code=$(req POST /auth/login -H 'Content-Type: application/json' -d '{"email":"admin@example.com'"'"' --","password":"x"}'); expect "SQLi dans l'email de login rejetée" 400 "$code"
code=$(req POST /auth/login -H 'Content-Type: application/json' -d '{"email":{"$ne":null},"password":{"$ne":null}}'); expect "Injection d'objet (NoSQL-style) rejetée" 400 "$code"

# -----------------------------------------------------------------------------
section "Gestion des erreurs (A05 - Security Misconfiguration)"
code=$(req POST /auth/login -H 'Content-Type: application/json' -d '{"email": ')
expect "JSON malformé -> 400 (pas 500)" 400 "$code"
if grep -qiE 'stack|at [A-Za-z_.]+ \(|node_modules|SyntaxError' "$TMP/body"; then ko "La réponse d'erreur divulgue une stack trace"; else ok "Pas de stack trace dans les erreurs"; fi
{ printf '{"email":"'; head -c 200000 /dev/zero | tr '\0' 'a'; printf '"}'; } > "$TMP/big.json"
code=$(req POST /auth/login -H 'Content-Type: application/json' --data-binary "@$TMP/big.json")
if [ "$code" = "413" ]; then ok "Corps trop volumineux refusé (HTTP 413)"; else ko "Corps de 200 Ko accepté (HTTP $code)"; fi
code=$(req GET /admin); expect "Route inconnue -> 404" 404 "$code"
code=$(req GET /.env); expect "/.env non exposé" 404 "$code"
code=$(req GET /.git/config); expect "/.git non exposé" 404 "$code"

req GET /auth >/dev/null
if grep -qi '^x-powered-by' "$TMP/headers"; then ko "En-tête X-Powered-By présent"; else ok "Pas d'en-tête X-Powered-By"; fi
req GET /auth -H 'Origin: https://evil.example' >/dev/null
if grep -qiE '^access-control-allow-origin: *(\*|https://evil)' "$TMP/headers"; then ko "CORS ouvert à n'importe quelle origine"; else ok "CORS non ouvert à une origine tierce"; fi

# -----------------------------------------------------------------------------
if [ "$CHECK_PROXY" = "1" ]; then
  section "Reverse proxy Nginx"
  req GET /auth >/dev/null
  if grep -qiE '^server:.*[0-9]' "$TMP/headers"; then ko "Le Server révèle une version : $(grep -i '^server:' "$TMP/headers" | tr -d '\r')"; else ok "Version du serveur masquée"; fi
  grep -qi '^x-content-type-options: *nosniff' "$TMP/headers" && ok "X-Content-Type-Options: nosniff" || ko "X-Content-Type-Options manquant"
  grep -qi '^x-frame-options: *deny' "$TMP/headers"            && ok "X-Frame-Options: DENY"          || ko "X-Frame-Options manquant"
  grep -qi '^content-security-policy:' "$TMP/headers"           && ok "Content-Security-Policy présent" || ko "Content-Security-Policy manquant"

  # Anti brute force : 60 tentatives de login en parallèle doivent déclencher des 429
  sleep 3 # laisse le quota (10 req/s, rafale 20) se reconstituer après les tests précédents
  n429=$(seq 1 60 | xargs -P 30 -I{} curl -s -o /dev/null -w '%{http_code}\n' -X POST \
           "$BASE_URL/auth/login" -H 'Content-Type: application/json' \
           -d '{"email":"bf@example.com","password":"x"}' | grep -c '^429$')
  [ "$n429" -gt 0 ] && ok "Rate limiting actif sur /auth ($n429/60 requêtes en 429)" || ko "Pas de rate limiting sur /auth (60 requêtes parallèles sans 429)"
fi

# -----------------------------------------------------------------------------
echo
echo "Résultat : $PASS OK, $FAIL échec(s)"
[ "$FAIL" -eq 0 ]
