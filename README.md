# Claude Sandbox

Run the Claude Code agent in an isolated Docker container whose **only** route
to the internet is a separate **gateway** container acting as an egress
firewall. You connect into the agent over **SSH**, pick exactly which host
directories and ports it gets, and its login/session state survives restarts.

Built for **Docker Desktop** (macOS / Windows / Linux).

```
            +---------------- Docker Desktop ----------------+
  ssh ------|  localhost:2222 --> gateway --> claude:22       |
  (auto-    |                       |  (firewall)             |
   opened)  |   claude-internal <---+                         |
            |   (NO internet)   +----------+                  |
            |   +-----------+   | gateway  |  claude-external |
            |   |  claude   |-->| allowlist|--> internet      |
            |   | container |   +----------+   (allowlisted)  |
            |   +-----------+                                 |
            |   mounts: your dirs   volumes: ~/.claude, caches |
            +-------------------------------------------------+
```

The Claude container is on a Docker `internal` network with no route out. The
gateway is the only container on both that network and an external one, so all
egress passes through its default-deny firewall.

## Requirements

- Docker Desktop (with `docker` on your PATH)
- `ssh` / `ssh-keygen` (preinstalled on macOS/Linux; on Windows use Git Bash or
  WSL, which include OpenSSH)

No `make`, no Compose - everything is driven by shell scripts. After
downloading, make them executable once (or just call them with `bash <script>`):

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

Any of these boots the sandbox and drops you into an SSH session inside the
container. There, start the agent and log in the first time:

```bash
claude
# complete the login in your terminal; credentials persist on a volume
```

Reconnect later (the container keeps running) / stop it:

```bash
scripts/ssh.sh      # re-open the SSH session
scripts/stop.sh     # stop (keeps auth, sessions, caches)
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
| `--host-services FILE` | File of `GWPORT:HOSTPORT[/proto]` (agent->host services) |
| `--env FILE` | App env file (`--env-file`) for the agent's tasks |
| `--ssh-port N` | Host port for SSH (default `2222`) |
| `--name NAME` | Container name (run multiple sandboxes side by side) |
| `--no-open` | Start everything but don't auto-open SSH |

File formats are documented inline in `config/examples/`.

### Adding another language

Each image folder is self-contained. To add, say, Go:

1. `images/claude/go/Dockerfile` - `FROM claude-sandbox:latest`, install the
   toolchain, point its cache at a path under `/home/claude`.
2. `images/claude/go/run.sh` - copy an existing `run.sh`, set `--image
   "$GO_IMAGE"` and `--volume claude-go-cache:/home/claude/go/pkg/mod`.
3. Add `GO_IMAGE` + a `build_go` rule in `scripts/_lib.sh` (and a `go` case in
   `scripts/build.sh`).

Everything else - SSH, the firewall, persistence - is inherited from the base.

## Authentication

Claude Code auth happens **interactively in the terminal**: run `claude` in the
SSH session and complete the login flow once. It's stored on the
`claude-config` volume and reused on every later run - no API key needed.

The `--env` file is for **application** variables your tasks need
(`DATABASE_URL`, `SPRING_PROFILES_ACTIVE`, ...). They're injected into the
container and exported to SSH login shells. Don't put `ANTHROPIC_API_KEY` there.

## How isolation works

1. `claude-internal` is created with `--internal`, so Docker gives it no route
   to the internet.
2. The Claude container is on that network only; its entrypoint sets the
   gateway as default route and DNS server.
3. The gateway runs `dnsmasq` as the resolver and, for each domain in
   `config/allowlist.txt`, adds the resolved IPs to an `ipset` at lookup time.
4. The gateway's `iptables FORWARD` chain is default-DROP and accepts only
   traffic to IPs in that set (plus established connections). Raw-IP
   connections, non-allowlisted domains, and IPv6 are dropped.

`config/allowlist.txt` ships with the domains Claude Code needs plus common dev
tooling, and grouped (commented) sections for Maven/Gradle, cargo, and pnpm -
uncomment what your sandbox needs and re-run your launcher (it recreates the
gateway). Verify from the SSH session:

```bash
curl -s -o /dev/null -w '%{http_code}\n' https://api.anthropic.com/v1/models  # allowed
curl -s -o /dev/null -w '%{http_code}\n' --max-time 8 https://example.com      # times out
```

## Ports

All forwarding goes through the gateway, never directly to the isolated
container.

- **Expose agent ports (host->claude)** - `--ports` / `--port`, format
  `HOSTPORT:CLAUDEPORT[/proto]`. Reach a dev server the agent runs at
  `localhost:HOSTPORT`. (SSH itself is forwarded this way automatically.)
- **Reach host services (claude->host)** - `--host-services`, format
  `GWPORT:HOSTPORT[/proto]`. The agent connects to `10.100.0.2:GWPORT` (the
  gateway) and it's forwarded to your host (`host.docker.internal`).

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

"Mount these dirs, expose these ports, attach these caches, then SSH in" maps
directly onto `docker run` arguments, and lets each language launcher take
mount/port files as parameters. A static Compose file would need regenerating
on every run to do the same.

## Security notes & limitations

- Egress is an **allowlist by domain**. Hosts sharing a CDN/IP with an allowed
  domain may be incidentally reachable. Strong guardrail, not a defense against
  an adversary who already controls the agent.
- The Claude container holds `NET_ADMIN` only so its entrypoint can set the
  default route; the agent process runs unprivileged and the internal network
  has no internet path other than the gateway. The gateway needs
  `NET_ADMIN`/`NET_RAW` for iptables/ipset.
- SSH uses a generated key under `.ssh/` (gitignored) and key-only auth.
- Bind-mounted directories are fully readable/writable by the agent unless you
  add `:ro`. Mount only what the task needs.
- If `ipset` errors on startup, your Docker Desktop kernel may be missing the
  `ip_set` module - update Docker Desktop.

## Layout

```
.
|-- scripts/                 # shared engine (drives gateway + claude together)
|   |-- _lib.sh              # config & helpers
|   |-- build.sh             # build images
|   |-- start.sh             # generic launcher
|   |-- ssh.sh               # reconnect to a running sandbox
|   `-- stop.sh              # stop (optionally --purge)
|-- config/
|   |-- allowlist.txt        # allowed egress domains
|   `-- examples/            # sample mounts / ports / host-services / app.env
`-- images/                  # each folder = a self-contained image + its scripts
    |-- gateway/             # firewall image
    |   |-- Dockerfile
    |   `-- entrypoint.sh
    `-- claude/
        |-- base/            # generic base (Node + Claude Code + SSH)
        |   |-- Dockerfile
        |   |-- entrypoint.sh
        |   `-- sshd_config
        |-- java/            # Dockerfile + run.sh
        |-- rust/            # Dockerfile + run.sh
        `-- node/            # Dockerfile + run.sh
```
