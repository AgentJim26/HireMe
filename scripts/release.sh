#!/usr/bin/env bash
#
# Build the combined HireMe release package and publish it as a GitHub Release.
#
# Package version: <backend version>-<frontend version>
#   - backend version:  AssemblyVersion from HireMe-Backend/HireMe.csproj (W.X.Y.Z)
#   - frontend version: version from HireMe-Frontend/package.json (A.B.C)
#
# Optional environment overrides:
#   BACKEND_SRC, FRONTEND_SRC   source checkouts (default: .build/backend, .build/frontend)
#   BACKEND_REF, FRONTEND_REF   ref labels recorded in the manifest (default: master)
#   BACKEND_COMMIT, FRONTEND_COMMIT  commit overrides (default: HEAD of the checkout)
#   DIST_DIR                    output directory (default: dist)
#   PUBLISH                     1 to create/update the GitHub Release, 0 to only build (default: 1)
#   OVERWRITE                   "true" to replace assets of an existing release (default: false)
#   REPO                        release repository (default: $GITHUB_REPOSITORY or HireMeOrganisation/HireMe)
#   TARGET                      commit-ish for a new release tag (default: $GITHUB_SHA)
#   GH_TOKEN or GITHUB_TOKEN    required when PUBLISH=1

set -euo pipefail

export DOTNET_CLI_TELEMETRY_OPTOUT="${DOTNET_CLI_TELEMETRY_OPTOUT:-1}"
export DOTNET_NOLOGO="${DOTNET_NOLOGO:-1}"
export DOTNET_SKIP_FIRST_TIME_EXPERIENCE="${DOTNET_SKIP_FIRST_TIME_EXPERIENCE:-1}"

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

note() {
  printf '==> %s\n' "$*"
}

