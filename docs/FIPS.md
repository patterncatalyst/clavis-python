# FIPS posture of this build

What the code and image do:

- `cryptography` and `cffi` are built from source (`--no-binary`) against the UBI 10 system OpenSSL and libffi. A manylinux `cryptography` wheel bundles its own OpenSSL, which is outside the CMVP-validated module boundary.
- Security hashing uses SHA-2 with `usedforsecurity=True`. Non-security hashing passes `usedforsecurity=False`. No MD5 or SHA-1 is used for security.
- The OTLP exporter uses HTTP (`requests`/`urllib3` over the system `ssl` module). The gRPC exporter is not installed because `grpcio` bundles BoringSSL.
- OpenSSL 3.5 offers the X25519MLKEM768 hybrid key exchange by default. The Java lane excludes it for JDK reasons; this lane has not changed the OpenSSL default groups.

What has been verified locally: the build compiles `cryptography` from source, links `/usr/lib64/libcrypto.so.3`, and `GET /crypto-selftest` reports the system OpenSSL version and library paths. TLS 1.3 is negotiated in `/tls-selftest`.

What has NOT been verified (needs a FIPS-enabled cluster; r03):

- That the OpenSSL FIPS provider is active at runtime (`/crypto-selftest` reports `openssl_fips_mode_observed`, which is `false` on a non-FIPS host).
- That non-approved algorithms (MD5, SHA-1 for signatures) are rejected.
- That the system OpenSSL on the running node is the validated build. Validation status depends on the exact RHEL OpenSSL module version.
