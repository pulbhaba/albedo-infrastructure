# syntax=docker/dockerfile:1

FROM alpine:3.22 AS artifact

ARG ALBEDO_VERSION
ARG REPOSITORY=pulbhaba/albedo-fe

RUN set -eux; \
    apk add --no-cache ca-certificates curl; \
    asset="albedo-fe-${ALBEDO_VERSION}.tar.gz"; \
    base_url="https://github.com/${REPOSITORY}/releases/download/${ALBEDO_VERSION}"; \
    curl -fsSL -o "/tmp/${asset}" "${base_url}/${asset}"; \
    curl -fsSL -o "/tmp/${asset}.sha256" "${base_url}/${asset}.sha256"; \
    expected="$(awk '{print $1}' "/tmp/${asset}.sha256")"; \
    cd /tmp; \
    printf '%s  %s\n' "${expected}" "${asset}" | sha256sum -c -; \
    mkdir -p /site; \
    tar -xzf "/tmp/${asset}" -C /site; \
    test -f /site/index.html

FROM python:3.12-alpine AS runtime-config

ARG VUE_APP_CLIENT_ID=albedo-client
ARG VUE_APP_CLIENT_SECRET
ARG VUE_AUTH_API_URL=
ARG VUE_NOVELS_API_URL=

ENV VUE_APP_CLIENT_ID=${VUE_APP_CLIENT_ID} \
    VUE_APP_CLIENT_SECRET=${VUE_APP_CLIENT_SECRET} \
    VUE_AUTH_API_URL=${VUE_AUTH_API_URL} \
    VUE_NOVELS_API_URL=${VUE_NOVELS_API_URL}

COPY write_runtime_config.py /write_runtime_config.py

RUN python /write_runtime_config.py

FROM nginx:stable-alpine

COPY nginx/default.conf /etc/nginx/conf.d/default.conf
COPY --from=artifact /site/ /usr/share/nginx/html/
COPY --from=runtime-config /config.js /usr/share/nginx/html/config.js

EXPOSE 80
