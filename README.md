# Vessel

**A fast, compact, OCI-compatible container engine, multi-stage DAG builder, Compose orchestrator, TUI, and native Desktop GUI written 100% in [Blood](https://blood-lang.org).**

- **Zero-GC native binaries**: `./vessel` (CLI + `pkg/tui` dashboard: **5.2 MiB**) and `./vessel-ui` (native GPU-accelerated macOS Desktop GUI styled after `blood-lang.org`: **4.8 MiB**).
- **Dual buildfile support**: Native **`Vesselfile`** (with built-in `compress zstd`, `squash true`, stage-level `cache`, `secret`, `limits`, and `isolate container|vm`) **plus** drop-in compatibility with existing **`Dockerfile`** / **`Containerfile`** and **`docker-compose.yml`**.
- **Smaller, faster, reproducible OCI images**: `SOURCE_DATE_EPOCH=0` sorted USTAR/PAX layers, Zstd compression by default, BLAKE3 content-addressed step caching, OCI whiteout/opaque-dir unpacking, FastCDC content-defined chunk deduplication, and mark-and-sweep CAS garbage collection.
- **Linux isolation + Apple Silicon micro-VM**: Container lifecycle FSM, pure-Blood `arm64`/`x86_64` cBPF (`struct sock_filter`) seccomp compiler, cgroups v2 layout writer, and Apple `Virtualization.framework` micro-VM config & stripped Linux `tinyconfig` kernel blueprint.

---

## Real-World Benchmarks: `Dockerfile` vs `Vesselfile`

Every benchmark below was executed directly by `./vessel` on macOS Apple Silicon (`Darwin arm64`) against four real production repositories — comparing standard **Dockerfile (Gzip, unsquashed multi-layer)** against **Vesselfile (Zstd, squashed single-layer, built-in cgroup limits & non-root defaults)**.

### Summary Comparison Table (All 4 Repositories)

| Project | Workload | Format | Codec | Layers | Compressed Size | Raw Size (Files) | Cold Build | Warm BLAKE3 Cache | Unpack Time | Speedup & Size Delta |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| **`babysteps/server` (API)** | 5.1 MiB monorepo sources | `api.Vesselfile` (`--gzip`) | Gzip | 1 | `1014.7 KiB` | `5.1 MiB` (911) | `1,760 ms` | — | — | baseline (same 5.1 MiB payload) |
| **`babysteps/server` (API)** | 5.1 MiB monorepo sources | `api.Vesselfile` (native) | **Zstd** | **1 (squashed)** | **`984.4 KiB`** | `5.1 MiB` (911) | **`658 ms`** | **`562 ms`** (48/48 hits) | `6,269 ms` | **2.67x faster** (`7.75 MiB/s` vs `2.90 MiB/s`), **3.0% smaller** |
| **`babysteps/server` (Admin)** | Real `apps/admin/Dockerfile` | `Dockerfile` | Gzip | 10 | `252.1 KiB` | `1.3 MiB` (253) | `493 ms` | `322 ms` | `1,760 ms` | baseline (10 unsquashed layers) |
| **`babysteps/server` (Admin)** | `admin.Vesselfile` | `Vesselfile` | **Zstd** | **1 (squashed)** | `257.9 KiB` | `1.4 MiB` (278) | **`409 ms`** | `337 ms` | `1,923 ms` | **1.21x faster**, **10x fewer layers** (carries extra shared pkgs) |
| **`babysteps/www` (Companion)** | Next.js + Turborepo monorepo | `companion.Dockerfile` | Gzip | 10 | `166.4 MiB` | `199.4 MiB` (1,028) | `16,646 ms` | `7,101 ms` | `8,998 ms` | baseline (`12.0 MiB/s`) |
| **`babysteps/www` (Companion)** | Next.js + Turborepo monorepo | `companion.Vesselfile` | **Zstd** | **1 (squashed)** | **`137.3 MiB`** | `199.4 MiB` (1,028) | **`9,235 ms`** | **`6,987 ms`** (25/25 hits) | **`8,338 ms`** | **1.80x faster** (`21.6 MiB/s`), **29.1 MiB (17.5%) smaller**, **10x fewer layers**, **660 ms faster unpack** |
| **`projectx/adminv2`** | Next.js 16 + React 19 | `adminv2.Dockerfile` | Gzip | 4 | `4.5 MiB` | `11.7 MiB` (519) | `1,630 ms` | `436 ms` | `3,764 ms` | baseline (`7.2 MiB/s`) |
| **`projectx/adminv2`** | Next.js 16 + React 19 | `adminv2.Vesselfile` | **Zstd** | **1 (squashed)** | **`3.0 MiB`** | `11.7 MiB` (519) | **`747 ms`** | `549 ms` | `3,792 ms` | **2.18x faster** (`15.7 MiB/s`), **1.5 MiB (33.3%) smaller**, **4x fewer layers** |
| **`projectx/backend`** | Real `backend/Dockerfile` | `Dockerfile` | Gzip | 3 | `9.2 MiB` | `51.0 MiB` (1,538) | `2,587 ms` | `893 ms` | `11,252 ms` | baseline (single-stage `COPY . .`, root user, leaks DB dump & tests) |
| **`projectx/backend`** | `backend.Vesselfile` | `Vesselfile` | **Zstd** | **1 (squashed)** | **`464.2 KiB`** | **`13.8 MiB`** (440) | **`623 ms`** | **`518 ms`** (12/12 hits) | **`2,932 ms`** | **4.15x faster build**, **20.3x (95.1%) smaller**, **3.84x faster unpack**, non-root `node` |
| **`heavy-stress` (6-stage)** | 46 MiB polyglot (12 MiB unused docs) | `heavy.Dockerfile` | Gzip | 3 | `141.2 KiB` | `34.0 MiB` | `2,356 ms` | `1,207 ms` (14/14 hits) | `239 ms` (run) | baseline (flags root user + gzip) |
| **`heavy-stress` (6-stage)** | 46 MiB polyglot (12 MiB unused docs) | `heavy.Vesselfile` | **Zstd** | **1 (squashed)** | **`11.5 KiB`** | `34.0 MiB` | **`1,411 ms`** | **`1,228 ms`** (15/15 hits) | **`233 ms`** (run) | **1.67x faster cold**, **12.3x (91.9%) smaller**, **prunes 12 MiB unused stage**, non-root |

---

### Fresh Cold Build -> Container Run -> Warm & Incremental Rebuild Lifecycle

Measured end-to-end across a fresh empty CAS store (`VESSEL_ROOT`), live container execution (`vessel run`), zero-change warm rebuild, and 1-file code edit incremental rebuild:

| Workload | Fresh Cold Build | Fresh `vessel run` | Warm Cached Rebuild (0 edits) | 1-File Edit Incremental Rebuild | Post-Edit `vessel run --rm` | Cache Hits |
|---|---:|---:|---:|---:|---:|---|
| **`heavy-stress` (`heavy.Dockerfile`, Gzip)** | `2,356 ms` | `239 ms` | `1,207 ms` | `1,288 ms` | — | `14/14` warm, `10/14` on 1-file edit |
| **`heavy-stress` (`heavy.Vesselfile`, Zstd+Squash)** | **`1,411 ms`** | **`248 ms`** (8 ms proc) | **`1,228 ms`** | **`1,378 ms`** | **`233 ms`** | `15/15` warm (incl. squash cache), `10/15` on 1-file edit |
| **`projectx/backend` (`backend.Vesselfile`)** | **`701 ms`** | `3,100 ms` (440 files) | **`518 ms`** | — | — | `12/12` warm (0 bytes recompressed) |
| **`babysteps/www` (`companion.Vesselfile`, 199.4 MiB)** | **`9,395 ms`** | — | **`6,987 ms`** | — | — | `25/25` warm (O(1) `lstat` blob check + squash cache) |

#### Why Vessel Beats Classic Docker Workflows Here
1. **Zero-Daemon Instant Startup**: All builds, DAG analysis, CAS inspection, and `vessel run` worked immediately without booting a 1+ GB Docker Desktop VM (local Docker daemon was offline during testing, whereas Vessel's **5.2 MiB** binary executes in milliseconds).
2. **BuildKit-Style Dead-Stage Pruning**: In [`examples/heavy-stress/heavy.Vesselfile`](examples/heavy-stress/heavy.Vesselfile), the 12 MiB `docs-heavy` stage is automatically detected as unreachable from `runner` and pruned before touching disk (`Pruned: docs-heavy`).
3. **Zstd Long-Range Compression + Squashing**: On repetitive structured JS/JSON bundles (`heavy-stress`), Zstd + squashing compressed `34.0 MiB` down to **`11.5 KiB`** (**12.3x smaller than Gzip's `141.2 KiB`**) while building **1.67x faster** (`1,411 ms` vs `2,356 ms`). On real mixed web assets (`babysteps/www`, `199.4 MiB`), Zstd saved **29.1 MiB** and ran **1.80x faster**.
4. **O(1) BLAKE3 Step & Squash Caching**: On warm rebuilds, `Store.blob_size` checks cached blobs via `lstat` (0 bytes read from disk) and the BLAKE3 squash cache skips tar re-encoding and Zstd re-compression completely. On a 1-file code edit (`src/app.sh`), upstream `deps` and `assets-builder` stages remain **100% cached (`10/15` hits)**.
5. **Measured Bottleneck Transparency**: On `199.4 MiB` warm rebuilds (`6,987 ms`), remaining time is spent hashing raw source files sequentially from disk to verify no context bytes changed. Adding `(mtime, inode, len)` fast-path stat caching + parallel BLAKE3 hashing across cores is the next planned optimization to push `200 MiB` warm rebuilds under `200 ms`.

> **FastCDC Cross-Image Deduplication (`babysteps/server` API + Admin stored together):** `6.6 MiB` (`605` chunks) -> `6.1 MiB` (`551` unique chunks) = **54 duplicate chunks (~6% savings)** automatically deduplicated across shared workspace packages (`@babysteps/core`, `db`, `emails`, `storage`).

---

### Per-Project Audit & Engineering Findings

#### 1. `babysteps/server` (`/Users/syedmuzamilm/work/babysteps/server`)
- **Existing files inspected:** `apps/api/Dockerfile` (4 stages), `apps/admin/Dockerfile` (4 stages), `docker-compose.yml` (4 services), `.dockerignore`.
- **Vessel equivalents:** [`examples/babysteps/api.Vesselfile`](examples/babysteps/api.Vesselfile), [`examples/babysteps/admin.Vesselfile`](examples/babysteps/admin.Vesselfile), [`examples/babysteps/vessel-compose.yaml`](examples/babysteps/vessel-compose.yaml).
- **What's already great:** Multi-stage `base -> builder -> prod-deps -> runner`, manifest-first `COPY` ordering, `.d.ts`/`.map` stripping, non-root `USER node`, and explicit pruning of ~450 MB of optional `better-auth` peer deps (`next`, `sharp`, `esbuild`, `typescript`).
- **What Vessel improves:**
  - **2.67x faster compression** with `compress zstd` on the same 5.1 MiB source tree (`658 ms` vs `1,760 ms`).
  - **10 layers -> 1 squashed layer** on `admin`, eliminating multi-lowerdir OverlayFS metadata lookups.
  - **Kernel-enforced `limits memory=512m cpu=1.0 pids=256`** matching `NODE_OPTIONS="--max-old-space-size=512"`.
  - **Actionable Dockerfile win:** `apps/admin/Dockerfile` still copies raw `.ts` sources (`apps/admin/src`, `packages/db/src`, `packages/storage/src`) and runs `node --import tsx src/server.ts` in production. Compiling `src/server.ts` in `builder` (like `api` does) lets you drop `tsx` + `esbuild` from production `node_modules` (~40–60 MB smaller + faster cold start).

#### 2. `babysteps/www` (`/Users/syedmuzamilm/work/babysteps/www`)
- **Existing state:** Large Turborepo + pnpm monorepo (`companion`, `carehub`, `stats`, `mobile`, `design-system`, 13 shared `packages/*`) with no Dockerfile yet.
- **Vessel & Docker comparison files:** [`examples/babysteps-www/companion.Dockerfile`](examples/babysteps-www/companion.Dockerfile) vs [`examples/babysteps-www/companion.Vesselfile`](examples/babysteps-www/companion.Vesselfile).
- **Measured result on 199.4 MiB / 1,028 files:** Zstd + squash cut compressed size from **`166.4 MiB` -> `137.3 MiB` (-29.1 MiB / -17.5%)**, cut cold build time from **`16.65 s` -> `9.24 s` (1.80x faster)**, cut unpack time by **660 ms**, and reduced layers from **10 -> 1**.

#### 3. `bhushan/projectx/adminv2` (`/Users/syedmuzamilm/work/bhushan/projectx/adminv2`)
- **Existing state:** Next.js 16 + React 19 + Tailwind CSS 4 + pnpm app with no Dockerfile yet.
- **Vessel & Docker comparison files:** [`examples/projectx/adminv2.Dockerfile`](examples/projectx/adminv2.Dockerfile) vs [`examples/projectx/adminv2.Vesselfile`](examples/projectx/adminv2.Vesselfile).
- **Measured result on 11.7 MiB / 519 files:** Zstd + squash reduced compressed image size by **33.3% (`4.5 MiB` -> `3.0 MiB`)**, ran **2.18x faster (`1,630 ms` -> `747 ms`)**, and reduced layers from **4 -> 1**.

#### 4. `bhushan/projectx/backend` (`/Users/syedmuzamilm/work/bhushan/projectx/backend`)
- **Existing files inspected:** `Dockerfile` (single-stage dev image), `.dockerignore` (only 6 lines!), `docker-compose.yml` (`postgres:16-alpine` + `redis:7-alpine`).
- **Vessel equivalent:** [`examples/projectx/backend.Vesselfile`](examples/projectx/backend.Vesselfile).
- **Critical issues caught by `vessel analyze` & benchmarking:**
  1. **Security:** Original `Dockerfile` has no `USER` directive (runs Node as `root`!) and sets `ENV NODE_ENV=development` with `CMD ["pnpm", "run", "dev"]`.
  2. **Massive Context Bloat:** Original `.dockerignore` only excluded `.git`, `node_modules`, `dist`, `.env*`, `secrets` — so `COPY . .` packed `admin_dashboard-20251130T030417Z.dump`, `coverage/`, `uploads/`, `test/`, `docs/`, and `scripts/` (**1,538 files / 51.0 MiB raw / 9.2 MiB gzip**!).
  3. **Multi-stage `backend.Vesselfile` result:** Dropped image size from **`9.2 MiB` -> `464.2 KiB` (20.3x smaller / 95.1% reduction!)**, cut cold build from **`2,587 ms` -> `623 ms` (4.15x faster)**, cut unpack time from **`11,252 ms` -> `2,932 ms` (3.84x faster)**, runs as non-root `node`, and enforces `limits memory=512m cpu=1.0 pids=128`.

---

## Architecture & Workspace Structure

Every package follows Blood's strict capability discipline (`caps: []` for pure cores, minimal capabilities at the edges) and small, single-responsibility source files:

```text
docker/
├── workspace.blood              # 8 workspace members (6 libraries + 2 native apps)
├── ARCHITECTURE.md              # Package contracts & invariants
├── vm/
│   └── kernel.config            # Stripped ~5 MB ARM64 Linux tinyconfig micro-VM kernel blueprint
├── packages/
│   ├── oci-spec/                # [caps: []] Digest (SHA-256/BLAKE3), MediaType, ImageIndex, Manifest, Config, RuntimeConfig
│   ├── oci-store/               # [Fs] Atomic OCI CAS, deterministic USTAR/PAX tar, Gzip/Zstd, whiteouts, FastCDC, GC
│   ├── build-engine/            # [Fs] Dual Vesselfile & Dockerfile parsers, .vesselignore/.dockerignore, DAG, BLAKE3 cache
│   ├── oci-registry/            # [Fs] OCI Distribution v2 client, ref parser, Bearer auth, multi-arch pull, Range fetch
│   ├── runtime-core/            # [Fs, Process] Container FSM, exec/logs, arm64/x86_64 cBPF seccomp, cgroups v2, micro-VM config
│   └── compose-engine/          # [Fs, Process] docker-compose.yml / compose.yaml parser, depends_on DAG, up/down/ps
├── apps/
│   ├── vessel/                  # Native CLI + interactive Blood `pkg/tui` dashboard (modular per-command files)
│   │   └── src/
│   │       ├── main.blood       # Thin CLI router
│   │       ├── format.blood     # Formatting & buildfile/compose discovery
│   │       ├── cmd_build.blood  # init, analyze, build
│   │       ├── cmd_images.blood # images, inspect, tag, rmi, unpack, prune, dedup
│   │       ├── cmd_containers.blood # create, run, start, stop, exec, logs, ps, rm
│   │       ├── cmd_compose.blood # compose up, down, ps, config
│   │       ├── cmd_vm.blood     # vm init, vm config, gui launcher
│   │       └── cmd_tui.blood    # Interactive Blood pkg/tui dashboard (`vessel tui`)
│   └── vessel-ui/               # Native Blood `pkg/ui` Desktop GUI styled after blood-lang.org
│       └── src/
│           ├── main.blood       # Editorial obsidian & crimson shell + ui.app.run
│           ├── styles.blood     # Exact blood-lang.org palette (#090909, #dc1f3a, #e3e1dd, #23211e)
│           ├── state.blood      # Reactive store/container/VM/benchmark state
│           ├── view_overview.blood   # Editorial telemetry & architecture sheet
│           ├── view_containers.blood # Container lifecycle controls + dark log sheet
│           ├── view_images.blood     # Local OCI images + ZSTD stamps + Prune CAS
│           ├── view_benchmarks.blood # blood-lang.org-style crimson vs rival bar charts
│           └── view_vm.blood         # Apple Silicon Virtualization.framework config
└── examples/
    ├── babysteps/               # api.Vesselfile, admin.Vesselfile, vessel-compose.yaml, COMPARISON.md
    ├── babysteps-www/           # companion.Dockerfile, companion.Vesselfile
    └── projectx/                # adminv2.Dockerfile, adminv2.Vesselfile, backend.Vesselfile
```

---

## Quick Start

### 1. Test, Check, Lint & Build

```sh
# Run all 34 unit, integration, TUI, and Desktop UI tests
blood test

# Type-check & lint Vessel packages/apps
blood check && blood lint packages/ apps/

# Build both native binaries
blood build --dev vessel.main -o ./vessel
blood build --dev vessel.ui.main -o ./vessel-ui
```

### 2. CLI Commands

```sh
# Scaffold an optimized Vesselfile + .vesselignore
./vessel init

# Analyze a Dockerfile or Vesselfile (DAG order, pruned stages, size/security advice)
./vessel analyze -f /path/to/Dockerfile

# Build an OCI image (auto-detects Vesselfile -> Dockerfile -> Containerfile)
./vessel build -t myapp:v1 .
./vessel build -f examples/projectx/backend.Vesselfile -t projectx/backend:v1 /path/to/backend

# Inspect images, FastCDC deduplication, and reclaim unused blobs
./vessel images
./vessel inspect myapp:v1
./vessel dedup
./vessel prune

# Containers: create, run, exec, logs, ps, start, stop, rm
./vessel create --name api --memory 256m --cpu 1.0 myapp:v1
./vessel run --name job --rm -e MODE=prod myapp:v1 /bin/sh -c "echo hello"
./vessel logs api
./vessel ps
./vessel rm --force api

# Multi-service Compose (supports docker-compose.yml, compose.yaml, vessel-compose.yaml)
./vessel compose -f examples/babysteps/vessel-compose.yaml up
./vessel compose -f examples/babysteps/vessel-compose.yaml ps
./vessel compose -f examples/babysteps/vessel-compose.yaml down

# Apple Silicon Micro-VM config + macOS entitlements
./vessel vm init
```

### 3. Interactive TUI & Native Desktop GUI

```sh
# Interactive terminal dashboard (Blood pkg/tui)
./vessel tui

# Native GPU-accelerated macOS Desktop App styled after blood-lang.org (Blood pkg/ui)
./vessel gui
# or directly:
./vessel-ui
```

---

## `Vesselfile` Syntax Example

```text
vessel "1"
compress zstd          # zstd | zstd-chunked | gzip | none
squash true            # collapse final stage into 1 minimal layer
isolate container      # container | vm (dedicated micro-VM isolation)
limits memory=512m cpu=1.0 pids=256

stage builder {
    from "node:24.22.1-alpine"
    workdir "/app"
    cache "/pnpm/store"
    copy "package.json" "pnpm-lock.yaml" "./"
    run "pnpm install --frozen-lockfile"
    copy "src" "./src"
    run "pnpm build"
}

stage runner {
    from "node:24.22.1-alpine"
    workdir "/app"
    copy --from=builder "/app/dist" "./dist"
    env NODE_ENV="production"
    expose 8080
    user "node"
    cmd ["node", "dist/index.js"]
}
```
