#!/usr/bin/env bash
# The baseline static SFML/CSFML set for Linux (locallib/{sfml3,csfml3}/lib/linux-glibc2.35-static/): static,
# position-independent SFML 3.0.0 and CSFML 3.0.0-rc.3, graphics, window and system only, built on Ubuntu 22.04
# (glibc 2.35, GCC 11), so that a program linking them needs nothing newer than glibc 2.35 / GLIBCXX_3.4.30.
# crymbleui itself links the shared set in lib/linux/ (setup.sh); this set is for a program that links crymbleui fully
# static (the engine of crymbleui for Rust). What the set is and how a program links it: its README.md.
#
# Usage:
#   tools/build-static-sfml-linux.sh build --out DIR [--work DIR] [--jobs N] [--install-deps] [--force]
#       Meant to run inside an ubuntu:22.04 container or on such a machine (.github/workflows/static-set.yml runs it
#       so). It checks the baseline FIRST - glibc 2.35, gcc 11 - and refuses anywhere else, before downloading
#       anything (exit 3), unless --force (the result is then not the baseline set, and BUILD-INFO.txt says so).
#       --install-deps installs the build packages with apt-get (as root, or through sudo); without it nothing is
#       installed and a missing tool stops the script. Then it downloads the SFML and CSFML tag tarballs from GitHub,
#       checks both against the SHA-256 pinned below, builds both, writes the six archives, SHA256SUMS (their SHA-256,
#       as sha256sum writes it) and BUILD-INFO.txt (sources, toolchain, cmake options) into DIR, and verifies DIR as
#       `verify` does. DIR must be missing or empty; sources, build trees and logs go to --work (default DIR.work).
#   tools/build-static-sfml-linux.sh verify DIR...
#       Verifies the archives found in the DIRs taken together (the vendored set lives in two:
#       locallib/sfml3/lib/linux-glibc2.35-static locallib/csfml3/lib/linux-glibc2.35-static): exactly the six, each an
#       ar archive of object files only, no non-PIC relocation, no undefined symbol that Ubuntu 22.04's runtime cannot
#       bind (glibc 2.35, GLIBCXX_3.4.30, CXXABI_1.3.13, GCC_12.0.0) and no __isoc23_* symbol, and each SHA256SUMS in a
#       DIR matches its files. Runs anywhere (it reads the archives; the versions are looked up in this system's libc,
#       libm, libstdc++ and libgcc_s, by the OLDEST version each symbol has there).
#   tools/build-static-sfml-linux.sh compare BUILT_DIR VENDORED_DIR...
#       Compares a built set with the vendored one, archive by archive: the member lists and the defined-symbol lists
#       (type and name) must be equal - that is the verdict; whether the bytes are equal too is printed as information
#       (two builds of the same sources may differ in bytes without differing in content).
#
# Needs: bash, coreutils, ar, nm, objdump, readelf (binutils), python3, sha256sum; for build also curl, tar, cmake,
# make, gcc/g++ and the -dev packages of --install-deps.
# Exit status: 0 done and every check passed, 1 a check or a step failed, 2 usage, 3 not the baseline (refused).
set -euo pipefail

# The sources: GitHub's tarballs of the tags (the same tree as the releases' source assets), pinned by SHA-256
SFML_REF=3.0.0
SFML_SHA256=37506fafbd618b1f8e153bbca8811e62203a70b32a1183279fb9612fd0501d2b
CSFML_REF=3.0.0-rc.3
CSFML_SHA256=3de2803549241da5b8cb91fdc55575b6e3427802470eabdef2b789147be761a1

BASE_GLIBC=2.35
BASE_GCC=11
ARCHIVES=(libsfml-graphics-s.a libsfml-window-s.a libsfml-system-s.a
  libcsfml-graphics-s.a libcsfml-window-s.a libcsfml-system-s.a)
# The build packages (Ubuntu 22.04 names)
APT_PACKAGES=(tar gzip findutils build-essential cmake pkg-config curl ca-certificates python3
  libx11-dev libxrandr-dev libxcursor-dev libxi-dev libudev-dev libfreetype-dev libgl-dev libgl1-mesa-dev)

die() { echo "build-static-sfml-linux: $*" >&2; exit 1; }
usage() { echo "build-static-sfml-linux: $* (usage: see the header of $0)" >&2; exit 2; }
need() {
  local t
  for t in "$@"; do command -v "$t" > /dev/null || die "needs '$t', which is not on PATH"; done
}

