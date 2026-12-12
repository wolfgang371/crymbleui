# The baseline static SFML/CSFML set for Linux (glibc 2.35): CSFML

Static, position-independent archives of **CSFML 3.0.0-rc.3** (graphics, window, system), built on Ubuntu 22.04
(glibc 2.35, GCC 11.4.0) against the static SFML 3.0.0 in `../../../sfml3/lib/linux-glibc2.35-static/`. What the set
is, how it was built, how a program links it (CSFML before SFML) and what is still unproven: that directory's
README.md. crymbleui itself does not use this directory (it links the shared set in `../linux/`).

| file | bytes | SHA-256 |
|---|---|---|
| `libcsfml-graphics-s.a` | 350,788 | `7440d716b86915f46e8afbc5d6f4acc60baeb7bf95f75d85f98f7e7df0062d8f` |
| `libcsfml-window-s.a` | 81,706 | `21851c95bf784efd2d02fa17eae1498a1a40fe5f9e26e48595565d7d5dc40221` |
| `libcsfml-system-s.a` | 10,342 | `d31e73d4598f21526854ffc048b4fb24ffdc6e7f303c6dad8f06749d065621ba` |

`SHA256SUMS` holds the same hashes. Licence: zlib/libpng, `../../share/CSFML/license.md`.
