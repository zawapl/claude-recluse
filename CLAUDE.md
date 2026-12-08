# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this project is

A Docker-based sandbox that runs Claude Code in an isolated container with controlled network access. The agent gets deny-by-default, TCP-only internet egress (any public host over TCP, plus DNS; non-TCP traffic dropped) but is firewalled off from the Docker host and LAN unless you explicitly forward ports.

## Building images

```bash
scripts/build.sh              # builds the gateway + base images that are missing
```

`build.sh` takes no arguments and builds only the core images that are missing,
skipping any already present (remove an image with `docker rmi` to force a
rebuild). Language images (java/rust/node/python) are built on demand by their own
launcher (`images/claude/<lang>/run.sh`), which also auto-builds the
base/gateway via `build.sh` if they are missing on first launch.

## Running the sandbox

Each language has its own launcher that wraps `scripts/start.sh`:

```bash
images/claude/java/run.sh  --mount ~/code/app:/workspace/app --publish 8080:8080
images/claude/rust/run.sh  --config-file ./examples/config.yaml
images/claude/node/run.sh  --env DATABASE_URL=jdbc:postgresql://localhost:5432/app
```

Inside the container shell, run `claude` to authenticate (once; persists on a volume).

Useful operational commands:

```bash
scripts/shell.sh [<instance-id>]   # open extra shell into a running instance
scripts/stop.sh  [<instance-id>]   # remove that instance's containers + bridge
```

`shell.sh`/`stop.sh` take a single positional instance id; with no argument they
target the sole running instance (and list the ids if several are running).
`stop.sh --all` removes every instance at once, including orphaned gateways/bridges
left behind when `start.sh` was killed by a signal it can't trap (SIGKILL, host or
Docker-daemon restart) — its normal teardown runs from an EXIT trap that covers
errors and ordinary signals, but not those. Named volumes are always kept; to reset
auth/caches, `docker volume rm` them manually once stopped. To run detached instead
of interactive:

```bash
images/claude/node/run.sh --detach   # prints "==> Instance: <id>"
scripts/shell.sh <id>                # attach later
scripts/stop.sh  <id>                # stop when done
```

## Architecture

### Shared-namespace network model

```
gateway container (owns the netns; unprivileged: non-root, cap-drop ALL, read-only)
    ├─ firewall-init (one-shot: joins the netns with NET_ADMIN+NET_RAW, sets iptables, exits)
    └─ claude agent (--network container:gateway; unprivileged, NO NET_ADMIN, read-only)
           → public internet (TCP-only egress, via Docker's host-side NAT)
           → host ports (only those tunnelled via --tunnel)
```

All three roles of one instance run on a single user-defined bridge; the agent and `firewall-init` join the **gateway's network namespace** with `--network container:<gateway>`. There is no separate "internal" network and no in-container routing — every packet the agent sends originates in the gateway's netns and is filtered by the iptables rules installed there. A user-defined bridge (not the default one) is required so Docker's embedded DNS (`127.0.0.11`) is available.

### Parallel instances

