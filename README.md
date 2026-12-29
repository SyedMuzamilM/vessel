# Vessel

**A stupidly fast, compact OCI container engine, DAG builder, Compose orchestrator, terminal UI, and native desktop app — built 100% in [Blood](https://blood-lang.org).**

Vessel replaces Docker's multi-hop daemon stack (`docker -> dockerd -> containerd -> shim -> runc`) and gigabyte Electron desktop app with two tiny, zero-GC native binaries:

- **`vessel` (`5.2 MiB`)** — CLI, OCI CAS store, multi-stage DAG builder, Compose engine, and interactive `pkg/tui` dashboard.
- **`vessel-ui` (`4.8 MiB`)** — Native GPU-accelerated desktop app (`pkg/ui`), styled in the `blood-lang.org` obsidian & crimson editorial aesthetic.

---

## Why Vessel?

| Capability | Classic Docker | Vessel |
|---|---|---|
| **Runtime Footprint** | Root daemon + `containerd` + `shim` + `runc` (~150–300 MiB RAM + ~1.5 GB Desktop app) | Single zero-GC Blood binary (**5.2 MiB** CLI+TUI, **4.8 MiB** native GPU GUI) |
| **Zero-Daemon Builds** | Requires running VM / root daemon (`docker.sock`) | Works instantly offline with zero daemon startup |
| **Build Files** | `Dockerfile` only | Native **`Vesselfile`** + drop-in **`Dockerfile` / `Containerfile`** compatibility |
| **Layer Compression** | Gzip by default (slower, larger) | **Zstd** by default + deterministic `SOURCE_DATE_EPOCH=0` tar encoding |
| **Layer Squashing** | Experimental / external tools | Built-in `squash true` + BLAKE3 squash cache (10+ layers -> **1 layer**) |
| **Dead-Stage Elimination** | Legacy builds execute unused stages | DAG planner prunes unreachable stages before touching disk |
| **Resource & Isolation Specs** | External CLI flags / Compose only | Baked directly into `Vesselfile` (`limits memory=256m cpu=1.0 pids=128`, `isolate container\|vm`) |
| **Storage Deduplication** | Layer-level SHA-256 only | OCI CAS + **FastCDC** content-defined chunking analytics + mark-and-sweep GC |
| **Security Primitives** | Default `root` unless hardened | Pure-Blood `arm64`/`x86_64` cBPF seccomp compiler, cgroups v2 writer, static buildfile advisor |

---

## Side-by-Side: `Dockerfile` vs `Vesselfile`

Vessel builds **both** natively (`vessel build` auto-detects `Vesselfile`, then `Dockerfile`, then `Containerfile`).

<table>
<tr>
<th>Dockerfile (Gzip, multi-layer)</th>
<th>Vesselfile (Zstd, squashed, cgroup limits)</th>
</tr>
<tr>
<td>

```dockerfile
FROM node:22-alpine AS builder
WORKDIR /app
COPY package.json ./
COPY src ./src
RUN echo "building app"

FROM node:22-alpine AS runner
WORKDIR /app
ENV NODE_ENV=production
ENV PORT=8080
COPY --from=builder /app/package.json ./package.json
COPY --from=builder /app/src ./src
EXPOSE 8080
USER node
CMD ["node", "src/server.js"]
```

</td>
<td>

```hcl
vessel "1"
compress zstd
squash true
isolate container
limits memory=256m cpu=1.0 pids=128

stage builder {
    from "node:22-alpine"
    workdir "/app"
    cache "/pnpm/store"
    copy "package.json" "./"
    copy "src" "./src"
    run "echo building app"
}

stage runner {
    from "node:22-alpine"
    workdir "/app"
    env NODE_ENV="production"
    env PORT="8080"
    copy --from=builder "/app/package.json" "./package.json"
    copy --from=builder "/app/src" "./src"
    expose 8080
    user "node"
    cmd ["node", "src/server.js"]
}
```

</td>
</tr>
</table>

---

## Measured Performance Benchmarks

All benchmarks were executed on macOS Apple Silicon (`Darwin arm64`) across real TypeScript/Node/Next.js codebases and a 6-stage polyglot stress workload, measuring **fresh cold build**, **container execution (`vessel run`)**, **warm BLAKE3-cached rebuild**, **1-file incremental edit rebuild**, and **layer unpack speed**.

### Build Speed & Image Size (`Dockerfile` Gzip vs `Vesselfile` Zstd + Squash)

| Workload | Format | Codec | Layers | Compressed Size | Raw Payload (Files) | Fresh Cold Build | Warm BLAKE3 Cache | Unpack / Run | Result |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| **Express / PG Backend** | Single-stage `Dockerfile` | Gzip | 3 | `9.2 MiB` | `51.0 MiB` (1,538) | `2,587 ms` | `893 ms` | `11,252 ms` (unpack) | baseline (root user, packs tests/dumps) |
| **Express / PG Backend** | Multi-stage `Vesselfile` | **Zstd** | **1** | **`464.2 KiB`** | **`13.8 MiB`** (440) | **`623 ms`** | **`518 ms`** (12/12 hits) | **`2,932 ms`** (unpack) | **4.15x faster**, **20.3x (95.1%) smaller**, **3.84x faster unpack** |
| **TypeScript Monorepo API** | `Dockerfile`-style Gzip | Gzip | 1 | `1,014.7 KiB` | `5.1 MiB` (911) | `1,760 ms` | — | — | baseline (identical 5.1 MiB payload) |
| **TypeScript Monorepo API** | Native `Vesselfile` | **Zstd** | **1** | **`984.4 KiB`** | `5.1 MiB` (911) | **`658 ms`** | **`562 ms`** (48/48 hits) | — | **2.67x faster** (`7.8 MiB/s` vs `2.9 MiB/s`) |
| **Next.js 16 Frontend** | Multi-stage `Dockerfile` | Gzip | 4 | `4.5 MiB` | `11.7 MiB` (519) | `1,630 ms` | `436 ms` | `3,764 ms` (unpack) | baseline (`7.2 MiB/s`) |
| **Next.js 16 Frontend** | Multi-stage `Vesselfile` | **Zstd** | **1** | **`3.0 MiB`** | `11.7 MiB` (519) | **`747 ms`** | `549 ms` | `3,792 ms` (unpack) | **2.18x faster** (`15.7 MiB/s`), **33.3% smaller**, **4x fewer layers** |
| **Turborepo Web Monorepo** | Multi-stage `Dockerfile` | Gzip | 10 | `166.4 MiB` | `199.4 MiB` (1,028) | `16,646 ms` | `7,101 ms` | `8,998 ms` (unpack) | baseline (`12.0 MiB/s`) |
| **Turborepo Web Monorepo** | Multi-stage `Vesselfile` | **Zstd** | **1** | **`137.3 MiB`** | `199.4 MiB` (1,028) | **`9,235 ms`** | **`6,987 ms`** (25/25 hits) | **`8,338 ms`** (unpack) | **1.80x faster** (`21.6 MiB/s`), **29.1 MiB (17.5%) smaller**, **10x fewer layers** |
| **6-Stage Polyglot Stress** | `Dockerfile` (46 MiB ctx) | Gzip | 3 | `141.2 KiB` | `34.0 MiB` (12 MiB pruned) | `2,356 ms` | `1,207 ms` (14/14 hits) | `239 ms` (`vessel run`) | baseline (flags root user + gzip) |
| **6-Stage Polyglot Stress** | `Vesselfile` (46 MiB ctx) | **Zstd** | **1** | **`11.5 KiB`** | `34.0 MiB` (12 MiB pruned) | **`1,411 ms`** | **`1,228 ms`** (15/15 hits) | **`233 ms`** (`vessel run`) | **1.67x faster**, **12.3x (91.9%) smaller**, **prunes unused `docs` stage** |

### Lifecycle Speed (Fresh Cold -> Run -> Warm -> 1-File Edit -> Run v2)

On the 6-stage `46 MiB` polyglot stress suite (`Vesselfile`, Zstd + squashed):
- **Fresh cold build**: `1,411 ms` (pruned 12 MiB unused `docs` stage automatically)
- **Fresh `vessel run`**: `248 ms` total (`8 ms` guest command execution + log capture)
- **Warm cached rebuild (0 changes)**: `1,228 ms` (**15/15 BLAKE3 hits**, O(1) `lstat` blob verification + squash cache — 0 bytes recompressed)
- **1-file code edit rebuild**: `1,378 ms` (**10/15 BLAKE3 hits** — upstream vendor & asset stages stay 100% cached)
- **Post-edit `vessel run --rm`**: `233 ms` (executes updated `v2` code and cleans up bundle automatically)

---

## Included Examples (`examples/`)

Every example directory is self-contained and includes **both a `Dockerfile` and a matching `Vesselfile`** so you can compare them directly:

| Directory | Stack | Highlights | Try It |
|---|---|---|---|
| [`examples/node-api`](examples/node-api) | Node.js REST API | Multi-stage `builder -> runner`, Zstd + squash (`436 B` -> `356 B`, `2 -> 1` layer), `limits memory=256m` | `./vessel build -t node-api:v1 examples/node-api` |
| [`examples/nextjs-web`](examples/nextjs-web) | Next.js Web App | 3-stage `base -> builder -> runner`, Zstd + squash (`585 B` -> `444 B`, `3 -> 1` layer), non-root `65532:65532` | `./vessel build -t nextjs:v1 examples/nextjs-web` |
| [`examples/static-binary`](examples/static-binary) | `FROM scratch` Binary | Ultra-minimal rootfs + `isolate vm` (Micro-VM isolation) + tight `64m` / `0.5 CPU` / `32 pids` caps | `./vessel build -t static:v1 examples/static-binary` |
| [`examples/polyglot-compose`](examples/polyglot-compose) | Multi-Service Stack | 4-stage DAG with unused `docs` stage (auto-pruned) + `compose.yaml` (`api` + `worker` with `depends_on`) | `./vessel compose -f examples/polyglot-compose/compose.yaml up` |

Compare any example's `Dockerfile` vs `Vesselfile` directly:
```sh
./vessel analyze -f examples/polyglot-compose/Dockerfile
./vessel analyze -f examples/polyglot-compose/Vesselfile
./vessel build -f examples/node-api/Dockerfile -t node-api:docker examples/node-api
./vessel build -f examples/node-api/Vesselfile -t node-api:vessel examples/node-api
./vessel images
```

---

## Quick Start

### Build & Test (Requires Blood `0.0.19+`)

```sh
# Run all 34 tests (OCI spec, CAS/whiteouts/GC, build DAG, registry, runtime FSM/seccomp, Compose, TUI, Desktop UI)
blood test

# Type-check & lint all packages and apps
blood check && blood lint packages/ apps/

# Compile native binaries
blood build --dev vessel.main -o ./vessel
blood build --dev vessel.ui.main -o ./vessel-ui
```

### Everyday CLI Usage

```sh
# Scaffold an optimized Vesselfile (or --dockerfile) + .vesselignore
./vessel init

# Build & inspect images
./vessel build -t myapp:v1 .
./vessel images
./vessel inspect myapp:v1
./vessel tag myapp:v1 myapp:latest
./vessel unpack myapp:v1 ./out-rootfs

# FastCDC deduplication report & mark-and-sweep GC
./vessel dedup
./vessel prune

# Containers: create, run, exec, logs, ps, start, stop, rm
./vessel create --name web --memory 256m --cpu 1.0 myapp:v1
./vessel run --name job --rm -e MODE=prod myapp:v1 /bin/sh -c "echo ready"
./vessel logs web
./vessel ps
./vessel stop web && ./vessel rm web

# Multi-service Compose (supports docker-compose.yml, compose.yaml, vessel-compose.yaml)
./vessel compose -f examples/polyglot-compose/compose.yaml up
./vessel compose -f examples/polyglot-compose/compose.yaml ps
./vessel compose -f examples/polyglot-compose/compose.yaml down

# Apple Silicon Virtualization.framework micro-VM config & entitlements
./vessel vm init
```

### Interactive TUI & Native Desktop GUI

```sh
# Interactive retained-frame terminal dashboard (Blood pkg/tui)
./vessel tui

# Native GPU-accelerated Desktop App styled after blood-lang.org (Blood pkg/ui)
./vessel gui
# or launch directly:
./vessel-ui
```

---

## Workspace Architecture

```text
docker/
├── workspace.blood                 # 8 workspace members (6 pure/focused libraries + 2 native apps)
├── ARCHITECTURE.md                 # Package contracts & invariants
├── vm/
│   └── kernel.config               # Stripped ~5 MB ARM64 Linux tinyconfig micro-VM kernel blueprint
├── packages/
│   ├── oci-spec/                   # [caps: []] SHA-256/BLAKE3 Digest, MediaType, ImageIndex, Manifest, Config, RuntimeConfig
│   ├── oci-store/                  # [Fs] Atomic OCI CAS, deterministic USTAR/PAX tar, Gzip/Zstd, whiteouts, FastCDC, GC
│   ├── build-engine/               # [Fs] Vesselfile & Dockerfile parsers, ignore rules, DAG planner, BLAKE3 & squash cache
│   ├── oci-registry/               # [Fs] OCI Distribution v2 client, ref parser, Bearer auth, multi-arch pull, Range fetch
│   ├── runtime-core/               # [Fs, Process] Container FSM, exec/logs, arm64/x86_64 cBPF seccomp, cgroups v2, micro-VM config
│   └── compose-engine/             # [Fs, Process] Compose parser, depends_on DAG, compose up/down/ps orchestrator
├── apps/
│   ├── vessel/                     # Modular CLI + interactive Blood `pkg/tui` dashboard
│   │   └── src/                    # main, format, cmd_build, cmd_images, cmd_containers, cmd_compose, cmd_vm, cmd_tui
│   └── vessel-ui/                  # Native Blood `pkg/ui` Desktop GUI (`blood-lang.org` obsidian & crimson aesthetic)
│       └── src/                    # main, styles, state, view_overview, view_containers, view_images, view_benchmarks, view_vm
└── examples/
    ├── node-api/                   # Dockerfile + Vesselfile + runnable Node.js API
    ├── nextjs-web/                 # Dockerfile + Vesselfile + Next.js web app
    ├── static-binary/              # Dockerfile + Vesselfile (FROM scratch + Micro-VM isolation)
    └── polyglot-compose/           # Dockerfile + Vesselfile (dead-stage pruning) + compose.yaml
```

See [ARCHITECTURE.md](ARCHITECTURE.md) for package contracts and invariants.
