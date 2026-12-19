# CF Manager — Docker 完整版镜像（前端构建产物由后端静态托管）
# 构建上下文：仓库根目录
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
# better-sqlite3 原生编译工具链（alpine 需要 python3 + 编译器）
RUN --mount=type=cache,target=/var/cache/apk apk add --no-cache python3 make g++
COPY backend/package.json backend/package-lock.json ./
RUN --mount=type=cache,target=/root/.npm npm ci
COPY backend/ ./
COPY shared/ ./src/shared/
# gen-version 需要 CHANGELOG.md（不存在时生成 fallback 版本号）
COPY CHANGELOG.md ./CHANGELOG.md
COPY scripts/gen-version.js ./scripts/gen-version.js
RUN BACKEND_SRC=/app/src node scripts/gen-version.js backend && npx tsc

# ---------- Runtime ----------
FROM node:24-alpine
WORKDIR /app
ENV NODE_ENV=production
ENV PORT=3000
ENV DB_PATH=/app/data/cf-manager.db
ENV STATIC_DIR=/app/public
# 入口脚本用 su-exec 修复挂载卷属主后降权到 node；tini 转发信号；wget 供 HEALTHCHECK
RUN apk add --no-cache su-exec tini wget
# 仅生产依赖（复用 builder 的 node_modules 再 prune dev）
COPY --from=backend-builder /app/node_modules ./node_modules
RUN npm prune --omit=dev --ignore-scripts
# 后端编译产物 + 前端静态产物
COPY --from=backend-builder /app/dist ./dist
COPY --from=frontend-builder /app/dist ./public
COPY backend/package.json ./package.json
# 入口脚本：修复数据卷属主后降权运行
COPY docker/entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh && mkdir -p /app/data
VOLUME ["/app/data"]
EXPOSE 3000
HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 \
  CMD wget -qO- http://127.0.0.1:3000/api/health || exit 1
ENTRYPOINT ["/sbin/tini", "--", "/usr/local/bin/entrypoint.sh"]
CMD ["node", "dist/index.js"]
