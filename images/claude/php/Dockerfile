# syntax=docker/dockerfile:1
#
# PHP-flavored Claude image. Adds a PHP CLI toolchain (plus common backend
# extensions and Composer) on top of the base; the agent runtime, persistence,
# and gateway routing are inherited.
#
# Built as: claude-recluse-php:latest   (FROM claude-recluse:latest)
#
# Composer's cache is backed by its own named volume at runtime, separate
# from the Claude session/auth volume.
ARG BASE_IMAGE=claude-recluse:latest
FROM ${BASE_IMAGE}

USER root
ENV DEBIAN_FRONTEND=noninteractive

# Extensions cover the common backend-server surface: mysql/pgsql/sqlite
# drivers, mbstring/xml/curl (needed by most frameworks + Composer itself),
# zip (Composer package extraction), bcmath/intl for typical app code.
RUN apt-get update && apt-get install -y --no-install-recommends \
        php-cli \
        php-mbstring \
        php-xml \
        php-curl \
        php-mysql \
        php-pgsql \
        php-sqlite3 \
        php-zip \
        php-bcmath \
        php-intl \
        unzip \
    && rm -rf /var/lib/apt/lists/*

# Composer: install to /usr/local/bin so it isn't shadowed by the agent's
# writable tmpfs $HOME (mirrors how the rust image keeps rustup in /usr/local).
RUN curl -sS https://getcomposer.org/installer -o /tmp/composer-setup.php \
    && php /tmp/composer-setup.php --install-dir=/usr/local/bin --filename=composer \
    && rm -f /tmp/composer-setup.php

ENV COMPOSER_CACHE_DIR=/home/claude/.cache/composer
RUN mkdir -p /home/claude/.cache/composer \
    && chown -R claude:claude /home/claude/.cache

WORKDIR /workspace
# ENTRYPOINT / CMD inherited from the base image.
