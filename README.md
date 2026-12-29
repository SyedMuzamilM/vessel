# Vessel

**A stupidly fast, compact OCI container engine, DAG builder, Compose orchestrator, terminal UI, and native desktop app — built 100% in [Blood](https://blood-lang.org).**

Vessel replaces Docker's multi-hop daemon stack (`docker -> dockerd -> containerd -> shim -> runc`) and gigabyte Electron desktop app with two tiny, zero-GC native binaries:

- **`vessel` (`2.2 MiB` release)** — CLI, OCI CAS store, multi-stage DAG builder, Compose engine, built-in `vessel bench`, and interactive `pkg/tui` dashboard.
- **`vessel-ui` (`2.1 MiB` release)** — Native GPU-accelerated desktop app (`pkg/ui`), styled in the `blood-lang.org` obsidian & crimson editorial aesthetic.

---

## Why Vessel?

| Capability | Classic Docker | Vessel |
|---|---|---|
| **Runtime Footprint** | Root daemon + `containerd` + `shim` + `runc` (~150–300 MiB RAM + ~1.5 GB Desktop app) | Single zero-GC LLVM `-O3` Blood binary (**2.2 MiB** CLI+TUI, **2.1 MiB** native GPU GUI) |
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

### Build Speed, Warm Cache & Unpack Performance (LLVM `-O3` Release)

Measured on macOS Apple Silicon (`Darwin arm64`) via `./vessel bench` — combining exact-capacity bulk-`memcpy` tar encoding, direct non-`fsync` rootfs unpacking, O(1) `lstat` stat-indexed BLAKE3 caching, and LLVM `-O3` Zstd compression:

| Workload | Format | Layers | Compressed / Raw (Files) | Fresh Cold Build | Warm Stat-Cached Rebuild | Direct Unpack | Speedup Highlights |
|---|---|---:|---|---:|---:|---:|---|
| **Turborepo Web Monorepo** | `Vesselfile` (Zstd + Squash) | **1** (vs 10) | **`137.3 MiB`** / `199.4 MiB` (1,028) | **`2.19 s`** (`91 MiB/s`) | **`7.4 ms`** (25 hits) | **`693 ms`** (`288 MiB/s`) | **7.6x faster cold**, **1,061x faster warm** (vs `7.85 s`), **13x faster unpack**, **29.1 MiB smaller** |
| **Express / PG Backend** | `Vesselfile` (Zstd + Squash) | **1** (vs 3) | **`464.2 KiB`** / `13.8 MiB` (440) | **`167.8 ms`** | **`3.0 ms`** (12 hits) | **`37.8 ms`** | **15.4x faster cold**, **298x faster warm & unpack**, **20.3x smaller** (vs `9.2 MiB` Gzip) |
| **Next.js 16 Frontend** | `Vesselfile` (Zstd + Squash) | **1** (vs 4) | **`3.0 MiB`** / `11.7 MiB` (519) | **`233.9 ms`** | **`6.2 ms`** (13 hits) | **`57.2 ms`** | **7.0x faster cold**, **89x faster warm**, **66x faster unpack**, **33.3% smaller** |
| **TypeScript Monorepo API** | `Vesselfile` (Zstd + Squash) | **1** (vs 10) | **`984.4 KiB`** / `5.1 MiB` (911) | **`221.0 ms`** | **`14.8 ms`** (20 hits) | **`76.3 ms`** | **8.0x faster cold**, **38x faster warm**, **82x faster unpack** (vs `6.27 s`) |
| **`examples/polyglot-compose`** | `Vesselfile` (Zstd + Squash) | **1** (`docs` pruned) | **`230 B`** / `3.0 KiB` (2) | **`2.9 ms`** | **`731 us`** (3 hits) | **`727 us`** | **Sub-millisecond** warm rebuild & unpack |

### Engineering Optimizations Behind the Speedup
1. **O(1) Stat-Indexed BLAKE3 Build Cache (`stat_cache.blood`)**: Warm rebuilds hash `(path, size, mtime_ns, inode)` via `lstat()` without reading source bytes from disk — dropping a `199.4 MiB` monorepo rebuild from **`7,853 ms` -> `7.4 ms` (1,061x faster)**.
2. **Direct Non-`fsync` Streaming Unpack + Dir Cache (`layer.blood`)**: Replaces per-file atomic `fsync` with direct `O_WRONLY|O_CREAT|O_TRUNC` writes and deduplicated parent directory creation — dropping 911-file unpacks from **`6,269 ms` -> `76.3 ms` (82x faster)** and 440-file unpacks from **`11,252 ms` -> `37.8 ms` (298x faster)**.
3. **Exact-Capacity Bulk-`memcpy` Tar Codec (`tar.blood`)**: Pre-computes exact archive size upfront, reuses a single 512-byte header scratch buffer, and uses bulk `push_bytes` instead of per-byte loops.
4. **Batched In-Memory `CacheTable` + O(1) `Store.blob_size`**: Loads `cache.json` once per build, verifies cached CAS blobs via `lstat` (zero disk reads), and flushes once on exit.
5. **Precomputed 256-Entry FastCDC Gear Table (`chunker.blood`) + LLVM `-O3` Release Builds**: Eliminates per-byte hash math and shrinks binaries to **`2.2 MiB` / `2.1 MiB`**.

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

# Compile LLVM -O3 release binaries (~2.2 MiB each)
blood build vessel.main -o ./vessel
blood build vessel.ui.main -o ./vessel-ui

# Benchmark any project in one command (cold build, warm stat cache & unpack)
./vessel bench examples/node-api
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
