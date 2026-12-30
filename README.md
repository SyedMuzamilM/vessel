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

### Head-to-Head Comparison: Vessel vs Kiri (`kiri` / `kiri-forge`) vs Classic Docker

[Kiri](https://github.com/libracoder/kiri) (and its standalone Rust builder [Kiri Forge `kfg`](https://github.com/libracoder/kiri-forge)) is one of the fastest modern Docker Desktop / OrbStack alternatives. Here is an honest architectural & measured comparison on Apple Silicon (`Darwin arm64`):

| Capability | Classic Docker | Kiri (`v0.3.4` + Forge `v0.1.6`) | Vessel (`v0.2.0`) |
|---|---|---|---|
| **Implementation** | Go (`dockerd` + `containerd` + `shim` + `runc`) + Electron GUI | Rust (`kiri` daemon + `kiri-init` + `kiri-forge` `5.9 MiB` + native GUI) | **100% Blood** zero-GC LLVM `-O3` (`vessel` **`2.3 MiB`**, `vessel-ui` **`2.2 MiB`**) |
| **Build Model** | BuildKit daemon / container | Daemonless `kfg` (`Dockerfile`) + BuildKit fallback | Daemonless **`Vesselfile`** + drop-in **`Dockerfile` / `Containerfile`** |
| **Layer Compression & Squashing** | Gzip multi-layer | Gzip / OCI standard layers | **Zstd by default** + deterministic `SOURCE_DATE_EPOCH=0` + **built-in `squash true`** |
| **Incremental Build Cache** | BuildKit graph cache | Per-file step cache (`kfg`) | Dual **O(1) `lstat` `BSTAT`** (whole-build) + **per-step `SSTAT`** + **lazy `StageFile`s** (zero dead blobs for non-final stages) |
| **Unpack & Fast Start** | Extract per container | Pre-unpacked layers + `clone3` (`~2.55 ms` warm start in VM) | Zero-copy `scan_tar_spans` streaming unpack (`open_mode_os`) + **`rootfs-cache`** (**`3.2–3.6 ms`** warm `vessel run --rm`) |
| **Storage Analytics & Portability** | `docker system df` / `save` / `load` | `kfg du` / `prune` / `-o type=oci` / `--push` | `vessel du` / `prune` / `dedup` (FastCDC) / `save` / `load` / `-o type=oci\|local` / `history` |
| **Live Linux VM & Docker Socket** | Docker Desktop VM + `docker.sock` | Full Docker API 1.48, CRI v1, live `hvf`/`vz` 10 MiB Linux VM, `*.kiri.local`, `kiri share` | Generates Apple `Virtualization.framework` config/entitlements, cgroups v2 & arm64/x86_64 cBPF seccomp; host rootfs execution on macOS (*live VM boot & `docker.sock` on roadmap*) |

### Measured Head-to-Head Benchmarks: Vessel vs Kiri Forge (`v0.1.6`)

Measured on macOS Apple Silicon (`Darwin arm64`, median of 3–5 runs, standalone mode, identical 3-stage `FROM scratch` projects with an unreachable `docs` stage):

| Workload | Metric | Kiri Forge `v0.1.6` (`kfg`) | Vessel (`Dockerfile`) | Vessel (`Vesselfile` Zstd+Squash) | Vessel vs Kiri Forge |
|---|---|---:|---:|---:|---:|
| **Small** (`51 files`, ~0.8 MiB) | Cold Build | `208.1 ms` | `17.7 ms` | **`12.7 ms`** | **16.3x faster** |
| | Warm Null Rebuild | `138.4 ms` | `2.8 ms` | **`2.5 ms`** | **55.4x faster** |
| | 1-File Incremental Edit | `159.6 ms` | `6.2 ms` | **`5.8 ms`** | **27.6x faster** |
| | `vessel run --rm` (warm rootfs) | — | — | **`3.5 ms`** | Sub-4ms launch |
| **Medium** (`501 files`, ~8.2 MiB) | Cold Build | `277.2 ms` | `58.7 ms` | **`25.9 ms`** | **10.7x faster** |
| | Warm Null Rebuild | `148.5 ms` | `3.6 ms` | **`3.5 ms`** | **42.4x faster** |
| | 1-File Incremental Edit | `176.1 ms` | **`20.7 ms`** | `21.4 ms` | **8.5x faster** |
| | `vessel run --rm` (warm rootfs) | — | — | **`3.2 ms`** | Sub-4ms launch |
| **Large** (`2,001 files`, ~39 MiB) | Cold Build | `693.1 ms` | `219.5 ms` | **`82.4 ms`** | **8.4x faster** |
| | Warm Null Rebuild | `159.0 ms` | **`6.6 ms`** | `7.0 ms` | **24.3x faster** |
| | 1-File Incremental Edit | `220.1 ms` | **`60.6 ms`** | `85.2 ms` | **3.6x faster** |
| | `vessel run --rm` (warm rootfs) | — | — | **`3.6 ms`** | **50x faster** vs re-unpacking |

> **Honest scope note:** These head-to-head numbers benchmark local OCI `COPY`/`ADD`, multi-stage DAG pruning, compression, caching, and unpack/launch speed (`FROM scratch` without remote registry pulls or Linux `RUN` commands). Kiri additionally ships a full Docker Engine API 1.48 daemon, live Linux `hvf`/`vz` VM for `RUN` steps, and Kubernetes CRI v1.

### Real-World Codebase Benchmarks (LLVM `-O3` Release)

Measured on macOS Apple Silicon (`Darwin arm64`) via `./vessel bench` — combining exact-capacity bulk-`memcpy` tar encoding, direct non-`fsync` rootfs unpacking, O(1) `lstat` stat-indexed BLAKE3 caching, and LLVM `-O3` Zstd compression:

| Workload | Format | Layers | Compressed / Raw (Files) | Fresh Cold Build | Warm Stat-Cached Rebuild | Direct Unpack | Speedup Highlights |
|---|---|---:|---|---:|---:|---:|---|
| **Turborepo Web Monorepo** | `Vesselfile` (Zstd + Squash) | **1** (vs 10) | **`137.3 MiB`** / `199.4 MiB` (1,028) | **`2.19 s`** (`91 MiB/s`) | **`7.4 ms`** (25 hits) | **`693 ms`** (`288 MiB/s`) | **7.6x faster cold**, **1,061x faster warm** (vs `7.85 s`), **13x faster unpack**, **29.1 MiB smaller** |
| **Express / PG Backend** | `Vesselfile` (Zstd + Squash) | **1** (vs 3) | **`464.2 KiB`** / `13.8 MiB` (440) | **`167.8 ms`** | **`3.0 ms`** (12 hits) | **`37.8 ms`** | **15.4x faster cold**, **298x faster warm & unpack**, **20.3x smaller** (vs `9.2 MiB` Gzip) |
| **Next.js 16 Frontend** | `Vesselfile` (Zstd + Squash) | **1** (vs 4) | **`3.0 MiB`** / `11.7 MiB` (519) | **`233.9 ms`** | **`6.2 ms`** (13 hits) | **`57.2 ms`** | **7.0x faster cold**, **89x faster warm**, **66x faster unpack**, **33.3% smaller** |
| **TypeScript Monorepo API** | `Vesselfile` (Zstd + Squash) | **1** (vs 10) | **`984.4 KiB`** / `5.1 MiB` (911) | **`221.0 ms`** | **`14.8 ms`** (20 hits) | **`76.3 ms`** | **8.0x faster cold**, **38x faster warm**, **82x faster unpack** (vs `6.27 s`) |
| **`examples/polyglot-compose`** | `Vesselfile` (Zstd + Squash) | **1** (`docs` pruned) | **`230 B`** / `3.0 KiB` (2) | **`2.9 ms`** | **`731 us`** (3 hits) | **`727 us`** | **Sub-millisecond** warm rebuild & unpack |

### Engineering Optimizations Behind the Speedup
1. **Dual-Tier Stat-Indexed BLAKE3 Cache (`BSTAT` + Per-Step `SSTAT`, `stat_cache.blood`)**: Warm null rebuilds validate `(path, size, mtime_ns, inode, mode, symlink, local base digest, build args)` via `lstat()` without reading source bytes or rewriting unchanged `refs.json` (**`2.5–7.0 ms`**, **24x–55x faster than Kiri Forge**); 1-file incremental edits hit per-step `SSTAT` on every unchanged `COPY` / `COPY --from` layer with zero reads.
2. **Lazy `StageFile`s & Zero-Waste Multi-Stage Execution (`builder.blood`)**: Non-final stages (`builder`/`deps`) and squashed final stages keep lazy host-file references instead of tarring, compressing, and writing dead intermediate CAS blobs — eliminating 2x–4x redundant compression and keeping the store free of orphaned blobs.
3. **Index-Sorted Zero-Clone Tar Encoder & Zero-Copy Streaming Unpack (`tar.blood`, `layer.blood`)**: `encode_tar` sorts an index array without cloning file payloads; `apply_layer_to_dir` scans tar headers in-place (`scan_tar_spans`) and writes slices directly via `open_mode_os` (preserving `+x` POSIX permissions, symlinks, and hardlinks) with zero intermediate allocations.
4. **Pre-Unpacked `rootfs-cache` & Ephemeral `run --rm` Fast Path (`cas.blood`, `exec.blood`)**: Unpacks each image manifest once into `<root>/rootfs-cache/<digest>/` and reuses it directly for `vessel run --rm` with O_APPEND logging and rootfs-aware path resolution — cutting container launches on 2,001-file images from `183 ms` to **`3.6 ms`**.
5. **O(1) `Store.gc()` + Precomputed FastCDC Gear Table (`cas.blood`, `chunker.blood`)**: Uses `lstat` during mark-and-sweep GC (never reading dead blobs into RAM), prunes stale rootfs caches, and compiles to tiny **`2.3 MiB` / `2.2 MiB`** LLVM `-O3` binaries.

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
# Run all 37 tests (OCI spec, CAS/whiteouts/save-load/GC, build DAG/ADD/build-args, registry, runtime FSM/seccomp, Compose, TUI, Desktop UI)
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

# Build & inspect images (supports --build-arg, --label, --platform, multiple -t, -o type=oci|local, --iidfile, -q)
./vessel build -t myapp:v1 -t myapp:latest --build-arg ENV=prod --label tier=api .
./vessel images
./vessel inspect myapp:v1
./vessel history myapp:v1
./vessel save -o myapp.oci.tar myapp:v1
./vessel load -i myapp.oci.tar -t myapp:imported
./vessel du
./vessel tag myapp:v1 myapp:stable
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
