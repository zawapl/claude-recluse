# Claude Sandbox

Run the Claude Code agent in an isolated Docker container that reaches the
internet through a separate **gateway** container. The container gets normal,
unrestricted internet egress (via NAT), but it is firewalled off from your
machine: it can reach the **Docker host** only on the host ports you explicitly
forward. You attach interactively with `docker run -it`, pick exactly which
host directories and ports it gets, and its login/session state survives
restarts.

Built for **Docker Desktop** (macOS / Windows / Linux).

```
            +---------------- Docker Desktop -----------------+
 your   --- |  docker run -it  -->  claude (interactive)      |
 terminal   |                         |                       |
            |   claude-internal <-----+                       |
            |   (no direct route +----------+                 |
            |    to host/LAN)    | gateway  |  claude-external|
            |   +-----------+    |   NAT +  |--> internet     |
            |   |  claude   |--->| port fwd |  (unrestricted) |
            |   | container |    +----------+                 |
            |   +-----------+      host ports: only forwarded |
            |   mounts: your dirs   volumes: ~/.claude, caches|
            +-------------------------------------------------+
```

The Claude container sits on a plain bridge network with NAT disabled and its
default route pointed at the gateway, so it has no route out of its own. The
gateway is the only container on both that network and an external one, so it
NATs the container to the internet and decides what the container may reach on
your host.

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
# Java
images/claude/java/run.sh --mounts ./config/examples/mounts.txt \
                          --ports  ./config/examples/ports.txt \
                          --env    ./config/examples/app.env

# Rust
images/claude/rust/run.sh --mount ~/code/my-crate:/workspace/crate --port 8080:8080

# Node
images/claude/node/run.sh --mount ~/code/app:/workspace/app --port 3000:3000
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

Pre-build images explicitly if you prefer (optional):

```bash
scripts/build.sh all        # gateway + base + java + rust + node
scripts/build.sh rust       # a single image (and its base)
```

## The language launchers

`images/claude/<lang>/run.sh` is a thin wrapper over the generic
`scripts/start.sh`; it selects the right image and attaches that language's
dedicated cache volume(s). Options accepted by all of them:

| Option | Meaning |
|---|---|
| `--mounts FILE` | File of `HOST:CONTAINER[:ro]` lines to bind-mount |
| `--mount H:C[:ro]` | A single bind mount (repeatable) |
| `--ports FILE` | File of `HOSTPORT:CLAUDEPORT[/proto]` to expose (host->agent) |
| `--port H:C[/proto]` | A single exposed port (repeatable) |
| `--host-services FILE` | File of `GWPORT:HOSTPORT[/proto][\|label]` (agent->host services) |
| `--env FILE` | App env file (`--env-file`) for the agent's tasks |
| `--name NAME` | Agent container name (default: `claude-agent`) |
| `--detach` | Run in the background instead of attaching interactively |

File formats are documented inline in `config/examples/`.

### Adding another language

Each image folder is self-contained. To add, say, Go:

1. `images/claude/go/Dockerfile` - `FROM claude-sandbox:latest`, install the
   toolchain, point its cache at a path under `/home/claude`.
2. `images/claude/go/run.sh` - copy an existing `run.sh`, set `--image
   "$GO_IMAGE"` and `--volume claude-go-cache:/home/claude/go/pkg/mod`.
3. Add `GO_IMAGE` + a `build_go` rule in `scripts/_lib.sh` (and a `go` case in
   `scripts/build.sh`).

Everything else - the interactive entrypoint, the firewall, persistence - is
inherited from the base.

## Authentication

Claude Code auth happens **interactively in the terminal**: run `claude` in the
container shell and complete the login flow once. It's stored on the
`claude-config` volume and reused on every later run - no API key needed.

The `--env` file is for **application** variables your tasks need
(`DATABASE_URL`, `SPRING_PROFILES_ACTIVE`, ...). They're injected into the
container and available in the shell. Don't put `ANTHROPIC_API_KEY` there.

## How isolation works

1. `claude-internal` is a plain bridge with IP masquerade disabled, and the
   container's default route is replaced with the gateway, so Docker gives the
   container no route to the internet (or your host) of its own. (It is
   deliberately *not* a Docker `--internal` network: on Docker Desktop/WSL2 that
   drops gateway-routed frames at the host bridge, breaking egress.)
