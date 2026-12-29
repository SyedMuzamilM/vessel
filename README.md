# Vessel

A fast, compact, OCI-compatible container engine, build DAG, and micro-VM runtime built in **Blood**.

## Features

- **OCI Standard Compatible**: Full OCI Image Spec, Image Index (multi-arch), Image Manifest, Runtime Spec (`config.json`), and Content-Addressable Store (`blobs/sha256/...`).
- **Dual Buildfile Support**:
  - **`Vesselfile`**: Clean native syntax with built-in Zstd compression, layer squashing, cache mounts, build secrets, cgroup limits, and isolation modes (`container` vs `vm`).
  - **`Dockerfile` / `Containerfile`**: Drop-in compatibility with existing projects, including multi-stage builds (`FROM ... AS`, `COPY --from=`) and `.dockerignore`.
- **Smaller Images & Smarter Deduplication**: Deterministic reproducible tar layers (`SOURCE_DATE_EPOCH=0`), Zstd compression, FastCDC content-defined chunking analytics, whiteout layer unpacking, and mark-and-sweep garbage collection.
- **Native Linux Runtime + macOS Micro-VM Architecture**: Direct Linux namespace/cgroup v2/OverlayFS/seccomp runtime plus Apple `Virtualization.framework` micro-VM support.

## Quick Start

```sh
# Run all tests
blood test

# Type-check & lint workspace
blood check && blood lint

# Build the vessel CLI
blood build vessel.main -o ./vessel
./vessel --help
```

See [ARCHITECTURE.md](ARCHITECTURE.md) for the full design and package map.