Multiple sandboxes can run at once. Each launch is an **instance** identified by a short id that `start.sh` auto-allocates (from bash's `$RANDOM`) and prints at startup — there is no flag to set it. The gateway, firewall-init, agent and bridge are all named `*-<id>` (`claude-recluse-gateway-<id>`, `claude-recluse-agent-<id>`, `claude-recluse-net-<id>`, …) and the containers + network carry Docker labels (`claude.recluse.instance=<id>`, `claude.recluse.role=gateway|firewall-init|agent`). Each instance gets its **own bridge**, so instances are isolated at L2 as well as by their separate netns/iptables. The only thing shared across instances is the set of named volumes (auth/sessions in `claude-recluse-config`, per-language caches) — so concurrent agents see the same auth and caches. Host port publications (`--publish`) still clash if two instances pick the same host port; that's the one collision the user must avoid. `stop.sh`/`shell.sh` take a single positional instance id; they discover running instances via the labels and default to the sole running one, requiring the id only when several are running. `stop.sh --all` uses the same labels to sweep every instance regardless of run state, so it also reaps orphans — a gateway + bridge whose `start.sh` was killed before its EXIT-trap teardown could run (e.g. SIGKILL or a host/Docker restart).

Privilege model: only the short-lived `firewall-init` ever holds `NET_ADMIN`, and it exits before the agent starts, so the firewall is immutable from inside the running sandbox. The gateway and agent both run non-root, `--cap-drop ALL`, `--security-opt no-new-privileges`, and `--read-only` root filesystems.

### Gateway image (`images/gateway/`) — two roles, one image

- `firewall-init.sh` (run once with `NET_ADMIN` + `NET_RAW`, both required by iptables, then exits): deny-by-default `INPUT`/`OUTPUT`/`FORWARD`; allow loopback, established, DNS to the embedded resolver, inbound on published agent ports (`HOST_TO_CLAUDE_PORTS`), and egress to the docker host only on `CLAUDE_TO_HOST_PORTS`; DROP the rest of host/LAN (RFC1918 + link-local + CGNAT + multicast/reserved); then **ACCEPT TCP egress only** to the public internet. Non-TCP egress (arbitrary UDP, ICMP) is dropped — HTTP/HTTPS/git all work (TCP); HTTP/3 (QUIC, UDP 443) is blocked but clients fall back to TCP. IPv6 fully dropped.
- `entrypoint.sh` (long-running, unprivileged): starts a `socat` listener on `127.0.0.1:HOSTPORT` → `host.docker.internal:HOSTPORT` for each forwarded host service, then `sleep`s. Because the agent shares this netns, those listeners are reachable as `localhost:HOSTPORT` and show up in the agent's `ss -tlnp`. (`NET_BIND_SERVICE` is granted so socat can bind ports < 1024.)

Egress NAT to the internet is **not** done by the gateway any more — Docker masquerades the user-defined bridge at the host.

### Claude container (`images/claude/base/`)

`entrypoint.sh` runs as the unprivileged `claude` user (the launcher passes `--user "$CLAUDE_UID:$CLAUDE_GID"`, defaulting to the invoking host user's `id -u`/`id -g` so bind-mounted files it writes are owned by you; `build.sh` bakes the same uid/gid into the image via the `CLAUDE_UID`/`CLAUDE_GID` build-args so `$HOME` and the named-volume seed dirs match. No `gosu`, no `sudo`) and only does filesystem work, since networking is owned by the gateway:
1. Write the forwarded-host-service manifest to `/etc/claude-recluse/host-services` (a tmpfs) and export `$CLAUDE_RECLUSE_HOST_SERVICES`
2. Snapshot the container env into `/run/claude-recluse/env.sh` (tmpfs), which the baked `/etc/profile.d/10-container-env.sh` loader sources so login shells and `docker exec` shells match

The rootfs is read-only; `$HOME` is a writable tmpfs with named volumes layered on subpaths (`.claude`, `.m2`, `.npm`, `.cargo/registry`, …). IPv4-only resolution is enforced via `RES_OPTIONS=no-aaaa` / `NODE_OPTIONS=--dns-result-order=ipv4first` (no resolv.conf rewrite). The Rust image keeps its toolchain in `/usr/local` (not `$HOME`) so the tmpfs home doesn't shadow it.

Language images (`images/claude/java|rust|node/`) are `FROM claude-recluse:latest`, add their toolchain, and carry just a `Dockerfile` + a `run.sh`. Each `run.sh` is **self-contained** — like the core scripts, it has no shared library to source. It derives its image name (`claude-recluse-<lang>:latest`, overridable via `$<LANG>_IMAGE`), and if that image is missing it first runs `scripts/build.sh` (which ensures the gateway + base images exist, skipping any already built) and then `docker build`s the language image `FROM` the base, before `exec`ing `start.sh` with `--image` and dedicated cache volumes (e.g. `claude-recluse-java-m2`, `claude-recluse-rust-cargo`). There is no per-language build script and no shared language-image helper.

### Scripts are standalone (no shared library)

There is no `scripts/_lib.sh`: each script (`start.sh`, `stop.sh`, `shell.sh`, `build.sh`) is **self-contained** and inlines only the helpers it needs, just like the language `run.sh` launchers. The shared conventions they each redeclare are: the core image names (`GATEWAY_IMAGE`, `BASE_IMAGE`), the per-instance name *prefixes* and label keys (`claude.recluse.instance`/`role`, overridable via env), and the `log`/`die`/`to_docker_path` helpers; all set `MSYS_NO_PATHCONV=1` for Git Bash/Windows compatibility. `start.sh` keeps only the helpers it calls more than once as functions — `ensure_image` (shells out to `scripts/build.sh` for the gateway/base images), `load_config_file` (parses a YAML config file into the current argument state), plus `log`/`die`/`to_docker_path` — and inlines its single-use steps directly (allocating the instance id and deriving the `GATEWAY_NAME`/`FWINIT_NAME`/`CLAUDE_NAME`/`NET_NAME` globals, and creating the bridge network); `stop.sh`/`shell.sh` likewise inline their own instance-resolution (the requested id, or the sole running one discovered via the labels). Since these conventions are duplicated, a change to a prefix/label/image-name default must be applied across all the scripts that use it.

### Persistence (named volumes)

- `claude-recluse-config` → `/home/claude/.claude` — auth, sessions, settings; shared across all language sandboxes
- `claude-recluse-java-m2`, `claude-recluse-java-gradle`, `claude-recluse-rust-cargo`, `claude-recluse-node-npm`, `claude-recluse-godot-data` — per-language build caches

### Config file format (`examples/config.yaml`)

`--config-file` is repeatable. All flags and config files are processed in the order they appear on the command line: for scalar keys (`image`, `detach`) the last occurrence wins; for list keys (`env`, `mounts`, `publish`, `tunnels`, `volumes`, `host_entries`) items accumulate in order.

```yaml
image: claude-recluse-node:latest   # Docker image (set automatically by language launchers)
detach: false                        # run detached instead of interactive
env:                                 # individual env vars (same as --env KEY=VALUE inline)
  - DATABASE_URL=jdbc:postgresql://localhost:5432/app
mounts:
  - ~/code/my-app:/workspace/my-app  # HOST:CONTAINER[:ro]
publish:
  - 3000:3000                        # HOSTPORT:CLAUDEPORT[/proto]
tunnels:
  - 5432:5432|postgres               # GWPORT:HOSTPORT[/proto][|label]
volumes:
  - my-cache:/home/claude/.cache     # NAME:CONTAINER_PATH
host_entries:
  - myserver:192.168.1.100           # HOSTNAME:IP (custom /etc/hosts entries)
```

`~` expands to `$HOME`; relative paths resolve against the current directory. Lines starting with `#` and blank lines are ignored. Do not put `ANTHROPIC_API_KEY` in `env` — auth is done interactively and persists on the `claude-recluse-config` volume.

## Adding a new language image

Each language `run.sh` is self-contained and builds its own image on demand, so the shared scripts stay language-agnostic and no edits to `scripts/` are needed.

1. `images/claude/<lang>/Dockerfile` — `ARG BASE_IMAGE=claude-recluse:latest` + `FROM ${BASE_IMAGE}`, install toolchain, place caches under `/home/claude/`
2. `images/claude/<lang>/run.sh` — copy an existing `run.sh`; it derives `<LANG>_IMAGE` (defaulting to `claude-recluse-<lang>:latest`), and if the image is missing runs `scripts/build.sh` (to ensure the base image) then `docker build`s it `FROM` the base, before `exec`ing `start.sh` with `--image` and the `--volume` flags for its cache dirs.
