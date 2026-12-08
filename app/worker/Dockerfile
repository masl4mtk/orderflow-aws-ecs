FROM node:26-alpine3.23 AS build
WORKDIR /app
COPY package.json .
RUN npm install --omit=dev
COPY . .

FROM node:26-alpine3.23
WORKDIR /app
COPY --from=build /app/node_modules ./node_modules
COPY worker.js .
USER node
CMD ["node", "worker.js"]