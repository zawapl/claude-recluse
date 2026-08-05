# Claude Recluse

Run the Claude Code agent in an isolated Docker container that reaches the
internet through a separate **gateway** container. The container gets normal
internet access for the web (TCP egress to any public host, plus DNS), but it is
firewalled off from your machine: it can reach the **Docker host** only on the
host ports you explicitly forward. You attach interactively with `docker run
-it`, pick exactly which host directories and ports it gets, and its
login/session state survives restarts.

Built for **Docker Desktop** (macOS / Windows / Linux).

```
            +------------------- Docker Desktop ------------------+
 your   --- |  docker run -it  -->  claude agent (interactive)    |
 terminal   |                          |  (shares the gateway's   |
            |                          |   network namespace)     |
            |   +--------------------- | ----------------------+  |
            |   |  gateway netns       v        firewall-init  |  |
            |   |  +-----------+   +----------+  (one-shot,     |  |
            |   |  |  claude   |-->| iptables |   NET_ADMIN,    |--+--> internet
            |   |  |  agent    |   |  filter  |   then exits)   |  |  (TCP, any host)
            |   |  +-----------+   +----------+                 |  |
            |   +-----------------------------------------------+  |
            |      host ports: only those forwarded               |
            |      mounts: your dirs   volumes: ~/.claude, caches  |
            +-----------------------------------------------------+
```

The agent joins the **gateway container's network namespace**, so every packet
it sends is filtered by iptables rules installed in that namespace. Those rules
are installed by a short-lived `firewall-init` container (the only thing that
ever holds `NET_ADMIN`), which exits before the agent starts. The agent itself
runs unprivileged with no `NET_ADMIN`, so it cannot change the firewall. Egress
is deny-by-default: **TCP to any public host** (plus DNS) is allowed, other
protocols are dropped, and reaching your host is allowed only on the ports you
forward.

## Requirements

- Docker Desktop (with `docker` on your PATH)

No `make`, no Compose, no SSH - everything is driven by shell scripts and a
foreground `docker run -it`. After downloading, make the scripts executable
once (or just call them with `bash <script>`):

```bash
chmod +x scripts/*.sh images/gateway/entrypoint.sh \
         images/claude/base/entrypoint.sh images/claude/*/run.sh
```

## Quick start

Each language has its **own launcher next to its Dockerfile**. They all accept
the same options and auto-build any missing image.

```bash
# Java — using a config file for all options
images/claude/java/run.sh --config-file ./config/examples/sandbox.yaml

# Rust — inline flags
images/claude/rust/run.sh --mount ~/code/my-crate:/workspace/crate --publish 8080:8080

# Node — mix: config file base + inline override
images/claude/node/run.sh --config-file ./config/examples/sandbox.yaml \
                           --mount ~/code/app:/workspace/app --publish 3000:3000

# Python — inline flags
images/claude/python/run.sh --mount ~/code/my-app:/workspace/app --publish 8000:8000
```

Any of these boots the gateway and drops you straight into an interactive
shell in the Claude container. There, start the agent and log in the first
time:

```bash
claude
# complete the login in your terminal; credentials persist on a volume
```

The session is **ephemeral**: when you exit the shell the Claude container is
removed and the gateway is stopped. Your auth and sessions live on a volume, so
the next launch picks up where you left off. Need a second shell while it's
running? `scripts/shell.sh` (a `docker exec` into the same container).

Prefer to keep it running in the background? Start detached:

```bash
images/claude/node/run.sh --detach     # runs in the background
scripts/shell.sh                       # open a shell whenever you want
scripts/stop.sh                        # stop when done
```

### Running several at once

Each launch is an independent **instance** with its own gateway, agent and
bridge network, so you can run as many in parallel as you like — the only thing
to keep clear of is reusing the same published host port (`--publish`). Every
launch auto-allocates an instance id and prints it at startup; that id is how
you target the instance afterwards:

```bash
images/claude/node/run.sh --publish 3000:3000 --detach   # ==> Instance: 1a2b3c4d
images/claude/rust/run.sh --publish 8080:8080 --detach   # ==> Instance: 9f8e7d6c

scripts/shell.sh 1a2b3c4d        # enter a specific instance
scripts/stop.sh  9f8e7d6c        # stop just that one
```

When exactly one instance is running, `shell.sh` and `stop.sh` target it
automatically and the id is optional; with several running they list the ids and
ask you to pass one. All instances share the same auth and cache volumes.

Pre-build the core images explicitly if you prefer (optional):

```bash
scripts/build.sh        # builds the gateway + base images that are missing
```

`build.sh` takes no arguments and only builds the core images (skipping any
already present). The language images are built on demand by their own
`images/claude/<lang>/run.sh` on first launch.

