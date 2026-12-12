# crymble-ui locallib — vendored SFML / CSFML libraries

CrymbleUI's GUI backend is built on SFML 3.0.0 and CSFML 3.0.0-rc.3. Rather
than asking every consumer to install those system-wide, we vendor the
already-built static libs here, one subfolder per OS.

## Layout

```
sfml3/
├── include/                  shared C++ headers (same on every OS)
└── lib/
    ├── linux/                Linux .so + .a + cmake/ + pkgconfig/
    ├── linux-glibc2.35-static/  Linux static + PIC, built on glibc 2.35 (see below)
    └── win32/                Windows .lib + patch + README

csfml3/
├── include/                  shared C headers
└── lib/
    ├── linux/                Linux .so + pkgconfig/
    ├── linux-glibc2.35-static/  Linux static + PIC, built on glibc 2.35 (see below)
    └── win32/                Windows .lib
```

## Picking the right subfolder at build time

Two setup scripts wire this up:

- **Linux**:   `crymble-ui/setup.sh` (also `embrace-crystal/setup.sh`) sets
  `LD_LIBRARY_PATH` / `LIBRARY_PATH` / `PKG_CONFIG_PATH` to point at the
  `lib/linux/` subfolders.
- **Windows**: `embrace-crystal/setup.bat` sets `LIB` / `INCLUDE` to point
  at the `lib/win32/` subfolders.

Source the appropriate one before running `shards build` and the platform
linker will find the right libs automatically.

## ⚠️ Windows: patched sfml-graphics

`sfml3/lib/win32/sfml-graphics.lib` is **not** stock SFML 3.0.0 — it has an
out-of-tree patch that fixes a stochastic font glyph garbling bug on
Windows GL drivers. The patch source and a build/rebuild README live next
to the lib:

- `sfml3/lib/win32/sfml-graphics-windows-glsync.patch`
- `sfml3/lib/win32/README.md`

Full root-cause analysis: `crymble-ui/docs/WINDOWS_SFML_GL_SYNC_BUG.md`.

## Linux: the baseline static set (`lib/linux-glibc2.35-static/`)

Static, position-independent SFML (graphics, window, system) and CSFML built on Ubuntu 22.04 (glibc 2.35, GCC 11),
for a program that links crymbleui fully static and must run on glibc 2.35 or newer (the engine of crymbleui for
Rust). crymbleui itself does NOT use it: setup.sh puts only `lib/linux/` on its paths, and
`spec/locallib/static_baseline_set_spec.cr` holds that. Each directory holds three archives, a `SHA256SUMS` and a
README.md (`sfml3/lib/linux-glibc2.35-static/README.md`: provenance, hashes, the link order and the system
libraries a program then needs).

- Built by the recipe that `tools/build-static-sfml-linux.sh build` holds (inside an `ubuntu:22.04` container; it
  refuses elsewhere). The archives here were not produced by that script itself: their provenance is in the
  directory's README. Checked by `tools/build-static-sfml-linux.sh verify locallib/sfml3/lib/linux-glibc2.35-static
  locallib/csfml3/lib/linux-glibc2.35-static` (runs anywhere: hashes, object files only, no non-PIC relocation, no
  symbol newer than glibc 2.35 / GLIBCXX_3.4.30).
- `.github/workflows/static-set.yml` (started by hand) rebuilds the set with that script and compares it with the
  vendored archives (members and defined symbols equal; byte equality reported). **It has not run yet**: until it
  does, the archives are verified (above) but not yet shown to be what the script builds.
- The `libsfml-*-s.a` in `sfml3/lib/linux/` are another build (Ubuntu 24.04: glibc 2.38, GLIBCXX_3.4.32), linked by
  nothing in crymbleui (`-lsfml-graphics` finds the `.so`); only the cmake files beside them name them.

## Versions

- **SFML**:  3.0.0  (https://github.com/SFML/SFML/releases/tag/3.0.0)
- **CSFML**: 3.0.0-rc.3  (https://github.com/SFML/CSFML/releases/tag/3.0.0-rc.3)