# ---- verify -----------------------------------------------------------------------------------------------------

# Which glibc / libstdc++ an archive needs at the least. An object file carries no symbol versions (a version is chosen
# when a program is linked), so every undefined symbol is looked up in this system's libc, libm, libstdc++ and
# libgcc_s, and is ABSENT ON THE BASELINE when its OLDEST version there is newer than Ubuntu 22.04's runtime defines:
# GLIBC_2.35, and from its libstdc++6 / libgcc-s1 (built from GCC 12 there, though its compiler is GCC 11)
# GLIBCXX_3.4.30, CXXABI_1.3.13, GCC_12.0.0. Versions compare padded with zeros (GCC_12 = GCC_12.0.0). __isoc23_*
# (glibc 2.38's C23 scanf/strtol family, which a newer compiler's headers select) is listed by name. Symbols these
# four libraries do not define (X11, freetype, the other archives) are counted, not judged.
# Last line `VERDICT: ...`; exit status 1 when an archive needs more than the baseline.
glibc_need() {
  python3 -I - "$@" << 'PY'
import collections, os, re, subprocess, sys

DIRS = ["/lib/x86_64-linux-gnu", "/usr/lib/x86_64-linux-gnu", "/lib64", "/usr/lib64"]
NAMES = ["libc.so.6", "libm.so.6", "libstdc++.so.6", "libgcc_s.so.1"]
BASE = {"GLIBC": (2, 35, 0), "GLIBCXX": (3, 4, 30), "CXXABI": (1, 3, 13), "GCC": (12, 0, 0)}

def key(t):
    return tuple(t) + (0,) * (4 - len(t))

def beyond(fam, t):
    return fam in BASE and key(t) > key(BASE[fam])

def parse(v):
    m = re.match(r"(GLIBC|GLIBCXX|CXXABI|GCC)_([0-9.]+)$", v)
    return (m.group(1), tuple(int(x) for x in m.group(2).split("."))) if m else None

def fmt(fam, t):
    return fam + "_" + ".".join(map(str, t))

for v, want in [("GLIBC_2.35", False), ("GLIBC_2.38", True), ("GCC_12", False), ("GCC_13.2.0", True),
                ("GLIBCXX_3.4.30", False), ("GLIBCXX_3.4.32", True), ("CXXABI_1.3.13", False), ("CXXABI_1.3.15", True)]:
    if beyond(*parse(v)) != want:
        sys.exit(f"glibc_need: self-check failed on {v}")

libs = []
for name in NAMES:
    path = next((os.path.join(d, name) for d in DIRS if os.path.exists(os.path.join(d, name))), None)
    if path is None:
        sys.exit(f"glibc_need: {name} not found under {DIRS}")
    libs.append(path)
print("looked up in:", " ".join(libs))

versions = collections.defaultdict(set)
for lib in libs:
    out = subprocess.run(["objdump", "-T", lib], capture_output=True, text=True, check=True).stdout
    for line in out.splitlines():
        f = line.split()
        if len(f) < 7 or f[3] == "*UND*":
            continue
        p = parse(f[-2].strip("()"))
        if p:
            versions[f[-1]].add(p)

failed = []
for archive in sys.argv[1:]:
    out = subprocess.run(["nm", "-u", archive], capture_output=True, text=True, check=True).stdout
    undefined = sorted({ln.split()[-1] for ln in out.splitlines() if ln.strip().startswith("U ")})
    late, unknown = [], 0
    for s in undefined:
        if s not in versions:
            unknown += 1
            continue
        oldest = {}
        for fam, t in versions[s]:
            oldest[fam] = min(oldest.get(fam, t), t, key=key)
        late += [f"{s}@{fmt(fam, t)}" for fam, t in oldest.items() if beyond(fam, t)]
    isoc23 = [s for s in undefined if s.startswith("__isoc23")]
    print(f"  {os.path.basename(archive)}: {len(undefined)} undefined ({unknown} not in these four libraries); "
          f"absent on the baseline: {' '.join(late) or 'none'}; __isoc23_*: {' '.join(isoc23) or 'none'}")
    if late or isoc23:
        failed.append(os.path.basename(archive))

if failed:
    print(f"VERDICT: NEEDS MORE THAN Ubuntu 22.04's glibc / libstdc++: {' '.join(failed)}")
    sys.exit(1)
print(f"VERDICT: all {len(sys.argv) - 1} fit glibc 2.35 / GLIBCXX_3.4.30 / CXXABI_1.3.13 / GCC_12.0.0, no __isoc23_*")
PY
}

