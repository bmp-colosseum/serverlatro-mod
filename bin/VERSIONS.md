# Bundled OpenSSL binaries (ws19d)

The mod loads these by absolute path from `bin/<platform>/` for the game-socket TLS client (`lib/tls.lua`).
Nothing here is a Balatro or Steamodded file; players install nothing beyond the mod zip.

| platform | file | OpenSSL | sha256 |
|----------|------|---------|--------|
| win-x64 | `win-x64/libcrypto-3-x64.dll` | 3.5.6 (7 Apr 2026) | `ef8dc7e412a064e8bdc9243f8b71dcece44d837794047a69f80b491df8ed25e6` |
| win-x64 | `win-x64/libssl-3-x64.dll` | 3.5.6 (7 Apr 2026) | `3f73db31036a78cc7f0749c199c8ca594c947ab991b9daed646d73729d1f5c4a` |
| any | `isrg-roots.pem` | n/a (ISRG Root X1 + X2) | `075f627bbaa472de5d6682c47b81dd018110d7a9acf3979f79b73876fb3b30e6` |
| macos | `macos/libcrypto.3.dylib`, `macos/libssl.3.dylib` | pending | pending (macOS: pending, arrives with the W0 Mac run output) |

## Provenance (win-x64)

- **Origin:** copied unmodified on 2026-10-19 from `D:/SteamLibrary/steamapps/common/Balatro/`, where the
  BalatroMultiplayerAPI beta installed them. They are the MSYS2 `mingw-w64-x86_64-openssl` build: both files are
  byte-identical (same sha256) to `/mingw64/bin/libcrypto-3-x64.dll` and `/mingw64/bin/libssl-3-x64.dll` of the MSYS2
  mingw64 environment on the dev machine, whose `openssl version` reports `OpenSSL 3.5.6 7 Apr 2026`.
- **Version evidence:** `OpenSSL_version(OPENSSL_VERSION)` = `OpenSSL 3.5.6 7 Apr 2026`; the PE version resource of both
  files says FileVersion 3.5.6, ProductVersion 3.5.6, company "The OpenSSL Project, https://www.openssl.org/";
  embedded build strings: `built on: Tue Apr 14 14:00:29 2026 UTC`, `platform: mingw64`, compiler `gcc -m64 ... -O3`.
- **Not Authenticode-signed** (the OpenSSL project does not sign these builds). Their only imports are system DLLs
  (ADVAPI32, CRYPT32, KERNEL32, USER32, WS2_32, msvcrt) plus libcrypto for libssl; no zlib or other third-party DLL is
  needed at load time.
- **Same series as BalatroMultiplayerAPI (3.5.6):** that mod loads its own libcrypto into the same process on a
  co-installed machine, and libssl's import binds by base name on Windows; keep this pinned to the same 3.x build
  until a co-installed run proves otherwise. `lib/tls.lua` logs `OpenSSL_version()` and the load path at startup.
- **Follow-up:** a reproducible from-source build (pinned tarball + recipe + hashes) replaces the copied binaries.
  Until then, update these files only together with this table and `verifyBridgePackage` (L4).

## Other files

- `LICENSE-OpenSSL.txt` - the OpenSSL 3.5.6 `LICENSE.txt` (Apache License 2.0), from
  https://raw.githubusercontent.com/openssl/openssl/openssl-3.5.6/LICENSE.txt
- `isrg-roots.pem` - ISRG Root X1 + X2 (Let's Encrypt trust anchors); the header lists source URLs and fingerprints.
  It is its own file so a CA change is a one-file mod release.
