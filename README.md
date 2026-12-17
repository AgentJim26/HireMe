# HireMe Releases

This repository builds and publishes combined **HireMe!** releases from the two
application repositories:

- [HireMe-Backend](https://github.com/HireMeOrganisation/HireMe-Backend) — .NET 10 Web API
- [HireMe-Frontend](https://github.com/HireMeOrganisation/HireMe-Frontend) — React + Vite web app

It contains no application source. The release workflow checks out both
repositories, builds them, packages the outputs together, and publishes a
GitHub Release.

## Versioning

The combined package version is:

```text
<backend version>-<frontend version>
```

| Part     | Source of truth                                       | Format          |
| -------- | ----------------------------------------------------- | --------------- |
| Backend  | `<AssemblyVersion>` in `HireMe-Backend/HireMe.csproj` | `W.X.Y.Z`       |
| Frontend | `version` in `HireMe-Frontend/package.json`           | `A.B.C`         |
| Combined | derived by this repository                            | `W.X.Y.Z-A.B.C` |

For example, backend `1.0.0.0` and frontend `1.0.0` produce package version
`1.0.0.0-1.0.0`. That exact version is used for the release tag, release title
(`HireMe 1.0.0.0-1.0.0`), package directory and archive names.

## Triggering a release

The workflow in [`.github/workflows/release.yml`](.github/workflows/release.yml)
runs:

- on pushes to `master` (including the first commit), and
- manually from **Actions → Release → Run workflow**.

Manual runs accept:

- `backend_ref` — HireMe-Backend branch, tag or commit (default `master`)
- `frontend_ref` — HireMe-Frontend branch, tag or commit (default `master`)
- `overwrite_existing` — rebuild and replace the assets if a release with the
  same version already exists (default off)

If a release with the derived version already exists, the workflow exits
successfully without building, unless `overwrite_existing` is enabled.

Version bumps happen in the component repositories, so after changing the
backend `AssemblyVersion` or frontend `package.json` version, run the workflow
manually (or push a commit to this repository's `master` branch).

The workflow requests `contents: write` for `GITHUB_TOKEN` so it can create the
tag and release. If the repository or organization restricts workflow token
permissions, set **Settings → Actions → General → Workflow permissions** to
allow read and write permissions.

## Release package

Each release is tagged with the combined version and has these assets:

- `HireMe-<version>.tar.gz`
- `HireMe-<version>.zip`
- `SHA256SUMS`

Both archives contain the same directory:

```text
HireMe-<version>/
├── README.md          # package overview and runtime requirements
├── VERSION            # combined version
├── manifest.json      # component versions, refs and commit SHAs
├── LICENSE            # AGPL-3.0-only
├── backend/           # `dotnet publish -c Release` output
├── frontend/          # Vite production build (`dist/`)
└── licenses/          # component licensing policies and third-party notices
```

Deployment prerequisites (such as the .NET 10 runtime, PostgreSQL, production
settings and Playwright Chromium) are described in the backend README and in
the package's `README.md`.

## Building locally

Requirements: .NET 10 SDK, Node.js 22+, npm, `zip`, `tar` and a SHA-256 utility
(`sha256sum` or `shasum`).

```bash
git clone https://github.com/HireMeOrganisation/HireMe-Backend .build/backend
git clone https://github.com/HireMeOrganisation/HireMe-Frontend .build/frontend
PUBLISH=0 ./scripts/release.sh
```

This writes `dist/HireMe-<version>.tar.gz`, `dist/HireMe-<version>.zip` and
`dist/SHA256SUMS` without touching GitHub. To publish locally instead, set
`PUBLISH=1` and provide `GH_TOKEN` (or `GITHUB_TOKEN`); GitHub Actions does
this automatically.

[`scripts/release.sh`](scripts/release.sh) accepts these optional environment
variables: `BACKEND_SRC`, `FRONTEND_SRC`, `BACKEND_REF`, `FRONTEND_REF`,
`BACKEND_COMMIT`, `FRONTEND_COMMIT`, `DIST_DIR`, `PUBLISH`, `OVERWRITE`, `REPO`
and `TARGET`.

## License

HireMe! is licensed under the **GNU Affero General Public License v3.0 only**
(`AGPL-3.0-only`); see [LICENSE](LICENSE). The backend and frontend are under
the same license, and their third-party notices and licensing policies are
included in each release package under `licenses/`.
