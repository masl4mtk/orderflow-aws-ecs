FROM nginx/nginx-unprivileged:1.31.7-alpine-slim
USER root
RUN apk upgrade --no-cache
USER nginx
COPY index.html /usr/share/nginx/html/index.html
