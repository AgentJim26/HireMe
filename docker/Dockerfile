# syntax=docker/dockerfile:1
#
# Combined HireMe image: ASP.NET Core backend + built SPA + Chromium.
# Build context is the HireMe repository root with source checkouts at
# .build/backend and .build/frontend (see README.md for local builds).

# 1. Build the frontend SPA (platform-independent output).
FROM --platform=$BUILDPLATFORM node:22-bookworm-slim AS frontend-build

WORKDIR /src/frontend

COPY .build/frontend/package.json ./
RUN npm install --no-audit --no-fund

COPY .build/frontend/ ./
RUN npm run build


# 2. Publish the backend for the target architecture.
FROM mcr.microsoft.com/dotnet/sdk:10.0 AS backend-build

WORKDIR /src/backend

COPY .build/backend/ ./
RUN dotnet publish HireMe.csproj -c Release -o /app/publish --nologo


# 3. Runtime: .NET 10 + Chromium, serving the API and SPA on one origin.
FROM mcr.microsoft.com/playwright/dotnet:v1.66.0-noble AS runtime

ARG VERSION=dev
ARG BACKEND_VERSION=""
ARG FRONTEND_VERSION=""
ARG REVISION=""

LABEL org.opencontainers.image.title="HireMe" \
      org.opencontainers.image.description="HireMe backend, web app and Chromium runtime" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.revision="${REVISION}" \
      org.opencontainers.image.source="https://github.com/HireMeOrganisation/HireMe" \
      org.opencontainers.image.url="https://github.com/HireMeOrganisation/HireMe" \
      org.opencontainers.image.licenses="AGPL-3.0-only" \
      com.hireme.backend.version="${BACKEND_VERSION}" \
      com.hireme.frontend.version="${FRONTEND_VERSION}"

ENV ASPNETCORE_ENVIRONMENT=Production \
    ASPNETCORE_HTTP_PORTS=8080 \
    PrivateKeyPath=/data/keys/private_key.pem \
    PublicKeyPath=/data/keys/public_key.pem

WORKDIR /app

RUN mkdir -p /data/keys /app/wwwroot && chown -R 1654:1654 /data /app

COPY --from=backend-build --chown=1654:1654 /app/publish /app
COPY --from=frontend-build --chown=1654:1654 /src/frontend/dist /app/wwwroot

USER 1654:1654

EXPOSE 8080

HEALTHCHECK --interval=15s --timeout=5s --start-period=30s --retries=5 \
  CMD curl -fsS http://127.0.0.1:8080/healthz || exit 1

ENTRYPOINT ["dotnet", "HireMe.dll"]
