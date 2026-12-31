# macOS TLS (nothing to put here)

The mod does not need any dylib in this folder. On macOS `lib/tls.lua` tries, in order:

1. `libcrypto.3.dylib` + `libssl.3.dylib` in this folder (only if a build ever ships them);
2. the system libcurl, `/usr/lib/libcurl.4.dylib` (Apple TLS, system trust store, certificate and host checks on) - the
   normal path on a Mac, nothing to install;
3. Homebrew `openssl@3` (`/opt/homebrew/opt/openssl@3/lib`, `/usr/local/opt/openssl@3/lib`) if it happens to be installed.

It never loads anything from `/usr/lib/libcrypto*` or `libssl*`: Apple's copies there are LibreSSL stubs that abort the
process. If no backend loads, the connect fails with `TLS: cannot load a TLS backend (tried: ...)` and the mod fails
closed (no plaintext fallback). The load log line `TLS: <backend>` says which one is in use.
