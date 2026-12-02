# QuickJS

Unmodified interpreter sources from Fabrice Bellard's QuickJS 2026-06-04 release.
Source: https://bellard.org/quickjs/quickjs-2026-06-04.tar.xz
SHA-256: b376e839b322978313d929fd20663b11ba58b75df5a46c126dd19ea2fa70ad2a
License: MIT, retained in LICENSE and upstream source headers.

Only the interpreter, Unicode/regexp support and utility files are compiled.
The CLI, quickjs-libc, filesystem, process, network and module-loading helpers
are deliberately excluded. `UPicQuickJS.c` and `include/UPicQuickJS.h` are uPic's
adapter, using public memory, stack and interrupt-handler APIs. This is an
in-process resource-limited interpreter, not an OS process security boundary.
Review and update this pinned dependency as interpreter security fixes ship.
