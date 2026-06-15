# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this project is

A Docker-based sandbox that runs Claude Code in an isolated container with controlled network access. The agent gets unrestricted internet egress (via NAT through a gateway container) but is firewalled off from the Docker host and LAN unless you explicitly forward ports.

## Building images

```bash
scripts/build.sh              # gateway + base only
scripts/build.sh all          # gateway + base + java + rust + node
scripts/build.sh <target>     # one of: gateway | base | java | rust | node
```

Language launchers (`images/claude/<lang>/run.sh`) auto-build missing images on first launch.

## Running the sandbox

Each language has its own launcher that wraps `scripts/start.sh`:

```bash
images/claude/java/run.sh  --mount ~/code/app:/workspace/app --port 8080:8080
images/claude/rust/run.sh  --mounts ./config/examples/mounts.txt
images/claude/node/run.sh  --env ./config/examples/app.env
```

Inside the container shell, run `claude` to authenticate (once; persists on a volume).

Useful operational commands:

```bash
scripts/shell.sh              # open extra shell into the running container
scripts/stop.sh               # remove containers, keep volumes
scripts/stop.sh --purge       # also remove networks and all sandbox volumes
```

To run detached instead of interactive:

```bash
images/claude/node/run.sh --detach
scripts/shell.sh              # attach later
scripts/stop.sh               # stop when done
```

## Architecture

### Two-container network model

```
claude container (claude-internal network, no direct internet)
    → default route via gateway IP (10.100.0.2)
        → gateway container (on both networks)
            → claude-external network → internet (unrestricted NAT)
            → host ports (only those forwarded via --host-services)
```

The `claude-internal` network is a plain bridge with NAT disabled (`enable_ip_masquerade=false`), so the container has no internet path except through the gateway.

### Gateway container (`images/gateway/`)

`entrypoint.sh` configures iptables on startup:
- **Egress**: MASQUERADE on the external interface — unrestricted internet for the agent
- **Host access**: DNAT + FORWARD rules only for ports in `CLAUDE_TO_HOST_PORTS`; everything else toward host/LAN is DROPped
- **Host → agent**: DNAT rules for ports in `HOST_TO_CLAUDE_PORTS`
- **DNS**: dnsmasq plain forwarder bound to the internal interface
- IPv6 is fully dropped

### Claude container (`images/claude/base/`)

`entrypoint.sh` runs as root briefly to:
1. Point `/etc/resolv.conf` at the gateway and replace the default route
2. Start a `socat` listener on `127.0.0.1:HOSTPORT` for each forwarded TCP host service (UDP keeps a loopback DNAT), so `localhost:HOSTPORT` works *and* shows up as a real listener in `ss`/`lsof`; write the list to `/etc/claude-sandbox/host-services` (+ `$CLAUDE_SANDBOX_HOST_SERVICES`, MOTD)
3. Snapshot the container env into `/etc/profile.d/10-container-env.sh` so login shells and `docker exec` shells get the same environment
4. Drop to the unprivileged `claude` user via `gosu`

Language images (`images/claude/java|rust|node/`) are `FROM claude-sandbox:latest`, add their toolchain, and their `run.sh` attaches dedicated cache volumes (e.g. `claude-java-m2`, `claude-rust-cargo`).

### Shared library (`scripts/_lib.sh`)

Sourced by all scripts. Defines image/container/network names (overridable via env), `build_*` functions, `ensure_image`, `ensure_networks`, and `read_list` (parses config files, stripping comments/blanks). Sets `MSYS_NO_PATHCONV=1` for Git Bash/Windows compatibility; `to_docker_path()` converts Unix paths to Windows form under MSYS.

### Persistence (named volumes)

- `claude-config` → `/home/claude/.claude` — auth, sessions, settings; shared across all language sandboxes
- `claude-java-m2`, `claude-java-gradle`, `claude-rust-cargo`, `claude-node-npm` — per-language build caches

### Config file formats (`config/examples/`)

| File | Format | File flag | Inline flag |
|---|---|---|---|
| `mounts.txt` | `HOST:CONTAINER[:ro]` | `--mounts` | `--mount` |
| `ports.txt` | `HOSTPORT:CLAUDEPORT[/proto]` | `--ports` | `--port` |
| `host-services.txt` | `GWPORT:HOSTPORT[/proto][\|label]` | `--host-services` | `--host-service` |
| `app.env` | `KEY=VALUE` (standard env file) | `--env` | — |

Lines starting with `#` and blank lines are ignored. `~` expands; relative paths resolve against CWD. The inline flags are repeatable and can be combined with their file counterparts.

## Adding a new language image

1. `images/claude/<lang>/Dockerfile` — `FROM claude-sandbox:latest`, install toolchain, place caches under `/home/claude/`
2. `images/claude/<lang>/run.sh` — copy an existing `run.sh`, set `--image "$<LANG>_IMAGE"` and `--volume` flags for cache dirs
3. `scripts/_lib.sh` — add `<LANG>_IMAGE` variable and `build_<lang>()` function
4. `scripts/build.sh` — add a `<lang>` case and include it in `all`
