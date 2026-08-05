# syntax=docker/dockerfile:1
#
# Python-flavored Claude image. Adds the Python toolchain on top of the base;
# the agent runtime, persistence, and gateway routing are inherited.
#
# Built as: claude-recluse-python:latest   (FROM claude-recluse:latest)
#
# uv (astral.sh) is installed into /usr/local so it isn't shadowed by the
# agent's writable tmpfs $HOME (mirrors how the rust image keeps rustup in
# /usr/local). pip/uv caches (~/.cache/pip, ~/.cache/uv) are backed by their
# own named volumes at runtime, separate from the Claude session/auth volume.
ARG BASE_IMAGE=claude-recluse:latest
FROM ${BASE_IMAGE}

USER root
ENV DEBIAN_FRONTEND=noninteractive

# python3-dev for building C extensions, python3-venv for the base image's
# python3 (Debian splits venv/pip out of the core interpreter package).
RUN apt-get update && apt-get install -y --no-install-recommends \
        python3-dev \
        python3-venv \
        python3-pip \
    && rm -rf /var/lib/apt/lists/*

# uv: fast pip-compatible installer + Python version manager.
ENV UV_INSTALL_DIR=/usr/local/bin
RUN curl -LsSf https://astral.sh/uv/install.sh | sh

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_CACHE_DIR=/home/claude/.cache/pip \
    UV_CACHE_DIR=/home/claude/.cache/uv
RUN mkdir -p /home/claude/.cache/pip /home/claude/.cache/uv \
    && chown -R claude:claude /home/claude/.cache

WORKDIR /workspace
# ENTRYPOINT / CMD inherited from the base image.
