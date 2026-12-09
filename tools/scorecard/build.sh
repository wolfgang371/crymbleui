#!/usr/bin/env bash
# THE SCORECARD'S BUILD (tools/scorecard.sh builds every arm through it; spec/tools/scorecard_build_path_spec.cr
# holds it): tools/scorecard/build.sh MAIN OUT [FLAGS...] - run in the repo root, MAIN a path relative to it.
# One compiler process: exec'd, so the caller's background job IS the compiler (it can be waited for and stopped).
#
# NO PATH OF THE CHECKOUT REACHES THE BINARY. The compiler writes each source file's path into it - a checked cast's
# failure message names file:line:col, the debug info every file - and expands every path it is given: a relative
# main file by the working directory, CRYSTAL_PATH's relative `lib` by getcwd (the real path). A checkout at another
# path then built other bytes, and the instruction count followed them (a worktree read 13 cpu.instructions OVER /
# UNDER at the same commit, -23 K .. +714 K). So every source is named through /proc/self/cwd, which the compiler -
# run in the repo root - opens as its own working directory: the main file, the relative requires it inherits, and
# the library directory; the stdlib stays the compiler's own ($ORIGIN, its default). The same bytes from any checkout.
# The compiler names its cache directory by the main file's path, now the same in every checkout: the caller names
# the main file by its checkout (tools/scorecard.sh), so two checkouts never share one.
set -u
main="$1" out="$2"; shift 2
CRYSTAL_PATH='/proc/self/cwd/lib:$ORIGIN/../share/crystal/src' exec crystal build --release "$@" "/proc/self/cwd/$main" -o "$out"
