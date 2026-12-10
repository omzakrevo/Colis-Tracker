FROM node:22-alpine
WORKDIR /app
ENV NODE_ENV=production TZ=UTC
COPY package.json ./
RUN npm install --omit=dev --no-audit --no-fund
COPY server.js ./
COPY public ./public
USER node
EXPOSE 8091
HEALTHCHECK --interval=30s --timeout=5s CMD wget -qO- http://127.0.0.1:8091/sante || exit 1
CMD ["node", "server.js"]
