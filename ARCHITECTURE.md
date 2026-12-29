# Vessel Architecture

Vessel is a fast, compact, OCI-compatible container engine, build system, and micro-VM supervisor written in Blood.

## Design Goals

1. **Pure Blood core (`caps: []`):** OCI specs, digest verification, tar/compression codecs, FastCDC chunking, `Vesselfile`/`Dockerfile` parsers, build DAG scheduling, and state machines stay pure and deterministic.
2. **Testability by construction:** Storage (`vessel.store`) uses `std.sys.Fs` (tested in memory via `std.sys.MemFs`). Registry calls (`vessel.registry`) use `http.Client` (tested via `http.Client.Stub`). State transitions are checked exhaustively with deterministic tests.
3. **Dual build-file support:**
   - Native **`Vesselfile`** (declarative blocks with first-class `compress zstd`, `squash`, `cache`, `secret`, `limits`, `isolate`).
   - Full **`Dockerfile` / `Containerfile`** compatibility (`FROM ... AS`, `RUN`, `COPY --from=`, `ADD`, `ENV`, `ARG`, `WORKDIR`, `EXPOSE`, `USER`, `VOLUME`, `LABEL`, `ENTRYPOINT`, `CMD`, `HEALTHCHECK`, `STOPSIGNAL`, `SHELL`, `.dockerignore` / `.vesselignore`).
4. **Smaller & faster than classic Docker:**
   - Single native binary (zero GC, zero 4-hop daemon chain).
   - Default Zstd compression + deterministic reproducible layers (`SOURCE_DATE_EPOCH=0`).
   - FastCDC content-defined chunking for cross-image deduplication & size analytics.
   - Isolated OS edges: `packages/linux-runtime` (Linux namespaces, OverlayFS, cgroups v2, seccomp) and `packages/vm-darwin` (Apple Silicon `Virtualization.framework` micro-VM booting a stripped ~5 MB Linux kernel + static Blood `vessel-init` PID 1).

## Workspace Layout

```text
docker/
├── workspace.blood
├── ARCHITECTURE.md
├── README.md
├── packages/
│   ├── oci-spec/        # [caps: []] Digest, MediaType, ImageIndex, ImageManifest, ImageConfig, RuntimeConfig
│   ├── oci-store/       # [Fs] CAS blob store, USTAR/PAX tar + gzip/zstd, whiteouts, FastCDC chunker, GC
│   ├── build-engine/    # [caps: []] Vesselfile & Dockerfile parsers, .vesselignore/.dockerignore, DAG + BLAKE3 cache
│   ├── oci-registry/    # [Net/Fs] OCI Distribution v2 client, Bearer auth, multi-arch resolution
│   ├── linux-runtime/   # [Linux FFI] Namespaces, OverlayFS, pivot_root, cgroups v2, seccomp-BPF
│   └── vm-darwin/       # [macOS FFI] Apple Virtualization.framework micro-VM config & launcher
├── apps/
│   ├── vessel/          # Main CLI (build, pull, images, inspect, layers, unpack, prune, run, vm, init)
│   └── vessel-init/     # Minimal static Linux PID 1 supervisor for inside the micro-VM
└── vm/
    └── kernel.config    # Minimal Linux tinyconfig + VirtIO + OverlayFS + cgroups v2 kernel blueprint
```

## Engineering Invariants

- Explicit `pub` on exported items/fields and `priv` on hidden items/fields.
- Zero `unsafe` in `.blood`; FFI is strictly confined to OS-edge packages (`linux-runtime`, `vm-darwin`).
- Every milestone passes `blood test`, `blood check`, and `blood lint` before committing.
