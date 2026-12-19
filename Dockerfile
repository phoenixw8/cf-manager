# syntax=docker/dockerfile:1
# CF Manager — All-in-One Docker image
# Backend serves the built frontend as static files.
# Build context must be the repository root:
#   docker build -f docker/Dockerfile -t cf-manager .

# ---------- Frontend builder ----------
FROM node:24-alpine AS frontend-builder
WORKDIR /app
COPY frontend/package.json frontend/package-lock.json ./
RUN --mount=type=cache,target=/root/.npm npm ci --ignore-scripts
COPY frontend/ ./
RUN npm run build

# ---------- Backend builder ----------
FROM node:24-alpine AS backend-builder
WORKDIR /app
# better-sqlite3 native build toolchain
RUN --mount=type=cache,target=/var/cache/apk apk add --no-cache python3 make g++
COPY backend/package.json backend/package-lock.json ./
RUN --mount=type=cache,target=/root/.npm npm ci
COPY backend/ ./
# Shared files that backend imports from src/data and src/services
# (normally synced by scripts/sync-shared.js before tsc)
COPY shared/model-pricing.json ./src/data/model-pricing.json
COPY shared/catalog.schema.json ./src/services/catalog.schema.json
COPY shared/catalogValidator.ts ./src/services/catalogValidator.ts
COPY shared/ ./src/shared/
# gen-version reads the repository-root CHANGELOG.md
COPY CHANGELOG.md ./CHANGELOG.md
COPY scripts/gen-version.js ./scripts/gen-version.js
# gen-catalog-validator reads shared/catalog.schema.json relative to the repo root
COPY shared/catalog.schema.json ./shared/catalog.schema.json
COPY scripts/gen-catalog-validator.js ./scripts/gen-catalog-validator.js
ENV BACKEND_SRC=/app/src
RUN node scripts/gen-version.js backend \
 && CATALOG_VALIDATOR_OUT=/app/src/services/catalogValidate.generated.ts node scripts/gen-catalog-validator.js \
 && npx tsc

# ---------- Runtime ----------
FROM node:24-alpine
WORKDIR /app
ENV NODE_ENV=production
ENV PORT=3000
ENV DB_PATH=/app/data/cf-manager.db
ENV STATIC_DIR=/app/public
RUN apk add --no-cache su-exec tini wget
COPY --from=backend-builder /app/node_modules ./node_modules
RUN npm prune --omit=dev --ignore-scripts
COPY --from=backend-builder /app/dist ./dist
COPY --from=frontend-builder /app/dist ./public
COPY backend/package.json ./package.json
COPY docker/entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh && mkdir -p /app/data
VOLUME ["/app/data"]
EXPOSE 3000
HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 \
  CMD wget -qO- http://127.0.0.1:3000/api/health || exit 1
ENTRYPOINT ["/sbin/tini", "--", "/usr/local/bin/entrypoint.sh"]
CMD ["node", "dist/index.js"]
