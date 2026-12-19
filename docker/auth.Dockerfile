# syntax=docker/dockerfile:1

FROM alpine:3.22 AS artifact

ARG ALBEDO_VERSION
ARG REPOSITORY=pulbhaba/albedo-auth

RUN set -eux; \
    apk add --no-cache ca-certificates curl; \
    asset="albedo-auth-${ALBEDO_VERSION}.jar"; \
    base_url="https://github.com/${REPOSITORY}/releases/download/${ALBEDO_VERSION}"; \
    curl -fsSL -o "/tmp/${asset}" "${base_url}/${asset}"; \
    curl -fsSL -o "/tmp/${asset}.sha256" "${base_url}/${asset}.sha256"; \
    expected="$(awk '{print $1}' "/tmp/${asset}.sha256")"; \
    cd /tmp; \
    printf '%s  %s\n' "${expected}" "${asset}" | sha256sum -c -; \
    cp "/tmp/${asset}" /app.jar

FROM eclipse-temurin:17-jre-alpine

# Apply Alpine security fixes published after the base image was built.
RUN apk upgrade --no-cache

WORKDIR /app

COPY --from=artifact /app.jar /app/app.jar

EXPOSE 8080

ENTRYPOINT ["java", "-jar", "app.jar"]