## The language launchers

`images/claude/<lang>/run.sh` is a thin wrapper over the generic
`scripts/start.sh`; it selects the right image and attaches that language's
dedicated cache volume(s). Options accepted by all of them:

| Option | Meaning |
|---|---|
| `--config-file FILE` | YAML config file. Repeatable; processed in order with other flags — last write wins on scalars, lists accumulate. See `config/examples/sandbox.yaml`. |
| `--mount H:C[:ro]` / `-m` | Bind-mount a host directory into the agent (repeatable) |
| `--publish H:C[/proto]` / `-p` | Publish an agent port to the host (repeatable) |
| `--tunnel G:H[/proto][`\|`label]` / `-t` | Tunnel a host service into the agent (repeatable) |
| `--env KEY=VALUE` / `-e` | Inject an env var into the agent (repeatable) |
| `--hosts-entry HOSTNAME:IP` / `-H` | Add a custom /etc/hosts entry in the agent (repeatable) |
| `--image IMG` / `-i` | Override the Docker image (set automatically by language launchers) |
| `--volume NAME:PATH` / `-v` | Extra named volume to mount (repeatable) |
| `--config-file FILE` / `-c` | YAML config file. Repeatable; processed in order with other flags — last write wins on scalars, lists accumulate. See `config/examples/sandbox.yaml`. |
| `--detach` / `-d` | Run in the background instead of attaching interactively |

The YAML config supports all inline options; use it to share a common setup across runs. Multiple `--config-file` flags are allowed and are processed in order alongside other flags — later occurrences win on scalars, lists accumulate.

### Adding another language

Each image folder is self-contained. To add, say, Go:

1. `images/claude/go/Dockerfile` - `FROM claude-recluse:latest`, install the
   toolchain, point its cache at a path under `/home/claude`.
2. `images/claude/go/run.sh` - copy an existing `run.sh`. It is self-contained:
   it derives `GO_IMAGE` (default `claude-recluse-go:latest`), builds the image
   on demand if missing (running `scripts/build.sh` first for the base), then
   `exec`s `start.sh` with `--image` and `--volume claude-recluse-go-cache:/home/claude/go/pkg/mod`.

No edits to `scripts/` are needed - the shared scripts stay language-agnostic.

Everything else - the interactive entrypoint, the firewall, persistence - is
inherited from the base.

## Authentication

Claude Code auth happens **interactively in the terminal**: run `claude` in the
container shell and complete the login flow once. It's stored on the
`claude-recluse-config` volume and reused on every later run - no API key needed.

`--env KEY=VALUE` (repeatable) injects **application** variables your tasks need
(`DATABASE_URL`, `SPRING_PROFILES_ACTIVE`, ...). Don't put `ANTHROPIC_API_KEY` here.

## How isolation works

