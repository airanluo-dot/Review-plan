FROM node:24.24.0-bookworm-slim@sha256:57701ab7c5e907b8a28c043c4ae5dad66156fc2016bc05602f07d688cf2c0202
WORKDIR /opt/reviewplan
COPY --chown=node:node package.json ./
COPY --chown=node:node src/*.mjs ./src/
COPY --chown=node:node migrations/*.sql ./migrations/
RUN mkdir -p /var/lib/reviewplan && chown node:node /var/lib/reviewplan && chmod 0700 /var/lib/reviewplan
USER node
ENV REVIEWPLAN_STATE_DIR=/var/lib/reviewplan REVIEWPLAN_LISTEN_HOST=0.0.0.0 REVIEWPLAN_LISTEN_PORT=8443
EXPOSE 8443
HEALTHCHECK --interval=30s --timeout=8s --start-period=10s --retries=3 CMD ["node", "src/probe.mjs"]
CMD ["node", "src/server.mjs"]
