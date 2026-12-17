#!/usr/bin/env bash
#
# Smoke-test a published HireMe image with the bundled-Postgres Compose stack.
#
# Usage:
#   ./scripts/smoke-image.sh <image-version>
#   # or, to only run the HTTP checks against an already running server:
#   SMOKE_BASE_URL=http://127.0.0.1:18080 ./scripts/smoke-image.sh
#
# Requirements: Docker with the Compose plugin (unless SMOKE_BASE_URL is set),
# curl and python3. The image must be pullable (log in to GHCR first for a
# private package).
set -euo pipefail

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

note() {
  printf '==> %s\n' "$*"
}

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE_VERSION="${1:-${HIREME_VERSION:-}}"
PROJECT="hireme-smoke"
STARTED_COMPOSE=0
SMOKE_DIR=""
BASE_URL=""

cleanup() {
  local status=$?
  if [ "$STARTED_COMPOSE" = "1" ] && [ -n "$SMOKE_DIR" ] && [ -d "$SMOKE_DIR" ]; then
    if [ "$status" -ne 0 ]; then
      printf '\n--- compose ps ---\n' >&2
      (cd "$SMOKE_DIR" && docker compose -p "$PROJECT" ps 2>&1 || true) >&2
      printf '\n--- compose logs (tail 100) ---\n' >&2
      (cd "$SMOKE_DIR" && docker compose -p "$PROJECT" logs --tail 100 2>&1 || true) >&2
    fi
    (cd "$SMOKE_DIR" && docker compose -p "$PROJECT" down -v --remove-orphans >/dev/null 2>&1 || true)
  fi
  if [ -n "$SMOKE_DIR" ] && [ -d "$SMOKE_DIR" ]; then
    rm -rf "$SMOKE_DIR"
  fi
  exit "$status"
}
trap cleanup EXIT

command -v curl >/dev/null 2>&1 || die "required tool not found: curl"

SMOKE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/hireme-smoke.XXXXXX")"
# The container runs as UID 1654 and bind-mounts the config file, so the
# temporary directory must be traversable and the config world-readable.
chmod 755 "$SMOKE_DIR"

if [ -n "${SMOKE_BASE_URL:-}" ]; then
  BASE_URL="${SMOKE_BASE_URL%/}"
  note "Skipping Docker Compose; testing existing server at $BASE_URL"
else
  [ -n "$IMAGE_VERSION" ] || die "usage: $0 <image-version> (or set HIREME_VERSION or SMOKE_BASE_URL)"
  command -v docker >/dev/null 2>&1 || die "required tool not found: docker"
  command -v python3 >/dev/null 2>&1 || die "required tool not found: python3"
  [ -f "$REPO_ROOT/deploy/compose.yaml" ] || die "missing $REPO_ROOT/deploy/compose.yaml"
  [ -f "$REPO_ROOT/deploy/Caddyfile" ] || die "missing $REPO_ROOT/deploy/Caddyfile"
  [ -f "$REPO_ROOT/deploy/appsettings.Production.example.json" ] || die "missing example appsettings"

  cp "$REPO_ROOT/deploy/compose.yaml" "$SMOKE_DIR/compose.yaml"
  cp "$REPO_ROOT/deploy/Caddyfile" "$SMOKE_DIR/Caddyfile"

  note "Rendering smoke config from deploy/appsettings.Production.example.json"
  python3 - "$REPO_ROOT/deploy/appsettings.Production.example.json" "$SMOKE_DIR/appsettings.Production.json" <<'PY'
import json
import sys

source, target = sys.argv[1], sys.argv[2]
with open(source, encoding="utf-8") as handle:
    config = json.load(handle)