1. The agent shares the **gateway's network namespace** (`--network
   container:gateway`), so it has no network stack of its own to reconfigure and
   holds no `NET_ADMIN`. A one-shot `firewall-init` container installs the
   iptables policy in that namespace (with `NET_ADMIN`) and then exits, so the
   rules can't be changed from inside the running sandbox.
2. Egress is **deny-by-default, TCP-only**: any **TCP** connection to any public
   host is allowed (plus DNS), so Claude Code, git, npm, cargo, etc. all reach
   the internet normally. We don't filter *which* hosts it reaches. Non-TCP
   egress (arbitrary UDP, ICMP/ping) is dropped; HTTP/3 (QUIC over UDP 443) is
   blocked but clients transparently fall back to TCP.
3. The firewall's role is also host-focused: the agent may reach the **Docker
   host and private LAN ranges only on the ports you tunnel** with `--tunnel`.
   Everything else toward the host/LAN (and CGNAT/multicast/reserved ranges) is
   dropped, and IPv6 is dropped entirely. DNS is resolved by Docker's embedded
   resolver.

So the agent has a working internet connection, but it can't poke at services on
your machine (databases, dev servers, SSH, etc.) unless you explicitly allow
those ports.

Verify from the container shell:

```bash
curl -s -o /dev/null -w '%{http_code}\n' https://api.anthropic.com/v1/models  # works
# the docker host is unreachable unless you forwarded a port to it
```

## Ports

All forwarding goes through the gateway.

- **Publish agent ports (host→agent)** - `--publish HOSTPORT:CLAUDEPORT[/proto]` (repeatable). Reach a dev server the agent runs at `localhost:HOSTPORT`.
- **Tunnel host services (agent→host)** - `--tunnel GWPORT:HOSTPORT[/proto][|label]` (repeatable). This is the **only** way the container can reach your machine. Anything you don't list here is blocked, so e.g. `--tunnel 5432:5432|postgres` lets the agent use your host's Postgres and nothing else.

  Inside the sandbox each service is reachable as `localhost:HOSTPORT`. This is a
  **real listener** on `127.0.0.1` - a `socat` proxy running in the gateway
  (which shares the agent's network namespace) that forwards to the host. It
  shows up in `ss -tlnp` / `lsof -i`, so the port is obviously in use rather than
  silently NAT'd. The full list - with the labels above - is written to
  `/etc/claude-recluse/host-services` (also pointed to by
  `$CLAUDE_RECLUSE_HOST_SERVICES`), so an agent finds it whether it probes
  sockets or reads context.

## Persistence - volumes, not bind mounts

State lives on **named Docker volumes**:

- `claude-recluse-config` -> `/home/claude/.claude` (`CLAUDE_CONFIG_DIR`): login,
  sessions, projects, settings. **Shared across all language sandboxes**, so
  you authenticate once.
- Per-language caches, each on **its own dedicated volume**, separate from the
  Claude config:
  - Java: `claude-recluse-java-m2` -> `~/.m2`, `claude-recluse-java-gradle` -> `~/.gradle`
  - Rust: `claude-recluse-rust-cargo` -> `~/.cargo/registry`
  - Node: `claude-recluse-node-npm` -> `~/.npm`
  - Python: `claude-recluse-python-pip` -> `~/.cache/pip`, `claude-recluse-python-uv` -> `~/.cache/uv`

Named volumes are used (rather than host bind mounts) because Docker Desktop
manages their ownership cleanly, they're portable, and they keep managed agent
state separate from *your* code (which you bind-mount and want on the host).

`scripts/stop.sh <instance-id>` removes that instance's containers and its bridge
network but always keeps the named volumes (they're shared across instances). To
reset auth/caches, remove the volumes by hand once everything is stopped:

```bash
docker volume rm claude-recluse-config \
  claude-recluse-java-m2 claude-recluse-java-gradle \
  claude-recluse-rust-cargo claude-recluse-node-npm \
  claude-recluse-python-pip claude-recluse-python-uv
```

## Why scripts + `docker run` (not Compose)

"Mount these dirs, expose these ports, attach these caches, then attach a
terminal" maps directly onto `docker run` arguments, and the launchers accept
all of these as repeatable flags or a YAML config file. A static Compose file
would need regenerating on every run to do the same.

## Security notes & limitations

- Egress is **deny-by-default, TCP-only**: the agent can open a TCP connection to
  any public host (and resolve DNS), but this setup does not filter *which*
  external hosts it reaches. Non-TCP egress (arbitrary UDP, ICMP/ping) is
  dropped; HTTP/3/QUIC falls back to TCP. The Docker host and private LAN (and
  CGNAT/multicast/reserved ranges) are reachable only on the ports you forward
  with `--tunnel`, and IPv6 is dropped.
- The agent container holds **no capabilities** (`--cap-drop ALL`), runs as a
  non-root user with `--security-opt no-new-privileges` on a `--read-only` root
  filesystem, and has **no `NET_ADMIN`** - so it cannot touch the firewall. The
  only `NET_ADMIN` holder is the short-lived `firewall-init` container, which
  exits before the agent starts. The long-running gateway also runs non-root and
  cap-dropped (only `NET_BIND_SERVICE`, for its socat host-service listeners).
- Because the firewall is installed once at launch, **detached containers do not
  auto-restart**: after a host or Docker restart, re-run the launcher so the
  firewall is reapplied.
- Bind-mounted directories are fully readable/writable by the agent unless you
  add `:ro`. Mount only what the task needs.

## Layout

```
.
|-- scripts/                 # self-contained scripts (gateway + firewall + agent)
|   |-- build.sh             # build images
|   |-- start.sh             # generic launcher (docker run -it)
|   |-- shell.sh             # extra shell into a running instance (docker exec)
|   `-- stop.sh              # stop an instance: stop.sh [<instance-id>]
|-- config/
|   `-- examples/            # sandbox.yaml (config template)
|-- examples/                # ready-to-run launch examples (e.g. claude-here.sh)
`-- images/                  # each folder = a self-contained image + its scripts
    |-- gateway/             # netns owner + firewall image
    |   |-- Dockerfile
    |   |-- entrypoint.sh     # unprivileged: socat host-service listeners
    |   `-- firewall-init.sh  # one-shot: installs iptables, then exits
    `-- claude/
        |-- base/            # generic base (Node + Claude Code)
        |   |-- Dockerfile
        |   `-- entrypoint.sh
        |-- java/            # Dockerfile + run.sh
        |-- rust/            # Dockerfile + run.sh
        |-- node/            # Dockerfile + run.sh
        `-- python/          # Dockerfile + run.sh
```
