# syntax=docker/dockerfile:1.7

# ---------- Frontend build ----------
FROM node:20-alpine AS frontend-builder
WORKDIR /build

# Workspace manifests (frontend depends on @cf-manager/shared)
COPY package.json package-lock.json ./
COPY shared/package.json shared/package.json
COPY frontend/package.json frontend/package.json

# Install only frontend + shared workspaces (skip backend's native deps)
RUN --mount=type=cache,target=/root/.npm \
    npm ci --ignore-scripts --workspace=@cf-manager/shared --workspace=cf-manager-frontend

# Copy shared + frontend source
COPY shared/ shared/
COPY frontend/ frontend/
COPY scripts/normalize-esbuild-arch.mjs scripts/normalize-esbuild-arch.mjs

# Build frontend (vite)
RUN npm run build -w cf-manager-frontend

# ---------- Backend build ----------
FROM node:20-alpine AS backend-builder
WORKDIR /build

# Build tools for better-sqlite3 native module
RUN apk add --no-cache python3 make g++

# Workspace manifests (backend depends on @cf-manager/shared)
COPY package.json package-lock.json ./
COPY shared/package.json shared/package.json
COPY backend/package.json backend/package.json

# Install backend + shared workspaces, build native modules
RUN --mount=type=cache,target=/root/.npm \
    npm ci --workspace=@cf-manager/shared --workspace=cf-manager-backend

# Copy shared + backend source
COPY shared/ shared/
COPY backend/ backend/

# Build backend (tsc + copy migrations)
RUN npm run build -w cf-manager-backend

# Prune dev dependencies for runtime
RUN npm prune --omit=dev --workspace=@cf-manager/shared --workspace=cf-manager-backend

# ---------- Runtime ----------
FROM node:20-alpine AS runtime

# su-exec for dropping privileges in entrypoint
RUN apk add --no-cache su-exec tini wget

WORKDIR /app

ENV NODE_ENV=production
ENV PORT=3000
ENV DB_PATH=/app/data/cf-manager.db
ENV STATIC_DIR=/app/frontend/dist

# Copy backend build output + node_modules (workspace hoisted)
COPY --from=backend-builder /build/backend/dist ./backend/dist
COPY --from=backend-builder /build/node_modules ./node_modules
COPY --from=backend-builder /build/shared ./shared
COPY backend/package.json ./backend/package.json
COPY package.json ./package.json

# Copy frontend build output
COPY --from=frontend-builder /build/frontend/dist ./frontend/dist

# Copy entrypoint
COPY docker/entrypoint.sh ./entrypoint.sh
RUN chmod +x ./entrypoint.sh && mkdir -p /app/data && chown -R node:node /app

EXPOSE 3000

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD wget -qO- http://127.0.0.1:3000/api/health || exit 1

ENTRYPOINT ["/sbin/tini", "--", "/app/entrypoint.sh"]
CMD ["node", "backend/dist/index.js"]
