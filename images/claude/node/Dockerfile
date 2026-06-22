# syntax=docker/dockerfile:1
#
# Node-flavored Claude image (example). The base image already ships Node.js
# (it's what the Claude Code CLI runs on), so this variant just adds the wider
# JS toolchain: pnpm and yarn via corepack, plus a global TypeScript.
#
# Built as: claude-recluse-node:latest   (FROM claude-recluse:latest)
#
# The npm cache (/home/claude/.npm) is backed by its own named volume at
# runtime, separate from the Claude session/auth volume.
ARG BASE_IMAGE=claude-recluse:latest
FROM ${BASE_IMAGE}

USER root

# corepack ships with Node; enable the pnpm/yarn shims and add a global tsc.
RUN corepack enable \
    && corepack prepare pnpm@latest --activate \
    && corepack prepare yarn@stable --activate \
    && npm install -g typescript \
    && npm cache clean --force

ENV NPM_CONFIG_CACHE=/home/claude/.npm
RUN mkdir -p /home/claude/.npm && chown -R claude:claude /home/claude/.npm

ENV PNPM_HOME=/home/claude/.pnpm-store
RUN mkdir -p /home/claude/.pnpm-store && chown -R claude:claude /home/claude/.pnpm-store

WORKDIR /workspace
# ENTRYPOINT / CMD inherited from the base image.
