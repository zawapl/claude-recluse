# syntax=docker/dockerfile:1
#
# Rust-flavored Claude image (example). Adds the Rust toolchain on top of the
# base; the agent runtime, persistence, and gateway routing are inherited.
#
# Built as: claude-recluse-rust:latest   (FROM claude-recluse:latest)
#
# The cargo registry cache (/home/claude/.cargo/registry) is backed by its own
# named volume at runtime, separate from the Claude session/auth volume. The
# rustup toolchains and cargo shims live in /usr/local (read-only at runtime),
# kept OUT of /home/claude so the agent's writable tmpfs $HOME does not shadow
# them (the agent runs on a read-only root filesystem).
ARG BASE_IMAGE=claude-recluse:latest
FROM ${BASE_IMAGE}

ARG RUST_VERSION=stable

# Install rustup + toolchain into /usr/local (needs root; left root-owned and
# only read at runtime).
USER root
ENV RUSTUP_HOME=/usr/local/rustup \
    CARGO_HOME=/usr/local/cargo \
    PATH=/usr/local/cargo/bin:${PATH}
RUN curl --proto '=https' --tlsv1.2 -fsSL https://sh.rustup.rs \
        | sh -s -- -y --no-modify-path --profile minimal --default-toolchain "${RUST_VERSION}" \
    && rustup component add clippy rustfmt

# At runtime, cargo writes its caches under a writable $HOME; the registry cache
# there is backed by a named volume. The toolchain/shims stay in /usr/local.
ENV CARGO_HOME=/home/claude/.cargo
RUN mkdir -p /home/claude/.cargo/registry \
    && chown -R claude:claude /home/claude/.cargo

WORKDIR /workspace
# ENTRYPOINT / CMD inherited from the base image.
