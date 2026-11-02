# syntax=docker/dockerfile:1
#
# Generic Claude Code base image.
#
# Language-specific images (images/claude/java, .../python, ...) build FROM
# this one, so everything common lives here:
#   - Node.js + the Claude Code CLI
#   - a non-root `claude` user (no sudo: the agent runs cap-dropped with
#     no-new-privileges, so there is nothing to escalate to)
#   - an entrypoint that prepares login-shell env on the read-only rootfs;
#     all networking is owned by the gateway it shares a netns with
#
# You attach to it interactively with `docker run -it` (see scripts/start.sh),
# or open extra shells with `docker exec` (scripts/shell.sh).
#
# Built as: claude-recluse:latest
FROM node:22-bookworm-slim

ARG CLAUDE_UID=1000
ARG CLAUDE_GID=1000
ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
        git curl ca-certificates gnupg \
        openssh-client \
        iproute2 iputils-ping dnsutils \
        less ripgrep jq bash build-essential \
        python3 \
    && rm -rf /var/lib/apt/lists/*

# Claude Code CLI (npm delivery; Node 18+ required).
RUN npm install -g @anthropic-ai/claude-code@latest && npm cache clean --force

# Non-root user at the invoking host's uid/gid (passed by scripts/build.sh so
# bind-mounted files the agent writes are owned by you). The node base already
# occupies uid/gid 1000, so if CLAUDE_UID/CLAUDE_GID collides with an existing
# entry (e.g. the default 1000) we free it first; otherwise the delete is a
# no-op. No sudo: the agent runs with --cap-drop ALL + no-new-privileges, so
# there is no privilege to escalate to anyway.
RUN set -eux; \
    if getent passwd "${CLAUDE_UID}" >/dev/null; then \
        userdel -r "$(getent passwd ${CLAUDE_UID} | cut -d: -f1)" 2>/dev/null || true; fi; \
    if getent group "${CLAUDE_GID}" >/dev/null; then \
        groupdel "$(getent group ${CLAUDE_GID} | cut -d: -f1)" 2>/dev/null || true; fi; \
    groupadd --gid "${CLAUDE_GID}" claude; \
    useradd --uid "${CLAUDE_UID}" --gid "${CLAUDE_GID}" --create-home --shell /bin/bash claude

# Login shells run on a read-only rootfs, so the entrypoint writes the container
# env snapshot to a tmpfs; this static loader sources it for every login shell.
RUN printf '%s\n' \
    '# Load the container env snapshot written by the entrypoint (tmpfs).' \
    '[ -r /run/claude-recluse/env.sh ] && . /run/claude-recluse/env.sh' \
    > /etc/profile.d/10-container-env.sh \
    && chmod 0644 /etc/profile.d/10-container-env.sh

# Persisted Claude Code state lives under CLAUDE_CONFIG_DIR (mounted as a
# volume at runtime), so sessions/auth survive restarts.
ENV CLAUDE_CONFIG_DIR=/home/claude/.claude
RUN mkdir -p /home/claude/.claude /workspace \
    && chown -R claude:claude /home/claude /workspace

ENV NODE_ENV=production \
    NPM_CONFIG_UPDATE_NOTIFIER=false \
    DISABLE_AUTOUPDATER=1 \
    NODE_OPTIONS=--dns-result-order=ipv4first \
    RES_OPTIONS=no-aaaa

WORKDIR /workspace

COPY entrypoint.sh /usr/local/bin/claude-entrypoint.sh
RUN chmod +x /usr/local/bin/claude-entrypoint.sh

ENTRYPOINT ["/usr/local/bin/claude-entrypoint.sh"]
CMD ["sleep", "infinity"]
