# syntax=docker/dockerfile:1
FROM node:22-alpine
RUN apk upgrade --no-cache && rm -rf /var/cache/apk/*
ENV NODE_ENV=production
WORKDIR /app
COPY services/user-service/package.json services/user-service/package-lock.json ./
RUN npm ci --omit=dev && npm cache clean --force
# npm is not needed at runtime; remove it so the image does not ship its dependency tree.
RUN rm -rf /usr/local/lib/node_modules/npm /usr/local/bin/npm /usr/local/bin/npx
COPY services/user-service/src ./src
COPY docker/entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod 0755 /usr/local/bin/entrypoint.sh
USER node
EXPOSE 3001
HEALTHCHECK --interval=15s --timeout=3s --start-period=20s --retries=3 \
  CMD wget -qO- http://127.0.0.1:3001/health || exit 1
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["node", "src/index.js"]