2. Its only next hop is the gateway, which **NATs it to the public internet with
   no host/domain filtering** - so Claude Code, git, npm, cargo, etc. all reach
   the internet normally.
3. The gateway's firewall role is narrow and host-focused: the container may
   reach the **Docker host and private LAN ranges only on the ports you forward**
   with `--host-services`. Everything else toward the host/LAN is dropped, and
   IPv6 is dropped entirely. DNS is resolved by a plain forwarder on the gateway.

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

- **Expose agent ports (host->claude)** - `--ports` / `--port`, format
  `HOSTPORT:CLAUDEPORT[/proto]`. Reach a dev server the agent runs at
  `localhost:HOSTPORT`.
- **Allow specific host services (claude->host)** - `--host-services`, format
  `GWPORT:HOSTPORT[/proto][|label]`. This is the **only** way the container can
  reach your machine. Anything you don't list here is blocked, so e.g.
  `--host-services` with `5432:5432|postgres` lets the agent use your host's
  Postgres and nothing else.

  Inside the sandbox each service is reachable as `localhost:HOSTPORT`. For TCP
  this is a **real listener** on `127.0.0.1` (a `socat` proxy to the gateway), so
  it shows up in `ss -tlnp` / `lsof -i` and the port is obviously in use rather
  than silently NAT'd. The full list - with the labels above - is written to
  `/etc/claude-sandbox/host-services` (also pointed to by
  `$CLAUDE_SANDBOX_HOST_SERVICES`) and noted in the shell MOTD, so an agent finds
  it whether it probes sockets or reads context.

## Persistence - volumes, not bind mounts

State lives on **named Docker volumes**:

- `claude-config` -> `/home/claude/.claude` (`CLAUDE_CONFIG_DIR`): login,
  sessions, projects, settings. **Shared across all language sandboxes**, so
  you authenticate once.
- Per-language caches, each on **its own dedicated volume**, separate from the
  Claude config:
  - Java: `claude-java-m2` -> `~/.m2`, `claude-java-gradle` -> `~/.gradle`
  - Rust: `claude-rust-cargo` -> `~/.cargo/registry`
  - Node: `claude-node-npm` -> `~/.npm`

Named volumes are used (rather than host bind mounts) because Docker Desktop
manages their ownership cleanly, they're portable, and they keep managed agent
state separate from *your* code (which you bind-mount and want on the host).

`scripts/stop.sh` keeps all volumes. `scripts/stop.sh --purge` removes the
networks and every sandbox volume (you'll log in again afterwards).

## Why scripts + `docker run` (not Compose)

"Mount these dirs, expose these ports, attach these caches, then attach a
terminal" maps directly onto `docker run` arguments, and lets each language
launcher take mount/port files as parameters. A static Compose file would need
regenerating on every run to do the same.

## Security notes & limitations

- The container has **unrestricted internet egress** - this setup does not
  filter which external hosts the agent reaches. Its job is to keep the agent
  off your machine: the Docker host and private LAN are reachable only on the
  ports you forward with `--host-services`, and IPv6 is dropped.
- The Claude container holds `NET_ADMIN` only so its entrypoint can set the
  default route; the agent process runs unprivileged and the internal network
  has no path off-box except through the gateway. The gateway needs
  `NET_ADMIN`/`NET_RAW` for iptables/NAT.
- Bind-mounted directories are fully readable/writable by the agent unless you
  add `:ro`. Mount only what the task needs.

## Layout

```
.
|-- scripts/                 # shared engine (drives gateway + claude together)
|   |-- _lib.sh              # config & helpers
|   |-- build.sh             # build images
|   |-- start.sh             # generic launcher (docker run -it)
|   |-- shell.sh             # extra shell into a running container (docker exec)
|   `-- stop.sh              # stop (optionally --purge)
|-- config/
|   `-- examples/            # sample mounts / ports / host-services / app.env
|-- examples/                # ready-to-run launch examples (e.g. claude-here.sh)
`-- images/                  # each folder = a self-contained image + its scripts
    |-- gateway/             # NAT + port-forwarding firewall image
    |   |-- Dockerfile
    |   `-- entrypoint.sh
    `-- claude/
        |-- base/            # generic base (Node + Claude Code)
        |   |-- Dockerfile
        |   `-- entrypoint.sh
        |-- java/            # Dockerfile + run.sh
        |-- rust/            # Dockerfile + run.sh
        `-- node/            # Dockerfile + run.sh
```
