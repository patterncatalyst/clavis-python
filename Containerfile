# clavis-python: UBI-only, FIPS-oriented, air-gap-ready multi-stage build.
#
# Base images are referenced BY DIGEST (docs/SURVEY.md holds tag -> digest).
# HIGH SIDE (AIRGAP=1): hermetic. Base images resolve through a registries.conf
# mirror entry for registry.access.redhat.com (digest refs are unchanged).
# Every other input (RPMs, wheels and sdists, Rust crates) is read from
# airgap/ in the build context, filled from a verified transfer bundle (see
# transfer/), and the build runs with --network=none. LOCAL builds may run online.
#
# Build (local, online):   podman build -f Containerfile -t clavis-python:dev .
# Build (high side):       see shipwright/, transfer/ and scripts/build-airgap.sh
#
# Why --no-binary for cryptography and cffi:
#   manylinux wheels of `cryptography` bundle their OWN statically linked
#   OpenSSL. That copy is not the RHEL OpenSSL module that carries the CMVP
#   (FIPS 140-3) validation, so crypto done through it sits OUTSIDE the
#   validated boundary: a FIPS finding even if the host is in FIPS mode.
#   Building from the sdist links libcrypto/libssl from the UBI OpenSSL RPM
#   (openssl-devel here, openssl-libs at runtime). cffi is built from source
#   against the system libffi for the same reason (no bundled native copies).
#   The runtime check is GET /crypto-selftest (libcrypto path + version).

# ── Stage 1: build (needs a compiler and Rust; never shipped) ───────────────
FROM registry.access.redhat.com/ubi10/ubi@sha256:ed981255cbea5a1bab30f599846805f28e16c15eb56a8c3d780978cf2fa0c552 AS build

# AIRGAP=1 resolves every input from airgap/ in the build context, bind
# mounted and never copied into a layer: rpms/, wheels/ (UV_FIND_LINKS) and
# vendor/ (Rust crates). AIRGAP=0 uses the public repos and index (LOCAL
# only); UV_DEFAULT_INDEX may name another index for that mode.
ARG AIRGAP=0
ARG UV_DEFAULT_INDEX=
ARG UV_FIND_LINKS=/airgap/wheels

USER 0
WORKDIR /app
# Build inputs live in build-inputs/ in the repo (the bare name build/ is
# gitignored for build output, so committing inputs there would silently drop
# them on a fresh clone). They are staged to ./build/ inside the image.
COPY build-inputs/ ./build/

# Build-stage RPMs, listed once in build-rpms.txt. AIRGAP=1 installs the
# closure carried in the bundle with no repo enabled, and checks every RPM
# against the Red Hat release key that ships in the base image.
RUN --mount=type=bind,source=airgap,target=/airgap \
    set -eu; \
    if [ "$AIRGAP" = 1 ]; then \
        rpm --import /etc/pki/rpm-gpg/RPM-GPG-KEY-redhat-release; \
        dnf install -y --disablerepo='*' --setopt=install_weak_deps=False \
            --setopt=localpkg_gpgcheck=1 /airgap/rpms/*.rpm; \
    else \
        dnf install -y --setopt=install_weak_deps=False $(grep -v '^#' build/build-rpms.txt); \
    fi; \
    dnf clean all

# Bootstrap uv from a hash-pinned requirement (no unhashed tool installs).
ENV UV_LINK_MODE=copy UV_NO_CACHE=1 UV_PYTHON=/usr/bin/python3.14 \
    UV_PYTHON_DOWNLOADS=never
RUN --mount=type=bind,source=airgap,target=/airgap \
    python3.14 -m venv /opt/uv && \
    if [ "$AIRGAP" = 1 ]; then \
        /opt/uv/bin/python -m pip install --no-index --find-links "$UV_FIND_LINKS" \
            --require-hashes -r build/uv-bootstrap.txt; \
    else \
        ${UV_DEFAULT_INDEX:+PIP_INDEX_URL=$UV_DEFAULT_INDEX} \
        /opt/uv/bin/python -m pip install --require-hashes -r build/uv-bootstrap.txt; \
    fi

COPY pyproject.toml uv.lock README.md ./
COPY src ./src

# Air-gap cargo config: cryptography's Rust crates come from airgap/vendor, and
# cargo checks each one against the sdist's Cargo.lock checksums.
RUN if [ "$AIRGAP" = 1 ]; then \
        mkdir -p "$HOME/.cargo" && cp build/cargo-config.airgap.toml "$HOME/.cargo/config.toml"; \
    fi

# uv.lock -> hashed requirements. Every line carries --hash; --require-hashes
# makes uv refuse anything unhashed or mismatched.
RUN /opt/uv/bin/uv export --frozen --no-dev --no-emit-project --format requirements-txt \
        -o requirements.txt

RUN /opt/uv/bin/uv venv /app/.venv --python /usr/bin/python3.14

# AIRGAP=1 -> `--no-index --find-links /airgap/wheels`; else public index.
# (shell variable, expanded in the RUN steps below)
ENV VENV_PY=/app/.venv/bin/python
# 1) build tools (hashed), 2) cffi from source, 3) the full hashed set (cffi is
#    already installed), cryptography from source against system OpenSSL, 4) the app itself, 5) drop the build tools.
RUN --mount=type=bind,source=airgap,target=/airgap \
    set -eu; \
    if [ "$AIRGAP" = 1 ]; then \
        FLAGS="--no-index --find-links $UV_FIND_LINKS"; \
    else \
        FLAGS="${UV_DEFAULT_INDEX:+--default-index $UV_DEFAULT_INDEX}"; \
    fi; \
    UVI="/opt/uv/bin/uv pip install --python $VENV_PY $FLAGS --require-hashes"; \
    $UVI -r build/build-requirements.txt; \
    python3.14 -I build/select-requirements.py requirements.txt cffi > cffi.txt; \
    $UVI --no-deps --no-build-isolation --no-binary cffi -v -r cffi.txt; \
    $UVI --no-build-isolation --no-binary cryptography -v -r requirements.txt; \
    /opt/uv/bin/uv pip install --python $VENV_PY $FLAGS --no-deps --no-build-isolation .; \
    /opt/uv/bin/uv pip uninstall --python $VENV_PY maturin setuptools hatchling pathspec pluggy tomlkit trove-classifiers

# ── Stage 2: runtime (no compiler, no Rust) ─────────────────────────────────
FROM registry.access.redhat.com/ubi10/python-314-minimal@sha256:8503e24454194aafb23003a8f6898b8a93cca93f9bcb4fb5324d47918057f3f3

# A venv is not relocatable: it was built at /app/.venv and runs there.
COPY --from=build --chown=1001:0 /app/.venv /app/.venv

ENV PATH="/app/.venv/bin:$PATH" \
    PYTHONUNBUFFERED=1 \
    OTEL_SERVICE_NAME=clavis-python \
    OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf \
    OTEL_PYTHON_LOG_CORRELATION=true

EXPOSE 8080
USER 1001

# Endpoint comes from the environment (OTEL_EXPORTER_OTLP_ENDPOINT).
ENTRYPOINT ["opentelemetry-instrument", "uvicorn", "clavis_python.main:app", \
            "--host", "0.0.0.0", "--port", "8080"]