connection = "Host=db;Port=5432;Database=hireme;Username=hireme;Password=smoke-test-password;"
config["ConnectionStrings"]["DefaultConnection"] = connection
config["ConnectionStrings"]["HangfireConnection"] = connection
config["PasswordSalt"] = "smoke-test-password-salt-0123456789abcdef"
config["DefaultAdminUserPassword"] = "SmokeAdminPass!234"
config["Frontend"]["ApiUrl"] = ""
config["Frontend"]["DefaultLanguage"] = "de"
config["Turnstile"]["SiteKey"] = "smoke-site-key"
config["Bootstrap"]["EnableTurnstile"] = False
config["Bootstrap"]["EnableInviteOnly"] = True
config["Bootstrap"]["InviteOnlyCode"] = "SMOKE-INVITE"

with open(target, "w", encoding="utf-8") as handle:
    json.dump(config, handle, indent=2)
    handle.write("\n")
PY
  chmod 644 "$SMOKE_DIR/appsettings.Production.json"

  cat >"$SMOKE_DIR/.env" <<EOF
POSTGRES_DB=hireme
POSTGRES_USER=hireme
POSTGRES_PASSWORD=smoke-test-password
HIREME_HTTP_PORT=8080
HIREME_VERSION=$IMAGE_VERSION
EOF

  note "Starting bundled-Postgres stack with image ghcr.io/hiremeorganisation/hireme:$IMAGE_VERSION"
  STARTED_COMPOSE=1
  (cd "$SMOKE_DIR" && docker compose -p "$PROJECT" up -d --quiet-pull)

  BASE_URL="http://127.0.0.1:8080"
  deadline=$((SECONDS + 240))
  until curl -fsS --max-time 3 "$BASE_URL/healthz" -o /dev/null 2>/dev/null; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      die "app at $BASE_URL did not become healthy within 240 seconds"
    fi
    sleep 3
  done
  note "App is healthy"
fi

passes=0
failures=0
HTTP_STATUS=""
HTTP_HEADERS="$SMOKE_DIR/headers"
HTTP_BODY="$SMOKE_DIR/body"

pass() {
  passes=$((passes + 1))
  printf 'PASS  %s\n' "$*"
}

fail() {
  failures=$((failures + 1))
  printf 'FAIL  %s\n' "$*" >&2
}

fetch() {
  local path="$1"
  shift
  HTTP_STATUS="$(curl -sS --max-time 20 -D "$HTTP_HEADERS" -o "$HTTP_BODY" -w '%{http_code}' "$@" "${BASE_URL}${path}")" || HTTP_STATUS="000"
}

header_value() {
  tr -d '\r' <"$HTTP_HEADERS" | grep -iE "^${1}:" | head -n 1 | sed -E 's/^[^:]*:[[:space:]]*//'
}

expect_status() {
  local expected="$1" label="$2"
  if [ "$HTTP_STATUS" = "$expected" ]; then
    pass "$label"
  else
    fail "$label (expected HTTP $expected, got $HTTP_STATUS)"
  fi
}

expect_body() {
  local needle="$1" label="$2"
  if grep -qF -- "$needle" "$HTTP_BODY"; then
    pass "$label"
  else
    fail "$label (response body missing: $needle)"
  fi
}

expect_no_body() {
  local needle="$1" label="$2"
  if grep -qF -- "$needle" "$HTTP_BODY"; then
    fail "$label (response body unexpectedly contains: $needle)"
  else
    pass "$label"
  fi
}

expect_header() {
  local name="$1" needle="$2" label="$3"
  local value
  value="$(header_value "$name")"
  if printf '%s' "$value" | grep -qiF -- "$needle"; then
    pass "$label"
  else
    fail "$label (header $name was '$value')"
  fi
}

# Health
fetch "/healthz"
expect_status 200 "GET /healthz -> 200"
expect_body '"status":"healthy"' "/healthz reports healthy"
expect_header "cache-control" "no-store" "/healthz is not cached"

# Runtime config (must be dynamic even though the SPA dist ships a config.js stub)
fetch "/config.js"
expect_status 200 "GET /config.js -> 200"
expect_header "content-type" "application/javascript" "/config.js has JavaScript content type"
expect_header "cache-control" "no-store" "/config.js is not cached"
expect_body 'window.__HIREME_CONFIG__ = {"apiUrl":"","defaultLanguage":"de"};' "/config.js generated from Frontend:* config"

