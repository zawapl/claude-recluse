# syntax=docker/dockerfile:1
#
# Generic Claude Code base image.
#
# Language-specific images (images/claude/java, .../python, ...) build FROM
# this one, so everything common lives here:
#   - Node.js + the Claude Code CLI
#   - a non-root `claude` user with passwordless sudo (handy in a sandbox)
#   - an SSH server, so you can connect with `ssh` / VS Code Remote-SSH / etc.
#   - an entrypoint that routes all egress through the gateway container
#
# Built as: claude-sandbox:latest
FROM node:22-bookworm-slim

ARG CLAUDE_UID=1000
ARG CLAUDE_GID=1000
ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
        git curl ca-certificates gnupg \
        openssh-server openssh-client \
        iproute2 iputils-ping dnsutils \
        less ripgrep jq gosu sudo bash build-essential \
    && rm -rf /var/lib/apt/lists/*

# Claude Code CLI (npm delivery; Node 18+ required).
RUN npm install -g @anthropic-ai/claude-code@latest && npm cache clean --force

# Non-root user. The node base already occupies uid/gid 1000, so free it first.
RUN set -eux; \
    if getent passwd "${CLAUDE_UID}" >/dev/null; then \
        userdel -r "$(getent passwd ${CLAUDE_UID} | cut -d: -f1)" 2>/dev/null || true; fi; \
    if getent group "${CLAUDE_GID}" >/dev/null; then \
        groupdel "$(getent group ${CLAUDE_GID} | cut -d: -f1)" 2>/dev/null || true; fi; \
    groupadd --gid "${CLAUDE_GID}" claude; \
    useradd --uid "${CLAUDE_UID}" --gid "${CLAUDE_GID}" --create-home --shell /bin/bash claude; \
    echo 'claude ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/claude; \
    chmod 0440 /etc/sudoers.d/claude

# SSH server. Key-only auth; host keys are baked in so the fingerprint is
# stable across container recreations of the same image.
COPY sshd_config /etc/ssh/sshd_config.d/claude-sandbox.conf
RUN mkdir -p /run/sshd /home/claude/.ssh \
    && chmod 700 /home/claude/.ssh \
    && chown -R claude:claude /home/claude/.ssh \
    && ssh-keygen -A

# Persisted Claude Code state lives under CLAUDE_CONFIG_DIR (mounted as a
# volume at runtime), so sessions/auth survive restarts.
ENV CLAUDE_CONFIG_DIR=/home/claude/.claude
RUN mkdir -p /home/claude/.claude /workspace \
    && chown -R claude:claude /home/claude /workspace

ENV NODE_ENV=production \
    NPM_CONFIG_UPDATE_NOTIFIER=false \
    DISABLE_AUTOUPDATER=1

WORKDIR /workspace

COPY entrypoint.sh /usr/local/bin/claude-entrypoint.sh
RUN chmod +x /usr/local/bin/claude-entrypoint.sh

ENTRYPOINT ["/usr/local/bin/claude-entrypoint.sh"]
CMD ["sleep", "infinity"]
