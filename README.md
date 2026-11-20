# Hardened Claude Code Sandbox

## What is this for?

Claude Code does its best work when it can act autonomously — edit, run,
install, test — without a permission prompt before every step: YOLO mode
(`--dangerously-skip-permissions`). But an agent with free rein on your
machine has everything you have: SSH keys, cloud tokens, browser sessions,
your home directory, your LAN. One mistake, or one prompt injection hidden
in a README, package, or web page the agent reads, turns that into
exfiltration or worse.

This sandbox exists so you can grant that autonomy anyway. The agent runs
in a container built so the worst possible outcome is bounded and known:
the **maximum possible damage is the loss of the one mounted project
directory** — nothing beyond that.¹ Projects live in git and are pushed
from the host, so even that damage is recoverable.

The container has no credentials, no host network, no docker socket, a
read-only rootfs, and exactly one way out: an allowlist egress proxy. Git
pushes/pulls happen only on the host; commits inside are signed with a
dedicated signing-only key. Every claimed property is asserted by
`scc doctor`.

¹ With the optional docker-in-docker toolchain enabled, its sidecar runs
`privileged` inside a user namespace — escaping it to the host additionally
requires a kernel/userns vulnerability. Details:
[docs/architecture.md](docs/architecture.md).

## Prerequisites

- **Linux host or Windows + WSL2** (macOS is not supported — host scripts
  are GNU-only).
- Docker Engine with compose plugin **≥ 2.24**, or rootless podman.
- `make`, `bash`, `jq`, `ssh-keygen`, `git`.

Preflight verifies all of this with actionable messages — it runs inside
`scc init` and automatically before every build/start.

## Getting started

```sh
cp .env.example .env      # set PROJECTS_DIR, UID/GID, git identity
make install-scc          # install the scc CLI (user-local) — the one make command you need
scc build                 # build the sandbox images
scc claude                # start here; switch to scc yolo once it feels right
```

From here on, everything runs through **`scc`** — the user-facing CLI:
bare `scc` lists every command (bare `scc gh` shows just that group,
`scc <anything> -h` never guesses). [docs/scc.md](docs/scc.md) is the
overview, [docs/scc-reference.md](docs/scc-reference.md) the full
reference, and [docs/recipes.md](docs/recipes.md) the situation-first
guide. Every `scc` command also exists as a `make` target —
that layer is what CI and the repo's own skills use.

The three ways into the sandbox — same container, same hardening, they
differ only in what runs inside:

| Command | Runs | Permission prompts |
|---|---|---|
| `scc claude` | Claude Code, normal mode | Yes — the agent asks before commands/edits, like on a bare host |
| `scc yolo` | Claude Code with `--dangerously-skip-permissions` | **None — full autonomy.** The mode this sandbox was built for: the container makes it safe to grant |
| `scc shell` | plain bash, no agent | n/a — poke around, run builds, inspect the environment yourself |

`scc init ~/projects/<repo>` onboards a project in one walk: preflight,
workspace registration, per-project GitHub App, token — `scc status`
tells you exactly where any folder stands. `scc claude` is the sensible
first run (login, look around); switch to `scc yolo` for real work —
inside this sandbox the "dangerously" is bounded by the container, not
by your machine.

First run walks you through two one-time steps:

1. A **signing-only** SSH key is generated on the host; register it at
   your forge as a *Signing Key* (not authentication).
2. Authenticate Claude Code: `ANTHROPIC_API_KEY` in `.env`, or run
   `/login` once inside (open the printed URL in your host browser).

Then verify the hardening:

```sh
scc doctor                # 19 hardening checks + toolchain function checks
```

## Daily use in one table

| Where | What |
|---|---|
| Container (`scc claude` / `scc yolo`) | edit, build, test, `git add`, `git commit` (auto-signed) |
| Host | `git push` / `pull` / `fetch`, allowlist edits, key rotation |

When the agent needs anything host-only (a push, a new egress domain, a
new dind image), it stops and prints a `HOST ACTION REQUIRED` box with the
exact command. Run it, tell the agent to continue.
[docs/workflow.md](docs/workflow.md) has the full protocol.

## Documentation

| Doc | Contents |
|---|---|
| [docs/architecture.md](docs/architecture.md) | Threat model, trust boundaries, what doctor proves |
| [docs/setup.md](docs/setup.md) | Prerequisites, `.env` reference, authentication, local overrides |
| [docs/workflow.md](docs/workflow.md) | Daily workflow, HOST ACTION REQUIRED protocol, reload targets, visibility |
| [docs/workspaces.md](docs/workspaces.md) | Named per-project profiles: one-command switching of PROJECTS_DIR, toolchains, egress |
| [docs/egress.md](docs/egress.md) | The allowlist proxy, common pitfalls, and learning mode for research |
| [docs/github.md](docs/github.md) | Project-scoped GitHub automation: per-project App, 1h tokens, gh-renew |
| [docs/signing.md](docs/signing.md) | Commit signing, key rotation, the exfiltration trade-off |
| [docs/https.md](docs/https.md) | Local HTTPS: name-constrained dev CA, 3-day project certs, browser trust |
| [docs/toolchains.md](docs/toolchains.md) | php/python/docker toolchains, dind, image-pull control, host ingress |
| [docs/podman.md](docs/podman.md) | Rootless podman differences |
| [docs/scc.md](docs/scc.md) | The scc CLI: one-command onboarding, grouped commands | — the daily entry point |
| [docs/scc-reference.md](docs/scc-reference.md) | Every scc command explained, with the scc → make plumbing map | — the full reference |
| [docs/recipes.md](docs/recipes.md) | "You are in situation X, the solution is Y" recipes for new users | — start here when stuck |
| [docs/skills.md](docs/skills.md) | Skill-sets in the sandbox: remote sources, update flow, conflict policy |
| [docs/troubleshooting.md](docs/troubleshooting.md) | Recovery, disk management, common first-run errors |
| [DECISIONS.md](DECISIONS.md) | Why it is built this way (ADR-style rationale) |

Contributing: [CONTRIBUTING.md](CONTRIBUTING.md) · Vulnerabilities:
[SECURITY.md](SECURITY.md)

## Status & license

Unofficial project, not affiliated with or endorsed by Anthropic.
"Claude Code" is an Anthropic product; this repo only packages a hardened
environment around it.

[MIT](LICENSE)