# Public settings + Turnstile site key
fetch "/Auth/GetPublicSettings"
expect_status 200 "GET /Auth/GetPublicSettings -> 200"
expect_body '"turnstileSiteKey":"smoke-site-key"' "public settings expose Turnstile site key"
expect_body '"enableTurnstile":false' "fresh DB bootstrap EnableTurnstile=false"
expect_body '"enableInviteOnly":true' "fresh DB bootstrap EnableInviteOnly=true"

# SPA + static assets
fetch "/"
expect_status 200 "GET / -> 200"
expect_body '<div id="root">' "GET / serves SPA index.html"
expect_body '<script src="/config.js"></script>' "index.html loads /config.js"
cp "$HTTP_BODY" "$SMOKE_DIR/index.html"

for spa_path in "/login" "/dashboard" "/dashboard/space/123/cv-tracker"; do
  fetch "$spa_path"
  expect_status 200 "SPA fallback $spa_path -> 200"
  if cmp -s "$HTTP_BODY" "$SMOKE_DIR/index.html"; then
    pass "SPA fallback $spa_path serves index.html"
  else
    fail "SPA fallback $spa_path does not match index.html"
  fi
done

fetch "/favicon.png"
expect_status 200 "GET /favicon.png -> 200"

asset_path="$(grep -oE '/assets/[^"]+\.js' "$SMOKE_DIR/index.html" | head -n 1 || true)"
if [ -n "$asset_path" ]; then
  fetch "$asset_path"
  expect_status 200 "GET $asset_path -> 200"
else
  fail "could not find a JS asset in index.html"
fi

fetch "/assets/definitely-missing.js"
expect_status 404 "missing asset -> 404"
expect_no_body '<div id="root">' "missing asset does not serve index.html"

# API 404s and auth gates
for api_path in "/Auth/Nope" "/api/whatever" "/swagger"; do
  fetch "$api_path"
  expect_status 404 "$api_path -> 404"
  expect_no_body '<div id="root">' "$api_path does not fall back to index.html"
done
fetch "/Auth/Login"
expect_status 404 "GET /Auth/Login (wrong method) -> 404"
fetch "/App/GetVersion"
expect_status 401 "unauthenticated /App/GetVersion -> 401"
fetch "/AdminConfig/Get"
expect_status 401 "unauthenticated /AdminConfig/Get -> 401"
fetch "/hangfire"
expect_status 401 "unauthenticated /hangfire -> 401"

# Admin login, bootstrap DB defaults and Op-only endpoints
fetch "/Auth/Login" -X POST -H "Content-Type: application/json" --data '{"email":"admin@localhost","password":"SmokeAdminPass!234"}'
expect_status 200 "POST /Auth/Login (admin) -> 200"
token="$(tr -d '\r\n"' <"$HTTP_BODY")"
if [ -n "$token" ]; then
  pass "admin login returned a token"
else
  fail "admin login returned no token"
fi

fetch "/App/GetVersion" -H "Authorization: Bearer $token"
expect_status 200 "Op bearer token /App/GetVersion -> 200"
expect_body "1.0.0.0" "/App/GetVersion reports backend version"

fetch "/AdminConfig/Get" -H "Authorization: Bearer $token"
expect_status 200 "Op bearer token /AdminConfig/Get -> 200"
expect_body '"inviteOnlyCode":"SMOKE-INVITE"' "DB bootstrap InviteOnlyCode applied"
expect_body '"enableTurnstile":false' "DB bootstrap EnableTurnstile applied"
expect_body '"enableInviteOnly":true' "DB bootstrap EnableInviteOnly applied"

fetch "/healthz"
expect_status 200 "final GET /healthz -> 200"

printf '\n===== %d passed, %d failed =====\n' "$passes" "$failures"
if [ "$failures" -ne 0 ]; then
  die "$failures smoke check(s) failed"
fi
note "All smoke checks passed"
