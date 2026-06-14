# syntax=docker/dockerfile:1
#
# Rust-flavored Claude image (example). Adds the Rust toolchain on top of the
# base; the agent runtime, SSH, persistence, and gateway routing are inherited.
#
# Built as: claude-sandbox-rust:latest   (FROM claude-sandbox:latest)
#
# The cargo registry cache (/home/claude/.cargo/registry) is backed by its own
# named volume at runtime, separate from the Claude session/auth volume. The
# cargo binary and rustup toolchains stay in the image (not shadowed by the
# volume, so toolchain upgrades take effect on rebuild).
ARG BASE_IMAGE=claude-sandbox:latest
FROM ${BASE_IMAGE}

ARG RUST_VERSION=stable

USER root
ENV RUSTUP_HOME=/home/claude/.rustup \
    CARGO_HOME=/home/claude/.cargo \
    PATH=/home/claude/.cargo/bin:${PATH}

# Install rustup + toolchain as the unprivileged user, into its home.
USER claude
RUN curl --proto '=https' --tlsv1.2 -fsSL https://sh.rustup.rs \
        | sh -s -- -y --no-modify-path --profile minimal --default-toolchain "${RUST_VERSION}" \
    && rustup component add clippy rustfmt

USER root
RUN mkdir -p /home/claude/.cargo/registry \
    && chown -R claude:claude /home/claude/.cargo /home/claude/.rustup

WORKDIR /workspace
# ENTRYPOINT / CMD inherited from the base image.
