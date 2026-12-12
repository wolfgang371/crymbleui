# The baseline static SFML/CSFML set for Linux (glibc 2.35)

Static, position-independent archives of **SFML 3.0.0** (this directory) and **CSFML 3.0.0-rc.3**
(`../../../csfml3/lib/linux-glibc2.35-static/`), the modules graphics, window and system only, built on
**Ubuntu 22.04** (glibc 2.35, GCC 11.4.0, CMake 3.22.1).

A program linking them needs nothing newer from the system than **glibc 2.35, GLIBCXX_3.4.30, CXXABI_1.3.13,
GCC_12.0.0**, and no `__isoc23_*` symbol: it runs on Ubuntu 22.04 and newer and on other distributions with glibc
2.35 or newer. The set is for a program that links crymbleui **fully static** (the engine of crymbleui for Rust).

crymbleui itself does not use it: its apps, specs and AppImage link the shared set in `../linux/`, and `setup.sh`
puts no path into this directory (`spec/locallib/static_baseline_set_spec.cr`). The `libsfml-*-s.a` in `../linux/`
are a different build (Ubuntu 24.04, glibc 2.38 and GLIBCXX_3.4.32): not this set.

## The archives

| file | bytes | SHA-256 |
|---|---|---|
| `libsfml-graphics-s.a` | 1,229,878 | `229a9a223867b2ef6dd16a529c2f17cb33c5da021ad1f34231a10e7617befb5e` |
| `libsfml-window-s.a` | 904,714 | `d36a7f596f9d588924c2a63040a0122af5625065b0da5b4f14bbb4274ba85b44` |
| `libsfml-system-s.a` | 113,718 | `7ea64bd5d8221742e8bc91601f5a337928b930b463e87c69d21bb176aed0a638` |

`SHA256SUMS` holds the same hashes (`sha256sum -c SHA256SUMS`); CSFML's three are in its directory.

## How it was built

By the recipe of `tools/build-static-sfml-linux.sh` (run there as `build`; the cmake options are in the script):

- Sources: the GitHub tarballs of the tags, `https://github.com/SFML/SFML/archive/3.0.0.tar.gz` (SHA-256
  `37506fafbd618b1f8e153bbca8811e62203a70b32a1183279fb9612fd0501d2b`) and
  `https://github.com/SFML/CSFML/archive/3.0.0-rc.3.tar.gz` (SHA-256
  `3de2803549241da5b8cb91fdc55575b6e3427802470eabdef2b789147be761a1`).
- SFML: `BUILD_SHARED_LIBS=OFF`, `CMAKE_POSITION_INDEPENDENT_CODE=ON`, `SFML_USE_SYSTEM_DEPS=ON` (freetype is the
  system's, linked by runtime name, not bundled), audio, network, examples and docs off.
- CSFML: static, position-independent, audio and network off, linked against that static SFML.

The six archives here come from a GitHub Actions run of that recipe in an `ubuntu:22.04` container (crymbleui for
Rust's `prebuilt-probe` workflow, run 48865636738, 2026-12-11, artefact `linux-static-set`; its `libpcre2-8.a` is not
part of this set). Checked when they were added (`tools/build-static-sfml-linux.sh verify` on both directories):
object files only, no non-PIC relocation, no undefined symbol the baseline cannot bind.

**Not yet proven reproducible**: `.github/workflows/static-set.yml` (started by hand) rebuilds the set with the
script and compares it with these archives - member lists and defined symbols must be equal, byte equality is
reported. It has not run yet.

## Linking a program against it

Order matters for GNU ld (lld accepts any): CSFML before SFML, each graphics, window, system; then the system
libraries, by runtime name so no `-dev` package is needed:

    libcsfml-graphics-s.a libcsfml-window-s.a libcsfml-system-s.a
    libsfml-graphics-s.a libsfml-window-s.a libsfml-system-s.a
    -l:libX11.so.6 -l:libXrandr.so.2 -l:libXcursor.so.1 -l:libXi.so.6 -l:libudev.so.1 -l:libfreetype.so.6
    -l:libstdc++.so.6

(plus the C library's own: `-lm`, libc). `libstdc++` must be named: a link driven by `gcc` (as rustc does) does not
add it. The link must happen on the baseline (glibc 2.35): linked on a newer system, symbols bind to that system's
newer versions.

## Licence

SFML and CSFML are under the zlib/libpng licence: `../../share/doc/SFML/license.md` and
`../../../csfml3/share/CSFML/license.md`.
