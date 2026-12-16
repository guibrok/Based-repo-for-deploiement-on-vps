# ---------- Étape 1 : build (dépendances de dev + compilation TypeScript) ----------
FROM node:22-slim AS build
WORKDIR /app
COPY package*.json ./
RUN npm ci
COPY tsconfig.json ./
COPY src ./src
# Compile puis retire les dépendances de dev (tsc, tsx, @types...)
RUN npm run build && npm prune --omit=dev

# ---------- Étape 2 : image d'exécution minimale ----------
FROM node:22-slim
ENV NODE_ENV=production
WORKDIR /app

# Correctifs de sécurité de l'OS, puis suppression des outils inutiles à l'exécution
# (npm, npx, corepack, yarn) : moins de code embarqué = moins de CVE et de surface d'attaque
RUN apt-get update \
 && apt-get upgrade -y --no-install-recommends \
 && rm -rf /var/lib/apt/lists/* \
 && rm -rf /usr/local/lib/node_modules /usr/local/bin/npm /usr/local/bin/npx \
           /usr/local/bin/corepack /usr/local/bin/yarn /usr/local/bin/yarnpkg /opt/yarn-*

COPY --from=build --chown=node:node /app/node_modules ./node_modules
COPY --from=build --chown=node:node /app/dist ./dist
COPY --chown=node:node package.json ./

EXPOSE 3000
# Ne pas tourner en root dans le container
USER node
# 1) migrations + seed idempotent  2) démarrage de l'API
CMD ["sh", "-c", "node dist/seed.js && node dist/index.js"]
