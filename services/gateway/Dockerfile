# syntax=docker/dockerfile:1
FROM node:22-alpine
RUN apk upgrade --no-cache && rm -rf /var/cache/apk/*
ENV NODE_ENV=production
WORKDIR /app
COPY services/gateway/package.json services/gateway/package-lock.json ./
RUN npm ci --omit=dev && npm cache clean --force
# npm is not needed at runtime; remove it so the image does not ship its dependency tree.
RUN rm -rf /usr/local/lib/node_modules/npm /usr/local/bin/npm /usr/local/bin/npx
COPY services/gateway/src ./src
# The gateway serves the frontend from this directory; the build context must
# therefore be the repository root, not services/gateway.
COPY frontend ./frontend
COPY docker/entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod 0755 /usr/local/bin/entrypoint.sh
ENV FRONTEND_DIR=/app/frontend
USER node
EXPOSE 8080
HEALTHCHECK --interval=15s --timeout=3s --start-period=20s --retries=3 \
  CMD wget -qO- http://127.0.0.1:8080/health || exit 1
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["node", "src/index.js"]
