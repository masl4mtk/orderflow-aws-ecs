FROM node:26-alpine3.23 AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev

FROM node:26-alpine3.23
RUN apk upgrade --no-cache && rm -rf /usr/local/lib/node_modules /usr/local/bin/npm /usr/local/bin/npx
WORKDIR /app
COPY --from=build /app/node_modules ./node_modules
COPY server.js .
USER node
EXPOSE 3000
CMD ["node", "server.js"]