# An absolute 32-bit relocation in code or data is what a non-PIC object has (the debug sections of PIC objects carry
# such relocations too: not counted)
nonpic_relocations() {
  LC_ALL=C readelf -r "$1" |
    awk '/^Relocation section/ { dbg = index($0, ".rela.debug") > 0 } !dbg && /R_X86_64_32S? / { n++ } END { print n + 0 }'
}

# Fills the associative array FOUND (archive name -> path) from the DIRs; refuses a name found twice
declare -A FOUND
collect() {
  local d a name
  for d in "$@"; do
    [ -d "$d" ] || die "no directory $d"
    for a in "$d"/*.a; do
      [ -e "$a" ] || continue
      name=$(basename "$a")
      [ -z "${FOUND[$name]:-}" ] || die "$name is in two of the directories: ${FOUND[$name]} and $a"
      FOUND[$name]=$a
    done
  done
}

verify() {
  [ $# -ge 1 ] || usage "verify needs at least one directory"
  need ar nm objdump readelf python3 sha256sum
  local d a name members others n bad=0
  collect "$@"
  echo "verify: the archives in $*"
  for d in "$@"; do
    if [ -f "$d/SHA256SUMS" ]; then
      if (cd "$d" && LC_ALL=C sha256sum --quiet --strict -c SHA256SUMS); then
        echo "  $d/SHA256SUMS: every file matches"
      else
        echo "  $d/SHA256SUMS: MISMATCH"; bad=1
      fi
    fi
  done
  for name in "${!FOUND[@]}"; do
    [[ " ${ARCHIVES[*]} " == *" $name "* ]] || { echo "  $name: not one of the six archives of the set"; bad=1; }
  done
  for name in "${ARCHIVES[@]}"; do
    a=${FOUND[$name]:-}
    [ -n "$a" ] || { echo "  $name: MISSING"; bad=1; continue; }
    members=$(ar t "$a") || { echo "  $name: not an ar archive"; bad=1; continue; }
    others=$(grep -v '\.o$' <<< "$members" || true)
    n=$(nonpic_relocations "$a")
    echo "  $name: $(stat -c %s "$a") bytes, $(grep -c . <<< "$members") members, non-PIC relocations: $n," \
      "sha256 $(sha256sum "$a" | cut -d' ' -f1)"
    [ -n "$members" ] && [ -z "$others" ] || { echo "  $name: members that are not object files: ${others:-none at all}"; bad=1; }
    [ "$n" = 0 ] || bad=1
  done
  local present=()
  for name in "${ARCHIVES[@]}"; do [ -z "${FOUND[$name]:-}" ] || present+=("${FOUND[$name]}"); done
  if [ ${#present[@]} -gt 0 ]; then glibc_need "${present[@]}" || bad=1; fi
  if [ "$bad" = 0 ]; then
    echo "VERIFY: PASS - the six archives, object files only, position-independent, within glibc $BASE_GLIBC"
  else
    echo "VERIFY: FAIL (see above)"
  fi
  return "$bad"
}

# ---- compare ----------------------------------------------------------------------------------------------------

defined_symbols() { nm -g --defined-only "$1" | awk 'NF == 3 { print $2, $3 }' | LC_ALL=C sort; }

compare() {
  [ $# -ge 2 ] || usage "compare needs the built directory and the vendored directories"
  need ar nm cmp
  local built=$1 name b v problems lines bytes bad=0 equal=0
  shift
  [ -d "$built" ] || die "no directory $built"
  collect "$@"
  echo "compare: $built against $*"
  for name in "${ARCHIVES[@]}"; do
    b=$built/$name v=${FOUND[$name]:-}
    [ -f "$b" ] || { echo "  $name: MISSING in the built set"; bad=1; continue; }
    [ -n "$v" ] || { echo "  $name: MISSING in the vendored set"; bad=1; continue; }
    problems=""
    lines=$(diff <(ar t "$b") <(ar t "$v") | grep -c '^[<>]' || true)
    [ "$lines" = 0 ] || problems="MEMBERS DIFFER ($lines lines of diff)"
    lines=$(diff <(defined_symbols "$b") <(defined_symbols "$v") | grep -c '^[<>]' || true)
    [ "$lines" = 0 ] || problems="${problems:+$problems, }DEFINED SYMBOLS DIFFER ($lines lines of diff)"
    [ -z "$problems" ] || bad=1
    if cmp -s "$b" "$v"; then bytes="bytes equal"; equal=$((equal + 1)); else bytes="bytes differ"; fi
    echo "  $name: ${problems:-members and defined symbols equal}; $bytes"
  done
  if [ "$bad" = 0 ]; then
    echo "COMPARE: PASS - members and defined symbols equal in all six archives; bytes equal in $equal of 6"
  else
    echo "COMPARE: FAIL (see above); bytes equal in $equal of 6"
  fi
  return "$bad"
}

# ---- build ------------------------------------------------------------------------------------------------------

as_root() { if [ "$(id -u)" = 0 ]; then "$@"; else need sudo; sudo "$@"; fi; }

build() {
  local out="" work="" jobs="" install=0 force=0
  while [ $# -gt 0 ]; do
    case $1 in
      --out) [ $# -ge 2 ] || usage "--out needs a directory"; out=$2; shift 2 ;;
      --work) [ $# -ge 2 ] || usage "--work needs a directory"; work=$2; shift 2 ;;
      --jobs) [ $# -ge 2 ] || usage "--jobs needs a number"; jobs=$2; shift 2 ;;
      --install-deps) install=1; shift ;;
      --force) force=1; shift ;;
      *) usage "unknown argument $1" ;;
    esac
  done
  [ -n "$out" ] || usage "build needs --out DIR"
  [ ! -e "$out" ] || [ -z "$(ls -A "$out")" ] || die "$out is not empty"
  work=${work:-$out.work}

  # The baseline, before anything is installed or downloaded: glibc first (the compiler may not be installed yet)
  local glibc gcc_major refused=""
  glibc=$(getconf GNU_LIBC_VERSION 2> /dev/null | awk '{ print $2 }' || true)
  [ "$glibc" = "$BASE_GLIBC" ] || refused="glibc is ${glibc:-unknown}, not $BASE_GLIBC"
  if [ -n "$refused" ] && [ "$force" = 0 ]; then
    echo "build-static-sfml-linux: REFUSED: this is not the baseline ($refused). The set must be built on Ubuntu" \
      "22.04 (glibc $BASE_GLIBC, gcc $BASE_GCC): a newer glibc makes archives that need it. Run it in an ubuntu:22.04" \
      "container, or pass --force to build anyway (not the baseline set). Nothing was downloaded." >&2
    exit 3
  fi
  if [ "$install" = 1 ]; then
    as_root env DEBIAN_FRONTEND=noninteractive apt-get update
    as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${APT_PACKAGES[@]}"
  fi
  need gcc g++ cmake make curl tar sha256sum ar nm objdump readelf python3
  gcc_major=$(gcc -dumpfullversion | cut -d. -f1)
  [ "$gcc_major" = "$BASE_GCC" ] || refused="${refused:+$refused; }gcc is $(gcc -dumpfullversion), not $BASE_GCC"
  if [ -n "$refused" ] && [ "$force" = 0 ]; then
    echo "build-static-sfml-linux: REFUSED: this is not the baseline ($refused); --force builds anyway." \
      "Nothing was downloaded." >&2
    exit 3
  fi
  [ -z "$refused" ] || echo "build-static-sfml-linux: --force: NOT the baseline ($refused)" >&2
  jobs=${jobs:-$(nproc)}

  mkdir -p "$out" "$work"
  out=$(cd "$out" && pwd) work=$(cd "$work" && pwd)
  local p=$work/prefix
  get() { # name repo ref expected-sha
    local f=$work/$1.tar.gz sha
    curl -fsSL --retry 3 -o "$f" "https://github.com/SFML/$2/archive/$3.tar.gz"
    sha=$(sha256sum "$f" | cut -d' ' -f1)
    echo "$1 $3: sha256 $sha" | tee -a "$work/sources.txt"
    [ "$sha" = "$4" ] || die "$1 $3: the tarball's SHA-256 is $sha, not the pinned $4"
    rm -rf "$work/src/$1"
    mkdir -p "$work/src/$1"
    tar -xzf "$f" -C "$work/src/$1" --strip-components=1
  }
  : > "$work/sources.txt"
  get sfml SFML "$SFML_REF" "$SFML_SHA256"
  get csfml CSFML "$CSFML_REF" "$CSFML_SHA256"

  # SFML as the shared set was configured (SFML_USE_SYSTEM_DEPS: freetype is the system's, linked by runtime name),
  # but static, position-independent (the archives end up in PIE programs), and graphics, window and system only
  cmake -S "$work/src/sfml" -B "$work/build/sfml" -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DSFML_USE_SYSTEM_DEPS=ON \
    -DSFML_BUILD_AUDIO=OFF -DSFML_BUILD_NETWORK=OFF -DSFML_BUILD_EXAMPLES=OFF -DSFML_BUILD_DOC=OFF \
    -DCMAKE_INSTALL_PREFIX="$p/sfml" -DCMAKE_INSTALL_LIBDIR=lib > "$work/sfml-configure.log" 2>&1 ||
    { tail -n 40 "$work/sfml-configure.log"; die "SFML: configure failed"; }
  cmake --build "$work/build/sfml" -j "$jobs" > "$work/sfml-build.log" 2>&1 ||
    { tail -n 80 "$work/sfml-build.log"; die "SFML: build failed"; }
  cmake --install "$work/build/sfml" > "$work/sfml-install.log" 2>&1 || die "SFML: install failed"

  # CSFML against that static SFML (no shared SFML exists, so a wrong choice fails the configure); whichever of the
  # two options its cmake reads - the other is only a warning
  cmake -S "$work/src/csfml" -B "$work/build/csfml" -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    -DCSFML_BUILD_AUDIO=OFF -DCSFML_BUILD_NETWORK=OFF -DCSFML_LINK_SFML_STATICALLY=ON -DSFML_STATIC_LIBRARIES=ON \
    -DCMAKE_PREFIX_PATH="$p/sfml" -DSFML_DIR="$p/sfml/lib/cmake/SFML" \
    -DCMAKE_INSTALL_PREFIX="$p/csfml" -DCMAKE_INSTALL_LIBDIR=lib > "$work/csfml-configure.log" 2>&1 ||
    { tail -n 40 "$work/csfml-configure.log"; die "CSFML: configure failed"; }
  cmake --build "$work/build/csfml" -j "$jobs" > "$work/csfml-build.log" 2>&1 ||
    { tail -n 80 "$work/csfml-build.log"; die "CSFML: build failed"; }
  cmake --install "$work/build/csfml" > "$work/csfml-install.log" 2>&1 || die "CSFML: install failed"

  local name
  for name in "${ARCHIVES[@]}"; do
    case $name in
      libsfml-*) cp "$p/sfml/lib/$name" "$out/" ;;
      *) cp "$p/csfml/lib/$name" "$out/" ;;
    esac
  done
  (cd "$out" && LC_ALL=C sha256sum "${ARCHIVES[@]}" > SHA256SUMS)
  {
    cat "$work/sources.txt"
    echo "$(ldd --version | head -n 1); gcc $(gcc -dumpfullversion); $(cmake --version | head -n 1)"
    echo "SFML cmake: BUILD_SHARED_LIBS=OFF PIC=ON SFML_USE_SYSTEM_DEPS=ON AUDIO=OFF NETWORK=OFF EXAMPLES=OFF DOC=OFF"
    echo "CSFML cmake: BUILD_SHARED_LIBS=OFF PIC=ON AUDIO=OFF NETWORK=OFF LINK_SFML_STATICALLY=ON"
    [ -z "$refused" ] || echo "FORCED: NOT the baseline ($refused)"
  } > "$out/BUILD-INFO.txt"
  echo "build: the set is in $out (logs in $work)"
  cat "$out/BUILD-INFO.txt"
  verify "$out"
}

[ $# -ge 1 ] || usage "a command: build, verify or compare"
cmd=$1
shift
case $cmd in
  build) build "$@" ;;
  verify) verify "$@" ;;
  compare) compare "$@" ;;
  -h | --help) sed -n '2,/^set -euo/p' "$0" | sed '$d' ;;
  *) usage "unknown command $cmd" ;;
esac
