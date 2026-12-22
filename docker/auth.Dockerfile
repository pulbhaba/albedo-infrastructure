# syntax=docker/dockerfile:1
#
# Albedo's auth image: an albedo-auth release (Albedo configuration for eXplosion) plus the
# eXplosion release jar it pins. Both downloads are checked against their published SHA-256.

FROM alpine:3.22 AS artifact

# albedo-auth release tag (AUTH_VERSION).
ARG ALBEDO_VERSION
ARG REPOSITORY=pulbhaba/albedo-auth
ARG EXPLOSION_REPOSITORY=pulbhaba/eXplosion

RUN set -eux; \
    apk add --no-cache ca-certificates curl; \
    cd /tmp; \
    fetch() { \
      curl -fsSL -o "$2" "$1/$2"; \
      curl -fsSL -o "$2.sha256" "$1/$2.sha256"; \
      printf '%s  %s\n' "$(awk '{print $1}' "$2.sha256")" "$2" | sha256sum -c -; \
    }; \
    overlay="albedo-auth-${ALBEDO_VERSION}.tar.gz"; \
    fetch "https://github.com/${REPOSITORY}/releases/download/${ALBEDO_VERSION}" "${overlay}"; \
    mkdir /overlay; \
    tar -xzf "${overlay}" -C /overlay --strip-components=1; \
    explosion_version="$(tr -d '[:space:]' < /overlay/EXPLOSION_VERSION)"; \
    jar="explosion-${explosion_version}.jar"; \
    fetch "https://github.com/${EXPLOSION_REPOSITORY}/releases/download/${explosion_version}" "${jar}"; \
    cp "${jar}" /app.jar

FROM eclipse-temurin:17-jre-alpine

# Apply Alpine security fixes published after the base image was built.
RUN apk upgrade --no-cache

WORKDIR /app

COPY --from=artifact /app.jar /app/app.jar
# Spring Boot reads ./config/ relative to the working directory, so the albedo
# profile's settings apply whenever SPRING_PROFILES_ACTIVE includes albedo.
COPY --from=artifact /overlay/config/ /app/config/

EXPOSE 8080

ENTRYPOINT ["java", "-jar", "app.jar"]
