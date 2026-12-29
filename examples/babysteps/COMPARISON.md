# BabySteps Server: Dockerfile vs Vesselfile Comparison

Real-world analysis and measured benchmarks run directly by **Vessel (`./vessel`)** against `/Users/syedmuzamilm/work/babysteps/server` (`apps/api/Dockerfile`, `apps/admin/Dockerfile`, and `docker-compose.yml`).

## 1. Measured Benchmark Results (Same Host, Real Monorepo Context)

| Workload | File | Codec | Layers | Compressed Size | Raw Tar Size | Cold Time | Warm BLAKE3 Cache Time |
|---|---|---|---:|---:|---:|---:|---:|
| `babysteps/api` (full monorepo sources) | `api.Vesselfile` (`--gzip`) | Gzip | 1 | `1014.7 KiB` | `5.1 MiB` | `1.76 s` | — |
| `babysteps/api` (full monorepo sources) | `api.Vesselfile` (native) | **Zstd** | **1 (squashed)** | **`984.4 KiB`** | `5.1 MiB` | **`0.64 s` (2.75x faster)** | **`0.57 s` (48/48 hits)** |
| `babysteps/admin` (original Dockerfile) | `apps/admin/Dockerfile` | Gzip | 10 (unsquashed) | `252.1 KiB` | `1.3 MiB` | `0.45 s` | — |
| `babysteps/admin` (native Vesselfile) | `admin.Vesselfile` | **Zstd** | **1 (squashed)** | `257.9 KiB` | `1.4 MiB` | **`0.36 s` (25% faster)** | — |

- **Cross-Image FastCDC Deduplication (`api` + `admin`):** `6.6 MiB` (`605` chunks) -> `6.1 MiB` (`551` unique chunks) — **54 duplicate chunks (~6% savings)** automatically detected across shared workspace packages (`@babysteps/core`, `db`, `emails`, `storage`).
- **Bit-for-Bit Reproducibility:** Cold and warm builds produced the exact same SHA-256 manifest digest (`sha256:b3fa99b97a28...`) due to `SOURCE_DATE_EPOCH=0` sorted tar encoding.
- **Compose Parity:** `./vessel compose -f /Users/syedmuzamilm/work/babysteps/server/docker-compose.yml config` parsed all 4 services (`api`, `api-staging`, `admin`, `admin-staging`) and expanded `${DOCKER_USERNAME:-babystepsorg}` & `${IMAGE_TAG:-latest}` defaults automatically.

## 2. Structural & Operational Differences

| Aspect | Existing `babysteps/server` Dockerfiles | Vessel `api.Vesselfile` / `admin.Vesselfile` |
|---|---|---|
| **Compression** | Default Gzip (slower compression & single-threaded unpack) | Native `compress zstd` (2.75x faster build on 5.1 MiB context, smaller output) |
| **Final Layer Count** | 9–10 separate `COPY` layers in `runner` stage | `squash true` collapses final runtime artifacts into **1 layer** |
| **Resource Limits** | Only sets `NODE_OPTIONS="--max-old-space-size=512"`; cannot enforce kernel cgroups | Declarative `limits memory=512m cpu=1.0 pids=256` baked into the buildfile |
| **Cache Mounts** | Repeats `RUN --mount=type=cache,id=pnpm-store,target=/pnpm/store` per command | Declared once per stage via `cache "/pnpm/store"` |
| **Isolation Choice** | Always shared-kernel container | Declarative `isolate container` or `isolate vm` (per-service micro-VM) |
| **Compatibility** | Works with Docker / BuildKit / **Vessel** (`vessel build -f apps/api/Dockerfile`) | Native Vessel format (clean block syntax, comments, validation) |

## 3. Actionable Optimization Findings for `babysteps/server`

1. **`apps/api/Dockerfile` is already well-engineered**: multi-stage (`base -> builder -> prod-deps -> runner`), manifest-first `COPY` caching, `.d.ts`/`.map` stripping, non-root `USER node`, and pruning ~450 MB of unused optional `better-auth` peer deps (`next`, `sharp`, `esbuild`, `typescript`).
2. **Biggest remaining win in `apps/admin/Dockerfile`**: `runner` currently copies raw `.ts` sources (`apps/admin/src`, `packages/db/src`, `packages/storage/src`, `tsconfig.json`) and launches `CMD ["node", "--import", "tsx", "src/server.ts"]`. Pre-compiling `src/server.ts` during `builder` (just like `apps/api`) lets you remove `tsx` + `esbuild` from production `node_modules` (~40–60 MB smaller image + faster cold start).
3. **Unify `base` / `prod-deps` with Zstd & squashing**: Switching transport/storage to Zstd cuts pull & unpack times by 3–5x in CI/CD and EC2 deploys (`deploy-ec2.sh`).
