FROM node:22-alpine AS build

WORKDIR /app

ARG VITE_SAIYDD_API_URL=http://localhost:8000
ARG VITE_SAIYDD_PIN=
ENV VITE_SAIYDD_API_URL=${VITE_SAIYDD_API_URL} \
    VITE_SAIYDD_PIN=${VITE_SAIYDD_PIN}

COPY package.json package-lock.json ./
RUN npm ci

COPY . .
RUN npm run build

FROM nginx:1.27-alpine

COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=build /app/dist /usr/share/nginx/html

EXPOSE 5174
