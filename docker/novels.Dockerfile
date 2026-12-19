# syntax=docker/dockerfile:1

FROM python:3.12-slim

ARG ALBEDO_VERSION
ARG REPOSITORY=pulbhaba/albedo-novels

ENV PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PIP_NO_CACHE_DIR=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    HOST=0.0.0.0 \
    PORT=8000

WORKDIR /download

RUN set -eux; \
    version="${ALBEDO_VERSION#v}"; \
    asset="albedo_novel_service-${version}-py3-none-any.whl"; \
    base_url="https://github.com/${REPOSITORY}/releases/download/${ALBEDO_VERSION}"; \
    apt-get update; \
    apt-get install -y --no-install-recommends ca-certificates curl; \
    rm -rf /var/lib/apt/lists/*; \
    curl -fsSL -o "${asset}" "${base_url}/${asset}"; \
    curl -fsSL -o "${asset}.sha256" "${base_url}/${asset}.sha256"; \
    expected="$(awk '{print $1}' "${asset}.sha256")"; \
    printf '%s  %s\n' "${expected}" "${asset}" | sha256sum -c -; \
    pip install --no-cache-dir "./${asset}[local]"

WORKDIR /app

EXPOSE 8000

CMD ["python", "-m", "albedo_novels_local"]
