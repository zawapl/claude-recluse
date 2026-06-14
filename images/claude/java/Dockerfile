# syntax=docker/dockerfile:1
#
# Java-flavored Claude image. The canonical "extend the base" example: it adds
# only the Java toolchain; the agent runtime, SSH, persistence, and the
# gateway-routing entrypoint are all inherited.
#
# Built as: claude-sandbox-java:latest   (FROM claude-sandbox:latest)
#
# Maven/Gradle caches are written to /home/claude/.m2 and /home/claude/.gradle,
# which the launcher backs with their OWN named volumes (separate from the
# Claude session/auth volume).
ARG BASE_IMAGE=claude-sandbox:latest
FROM ${BASE_IMAGE}

ARG JAVA_VERSION=21
ARG MAVEN_VERSION=3.9.9
ARG GRADLE_VERSION=8.10.2

USER root
ENV DEBIAN_FRONTEND=noninteractive

# Eclipse Temurin JDK (Adoptium apt repo).
RUN install -d -m 0755 /etc/apt/keyrings \
    && curl -fsSL https://packages.adoptium.net/artifactory/api/gpg/key/public \
        | gpg --dearmor -o /etc/apt/keyrings/adoptium.gpg \
    && echo "deb [signed-by=/etc/apt/keyrings/adoptium.gpg] https://packages.adoptium.net/artifactory/deb bookworm main" \
        > /etc/apt/sources.list.d/adoptium.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends "temurin-${JAVA_VERSION}-jdk" \
    && rm -rf /var/lib/apt/lists/*
ENV JAVA_HOME=/usr/lib/jvm/temurin-${JAVA_VERSION}-jdk-amd64
ENV PATH="${JAVA_HOME}/bin:${PATH}"

# Maven
RUN curl -fsSL "https://archive.apache.org/dist/maven/maven-3/${MAVEN_VERSION}/binaries/apache-maven-${MAVEN_VERSION}-bin.tar.gz" \
        -o /tmp/maven.tar.gz \
    && tar -xzf /tmp/maven.tar.gz -C /opt \
    && ln -s "/opt/apache-maven-${MAVEN_VERSION}" /opt/maven \
    && rm /tmp/maven.tar.gz
ENV MAVEN_HOME=/opt/maven
ENV PATH="${MAVEN_HOME}/bin:${PATH}"

# Gradle
RUN curl -fsSL "https://services.gradle.org/distributions/gradle-${GRADLE_VERSION}-bin.zip" \
        -o /tmp/gradle.zip \
    && apt-get update && apt-get install -y --no-install-recommends unzip \
    && unzip -q /tmp/gradle.zip -d /opt \
    && ln -s "/opt/gradle-${GRADLE_VERSION}" /opt/gradle \
    && rm /tmp/gradle.zip \
    && apt-get purge -y unzip && apt-get autoremove -y && rm -rf /var/lib/apt/lists/*
ENV GRADLE_HOME=/opt/gradle
ENV PATH="${GRADLE_HOME}/bin:${PATH}"

ENV MAVEN_CONFIG=/home/claude/.m2
RUN mkdir -p /home/claude/.m2 /home/claude/.gradle \
    && chown -R claude:claude /home/claude/.m2 /home/claude/.gradle

WORKDIR /workspace
# ENTRYPOINT / CMD inherited from the base image.