abspath() {
  case "$1" in
    /*) printf '%s\n' "$1" ;;
    *) printf '%s/%s\n' "$PWD" "$1" ;;
  esac
}

BACKEND_SRC="$(abspath "${BACKEND_SRC:-.build/backend}")"
FRONTEND_SRC="$(abspath "${FRONTEND_SRC:-.build/frontend}")"
DIST_DIR="$(abspath "${DIST_DIR:-dist}")"
BACKEND_REF="${BACKEND_REF:-master}"
FRONTEND_REF="${FRONTEND_REF:-master}"
PUBLISH="${PUBLISH:-1}"
OVERWRITE="${OVERWRITE:-false}"
REPO="${REPO:-${GITHUB_REPOSITORY:-HireMeOrganisation/HireMe}}"
TARGET="${TARGET:-${GITHUB_SHA:-}}"

[ -f "$BACKEND_SRC/HireMe.csproj" ] || die "backend checkout not found at $BACKEND_SRC"
[ -f "$FRONTEND_SRC/package.json" ] || die "frontend checkout not found at $FRONTEND_SRC"

for tool in dotnet node npm tar zip; do
  command -v "$tool" >/dev/null 2>&1 || die "required tool not found: $tool"
done

if ! command -v sha256sum >/dev/null 2>&1 && ! command -v shasum >/dev/null 2>&1; then
  die "required tool not found: sha256sum or shasum"
fi

# Read the two component versions from their single sources of truth.
backend_version="$(
  dotnet msbuild "$BACKEND_SRC/HireMe.csproj" -getProperty:AssemblyVersion -nologo |
    tr -d '\r' | awk 'NF { value = $0 } END { print value }'
)" || die "failed to read AssemblyVersion from backend HireMe.csproj"

frontend_version="$(
  node -e '
    const fs = require("node:fs");
    const pkg = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    process.stdout.write(String(pkg.version ?? ""));
  ' "$FRONTEND_SRC/package.json" | tr -d '\r\n'
)" || die "failed to read version from frontend package.json"

[[ "$backend_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
  die "backend AssemblyVersion must be W.X.Y.Z, got: '${backend_version}'"
[[ "$frontend_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
  die "frontend package.json version must be A.B.C, got: '${frontend_version}'"

version="${backend_version}-${frontend_version}"
note "Package version: $version (backend $backend_version, frontend $frontend_version)"

existing_release=false
if [ "$PUBLISH" = "1" ]; then
  command -v gh >/dev/null 2>&1 || die "GitHub CLI (gh) is required when PUBLISH=1"
  [ -n "${GH_TOKEN:-${GITHUB_TOKEN:-}}" ] ||
    die "GH_TOKEN or GITHUB_TOKEN is required when PUBLISH=1"

  if gh release view "$version" --repo "$REPO" >/dev/null 2>&1; then
    if [ "$OVERWRITE" != "true" ]; then
      note "Release $version already exists in $REPO; skipping build."
      if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
        {
          printf '### Release `%s` already exists\n\n' "$version"
          printf 'Skipped building. Run the workflow manually with `overwrite_existing` enabled to rebuild and replace its assets.\n'
        } >>"$GITHUB_STEP_SUMMARY"
      fi
      exit 0
    fi
    existing_release=true
    note "Release $version already exists; overwrite requested, assets will be replaced."
  fi
fi

lookup_commit() {
  local directory="$1" override="${2:-}"
  if [ -n "$override" ]; then
    printf '%s\n' "$override"
    return 0
  fi
  git -C "$directory" rev-parse HEAD 2>/dev/null || true
}

backend_commit="$(lookup_commit "$BACKEND_SRC" "${BACKEND_COMMIT:-}")"
frontend_commit="$(lookup_commit "$FRONTEND_SRC" "${FRONTEND_COMMIT:-}")"

if [ "$PUBLISH" = "1" ]; then
  [[ "$backend_commit" =~ ^[0-9a-f]{40}$ ]] ||
    die "could not determine backend commit in $BACKEND_SRC"
  [[ "$frontend_commit" =~ ^[0-9a-f]{40}$ ]] ||
    die "could not determine frontend commit in $FRONTEND_SRC"
fi

backend_commit="${backend_commit:-unknown}"
frontend_commit="${frontend_commit:-unknown}"

if [ "$PUBLISH" = "1" ] && [ "$existing_release" = "false" ] && [ -z "$TARGET" ]; then
  TARGET="$(git rev-parse HEAD 2>/dev/null || true)"
  [ -n "$TARGET" ] || die "TARGET or GITHUB_SHA is required to create a release"
fi

stage_name="HireMe-${version}"
stage="$DIST_DIR/$stage_name"
rm -rf "$DIST_DIR"
mkdir -p "$stage/backend" "$stage/frontend" "$stage/licenses"

note "Building backend $backend_version from $BACKEND_REF ($backend_commit)"
dotnet publish "$BACKEND_SRC/HireMe.csproj" -c Release -o "$stage/backend" --nologo
[ -f "$stage/backend/HireMe.dll" ] || die "backend publish did not produce HireMe.dll"

note "Building frontend $frontend_version from $FRONTEND_REF ($frontend_commit)"
(
  cd "$FRONTEND_SRC"
  npm install --no-audit --no-fund
  npm run build
)
[ -f "$FRONTEND_SRC/dist/index.html" ] || die "frontend build did not produce dist/index.html"
cp -R "$FRONTEND_SRC/dist/." "$stage/frontend/"

printf '%s\n' "$version" >"$stage/VERSION"

cp "$BACKEND_SRC/LICENSE" "$stage/LICENSE"
for component in backend frontend; do
  if [ "$component" = "backend" ]; then
    component_src="$BACKEND_SRC"
  else
    component_src="$FRONTEND_SRC"
  fi
  if [ -f "$component_src/THIRD-PARTY-NOTICES.md" ]; then
    cp "$component_src/THIRD-PARTY-NOTICES.md" "$stage/licenses/THIRD-PARTY-NOTICES.$component.md"
  fi
  if [ -f "$component_src/LICENSING.md" ]; then
    cp "$component_src/LICENSING.md" "$stage/licenses/LICENSING.$component.md"
  fi
done

MANIFEST_PATH="$stage/manifest.json" \
  VERSION="$version" \
  BACKEND_VERSION="$backend_version" \
  FRONTEND_VERSION="$frontend_version" \
  BACKEND_REF="$BACKEND_REF" \
  FRONTEND_REF="$FRONTEND_REF" \
  BACKEND_COMMIT="$backend_commit" \
  FRONTEND_COMMIT="$frontend_commit" \
  node <<'NODE'
const fs = require("node:fs");
const env = process.env;
const manifest = {
  name: "HireMe",
  version: env.VERSION,
  backend: {
    repository: "https://github.com/HireMeOrganisation/HireMe-Backend",
    version: env.BACKEND_VERSION,
    ref: env.BACKEND_REF,
    commit: env.BACKEND_COMMIT,
  },
  frontend: {
    repository: "https://github.com/HireMeOrganisation/HireMe-Frontend",
    version: env.FRONTEND_VERSION,
    ref: env.FRONTEND_REF,
    commit: env.FRONTEND_COMMIT,
  },
  builtAt: new Date().toISOString(),
};
fs.writeFileSync(env.MANIFEST_PATH, JSON.stringify(manifest, null, 2) + "\n");
NODE

PACKAGE_README="$stage/README.md" \
  VERSION="$version" \
  BACKEND_VERSION="$backend_version" \
  FRONTEND_VERSION="$frontend_version" \
  BACKEND_COMMIT="$backend_commit" \
  FRONTEND_COMMIT="$frontend_commit" \
  node <<'NODE'
const fs = require("node:fs");
const env = process.env;
const lines = [
  `# HireMe ${env.VERSION}`,
  "",
  "Combined release of the HireMe backend and frontend.",
  "",
  `- **Backend:** \`${env.BACKEND_VERSION}\` — \`HireMe-Backend\` @ \`${env.BACKEND_COMMIT}\``,
  `- **Frontend:** \`${env.FRONTEND_VERSION}\` — \`HireMe-Frontend\` @ \`${env.FRONTEND_COMMIT}\``,
  "",
  "## Contents",
  "",
  "- `backend/` — published .NET 10 web API. Run it from that directory with `./HireMe` (Linux) or `dotnet HireMe.dll`.",
  "- `frontend/` — static production build; serve these files from any web server.",
  "- `manifest.json` — machine-readable versions and source commits.",
  "- `VERSION` — combined package version.",
  "- `LICENSE` and `licenses/` — AGPL-3.0-only license, licensing policies and third-party notices.",
  "",
  "## Requirements",
  "",
  "- .NET 10 runtime, PostgreSQL and production settings/environment variables for the backend; see the backend README.",
  "- Playwright Chromium for PDF rendering and JavaScript-rendered job pages; install it after extracting, as described in the backend README.",
  "- A static web server for the frontend. The API URL is baked into the build from the frontend's `.env.production`.",
  "",
  "Setup guides:",
  "- https://github.com/HireMeOrganisation/HireMe-Backend#getting-started",
  "- https://github.com/HireMeOrganisation/HireMe-Frontend#getting-started",
  "",
];
fs.writeFileSync(env.PACKAGE_README, lines.join("\n"));
NODE

if [[ "$backend_commit" =~ ^[0-9a-f]{40}$ ]]; then
  backend_source="[\`${BACKEND_REF}\` @ \`${backend_commit:0:7}\`](https://github.com/HireMeOrganisation/HireMe-Backend/commit/${backend_commit})"
else
  backend_source="\`${BACKEND_REF}\` @ \`${backend_commit}\`"
fi
if [[ "$frontend_commit" =~ ^[0-9a-f]{40}$ ]]; then
  frontend_source="[\`${FRONTEND_REF}\` @ \`${frontend_commit:0:7}\`](https://github.com/HireMeOrganisation/HireMe-Frontend/commit/${frontend_commit})"
else
  frontend_source="\`${FRONTEND_REF}\` @ \`${frontend_commit}\`"
fi

RELEASE_NOTES="$DIST_DIR/release-notes.md" \
  VERSION="$version" \
  BACKEND_VERSION="$backend_version" \
  FRONTEND_VERSION="$frontend_version" \
  BACKEND_SOURCE="$backend_source" \
  FRONTEND_SOURCE="$frontend_source" \
  node <<'NODE'
const fs = require("node:fs");
const env = process.env;
const lines = [
  `# HireMe ${env.VERSION}`,
  "",
  "Combined release of the HireMe backend and frontend.",
  "",
  `- **Backend:** ${env.BACKEND_VERSION} — ${env.BACKEND_SOURCE}`,
  `- **Frontend:** ${env.FRONTEND_VERSION} — ${env.FRONTEND_SOURCE}`,
  "",
  "## Assets",
  "",
  `- \`HireMe-${env.VERSION}.tar.gz\``,
  `- \`HireMe-${env.VERSION}.zip\``,
  "- `SHA256SUMS`",
  "",
  "The package contains `backend/` (.NET 10 publish output), `frontend/` (static Vite build), `manifest.json`, `VERSION`, `README.md`, `LICENSE` and `licenses/` (licensing policies and third-party notices).",
  "",
];
fs.writeFileSync(env.RELEASE_NOTES, lines.join("\n"));
NODE

note "Creating archives"
(
  cd "$DIST_DIR"
  tar -czf "HireMe-${version}.tar.gz" "$stage_name"
  zip -qr "HireMe-${version}.zip" "$stage_name"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "HireMe-${version}.tar.gz" "HireMe-${version}.zip" >SHA256SUMS
  else
    shasum -a 256 "HireMe-${version}.tar.gz" "HireMe-${version}.zip" >SHA256SUMS
  fi
)

if [ "$PUBLISH" = "1" ]; then
  release_url="https://github.com/${REPO}/releases/tag/${version}"
  assets=(
    "$DIST_DIR/HireMe-${version}.tar.gz"
    "$DIST_DIR/HireMe-${version}.zip"
    "$DIST_DIR/SHA256SUMS"
  )

  if [ "$existing_release" = "true" ]; then
    note "Updating existing release $version"
    gh release upload "$version" --repo "$REPO" --clobber "${assets[@]}"
    gh release edit "$version" --repo "$REPO" \
      --title "HireMe $version" \
      --notes-file "$DIST_DIR/release-notes.md" \
      --latest
  else
    note "Creating release $version"
    gh release create "$version" --repo "$REPO" \
      --target "$TARGET" \
      --title "HireMe $version" \
      --notes-file "$DIST_DIR/release-notes.md" \
      --latest \
      "${assets[@]}"
  fi

  note "Published $release_url"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      printf '### Published `%s`\n\n' "$version"
      printf -- '- Release: %s\n' "$release_url"
      printf -- '- Backend: `%s` (`%s`)\n' "$backend_version" "${backend_commit:0:7}"
      printf -- '- Frontend: `%s` (`%s`)\n' "$frontend_version" "${frontend_commit:0:7}"
    } >>"$GITHUB_STEP_SUMMARY"
  fi
else
  note "PUBLISH=0: skipped GitHub Release publishing."
  note "Package ready: $DIST_DIR/HireMe-${version}.tar.gz"
  note "Package ready: $DIST_DIR/HireMe-${version}.zip"
fi
