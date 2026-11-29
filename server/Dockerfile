# Serveur Mon Réseau IDF : Node.js seul (aucune dépendance à installer), base SQLite dans /data.
FROM node:24-alpine
ENV NODE_ENV=production \
    PORT=8080 \
    DATABASE_PATH=/data/mon-reseau-idf.db
WORKDIR /app
COPY package.json ./
COPY src ./src
# Le site web, construit depuis web/ juste avant l'envoi (workflow Serveur) ; vide en développement.
COPY public ./public
RUN mkdir -p /data && chown node:node /data
USER node
EXPOSE 8080
VOLUME ["/data"]
HEALTHCHECK --interval=30s --timeout=3s --start-period=10s CMD wget -qO- http://127.0.0.1:8080/health || exit 1
CMD ["node", "--disable-warning=ExperimentalWarning", "src/server.js"]
