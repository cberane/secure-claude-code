# Workspaces — named per-project profiles

Switching between projects used to mean hand-editing `.env` (change
`PROJECTS_DIR`, adjust `TOOLCHAINS`, remember which scc commands to run) —
error-prone and easy to leave half-applied. Workspaces make that a single
command:

```sh
scc ws switch NAME=my-laravel-app
```

A **workspace** is one `.env`-worth of per-project settings stored as
`workspaces/<name>.env`. On switch, `.env` is regenerated from
`workspaces/common.env` + the workspace file, and the delta is applied
with the cheapest sufficient action — nothing, an egress reload, a
restart, or a rebuild.

## Quickstart

```sh
scc ws new NAME=my-laravel-app           # creates the definition (seeded from your current .env)
$EDITOR workspaces/my-laravel-app.env    # set PROJECTS_DIR, TOOLCHAINS, ...
scc ws switch NAME=my-laravel-app        # generate .env + build/restart as needed
scc claude                               # work
```

```sh
scc ws list                              # list definitions, active one marked
scc ws prune                             # remove definitions whose project folder is gone
                                         # (dry run without a tty; FORCE=1 skips the prompt)
scc ws rm NAME=x                         # remove ONE definition (asks which if NAME is empty;
                                         # FORCE=1 skips the prompt; project repo untouched)
scripts/workspace.sh current             # active workspace + sync status
scripts/workspace.sh sync [name]         # one-line .env sync verdict (exit 1 when stale)
scc status [~/projects/<repo>]           # same, folded into the per-project overview
```

Prune never touches `common`/`secrets`, definitions whose folder still
exists, or the **active** workspace — even when its folder is gone (the
generated `.env` still references it; `scc switch <other>` first). It also
removes orphaned allowlist fragments (`<name>.allowlist.txt` without a
matching definition). Repo-anchored definitions lose nothing when pruned:
the profile travels with the repo in `.secure-container/`, so
`scc init <path>` re-registers if the folder returns.

`ws rm` removes only machine-local files (`workspaces/<name>.env` and its
allowlist fragment) — the project repo's committed `.secure-container/` is
never touched, and the **active** workspace is refused (switch away
first). Both commands name-check candidates exactly like `ws list` shows
them: `common`/`secrets` are unreachable by construction.

**One project path, one definition.** Registering a path that already has
a workspace under a different name is refused as a duplicate (`scc ws add`
and `scc ws new` both guard this); re-running `scc add`/`scc init` with
the same path and name is idempotent — it reports "nothing to do" instead
of failing.

The first `scc ws new` also creates `workspaces/common.env` with
the settings shared by every workspace (engine, UID/GID, git identity,
model backend) and `workspaces/secrets.env` for API keys. Everything under
`workspaces/` is machine-local and gitignored, exactly like `.env` itself.

## Repo-anchored workspaces (preferred)

A workspace definition is mostly project-truth — which belongs in the
repo, not in a machine-local sidecar that dies with the machine. For any
git checkout, prefer:

```sh
scc ws add PROJECT=~/projects/<repo>   # WS=<custom-name> optional
```

The first call seeds a committed `.secure-container/` folder in the
project repo (README.md, `workspace.env` with TOOLCHAINS/EGRESS and the
optional GITHUB_* scope, docs at [docs/github.md](github.md)) — review,
adjust and commit it. The machine-local `workspaces/<name>.env` then holds
only a reference (`SECURE_PROJECT_PATH=<abs path>`) plus machine-only
overrides (memory limits etc.); secrets stay in `workspaces/secrets.env`,
as always. A lost machine or a fresh clone is recovered by the same one
`scc ws add` command — the configuration itself traveled with the repo.

Merge order (later wins): `common.env` → `<repo>/.secure-container/
workspace.env` → `<name>.env` → `secrets.env`. `PROJECTS_DIR` derives from
`SECURE_PROJECT_PATH` (the checkout IS the mounted `/workspace`).
`PROJECTS_DIR=/home/you/projects/my-project` as-is works too; a per-project
egress file (`<project>/egress/allowlist.txt`) can exist for either model.

`scc ws new` remains for local-only scratch workspaces (no repo).

## Files

| File | Role |
|---|---|
| `workspaces/common.env` | Shared settings, merged first |
| `workspaces/<name>.env` | Per-workspace settings — wins on duplicate keys |
| `workspaces/secrets.env` | **API keys and other secrets** — merged LAST, wins over everything; gitignored, created with mode 600 |
| `workspaces/<name>.allowlist.txt` | Optional: extra egress domains for this workspace only |
| `.workspace` | Name of the active workspace |
| `.env` | **Generated** — header records source workspace + checksum |
| `egress/allowlist.workspace.txt` | Generated copy of the active workspace's allowlist fragment, baked into the proxy |

`workspaces/secrets.env` exists so keys survive every switch and
regeneration of `.env`: definitions are merged into `.env` on each switch,
so a key pasted into `.env` directly (or into a definition file) is
guaranteed to be lost or committed eventually. Put relay/registry keys
there only — e.g. `ANTHROPIC_AUTH_TOKEN=…` for the Ollama Cloud relay
(docs/setup.md, "Base URL relay").

`.env` stays the single interface the Makefile and compose read — nothing
else in the sandbox changed. But it is now a build product: **edit the
workspace files, not `.env`**. The switch refuses to clobber a hand-edited
`.env` (checksum mismatch) until you fold the edit into the definition —
or override once with `FORCE=1 scc ws switch NAME=<name>`.

A pre-existing hand-written `.env` is preserved as `.env.pre-workspaces`
on the first switch.

## What a switch does

`scripts/workspace.sh switch` always rebuilds the images (cache hits make
this seconds) and recreates exactly the containers the definition touched —
the running environment stays in sync with the definition, not heuristics:

| Change | Action |
|---|---|
| Anything | `scc build` — always (cache hits are quick) |
| Nothing effective | `scc up` — recreates only containers whose definition changed (nothing was running → only the build runs) |
| Workspace allowlist fragment | `scc egress reload` (proxy only; sessions keep running) |
| `HOST_PORTS` | `scc egress reload-ports` (recreates the ingress and the dind guard; ports are declared in the workspace — see below) |
| `PROJECTS_DIR` / `DIND_MEM_LIMIT` | recreate of the affected containers via `scc up` (only when running; a changed `DIND_MEM_LIMIT` recreates the dind sidecar and with it its nested containers) |
| `TOOLCHAINS` | `scc restart` (full teardown+start — only changed profile membership needs orphan cleanup; the dind sidecar dies with it) |
| `EGRESS` posture | `scc egress learn` / `scc egress learn-off` (see below) |

BuildKit caches image layers per `TOOLCHAINS` value, so switching between
combinations you have built before is a cache-hit retag — seconds, not a
full rebuild.

If a session (`claude-session`) is running and the switch would recreate
it (the definition changed at all — any applied value counts), it asks
before killing it. A `TOOLCHAINS` change additionally tears down dind and
every nested container (databases, mailpit, ...). `WS_ACK=yes` skips the
prompt for automation.

## Host-reachable ports: `HOST_PORTS`

A workspace may declare further ports the host publishes (loopback-only,
inbound-only — the sandbox has no outbound path through them):

```sh
# workspaces/<name>.env (or .secure-container/workspace.env)
HOST_PORTS=3000,8899
```

`scc ws switch` validates the list and regenerates the whole chain:

- `compose.ingress.yml` — the generated ingress service, publishing the
  pre-wired set (`8080 5173 5432 8025 8443`) **plus** the declared ports,
  `127.0.0.1`-bound only.
- `ingress/host-ports.cfg` — per-port haproxy listens (session first,
  dind backup, mirroring the pre-wired 8080).
- `dind/host-ports.cfg` — per-port 1:1 pass-throughs on the dind guard,
  so apps published inside dind on those ports are reachable from the
  host at the same port.

Refused at switch time: duplicates, ports below 1024, and pre-wired
ports — `1025 3000 3306 6379 7700 8000-8100 9000 9200 11211` are already
forwarded inside the dind chain, `8080 5173 5432 8025 8443` are already
published, `2375/2376` is the docker API. Those work without an entry;
listing one dies with a pointer to the pre-wired port.

Inside the container, the list rides the generated `.env` into the
session environment: the agent checks `printenv HOST_PORTS` and binds its
dev server to `0.0.0.0:<one of the listed ports>` (sandbox/CLAUDE.md
documents this). Doctor check 38 asserts the generated chain matches the
declaration. Apply with `scc egress reload-ports` after a manual
regeneration; the switch does it automatically.

The manual three-file recipe (ingress bind + override port + dind
forward, `scc egress reload-ingress`) still works as a
[machine-local alternative](../docker-compose.override.example.yml).

## Research workspaces: `EGRESS=learning`

A workspace may declare its egress posture:

```sh
# workspaces/research.env
PROJECTS_DIR=/home/you/projects/scratch
TOOLCHAINS=
EGRESS=learning
```

`EGRESS=learning` routes through the **existing** learning mode
(`scc egress learn` / `scc egress learn-off`, [docs/egress.md](egress.md)): egress is
open but logged, the signing key is removed from sessions, and doctor goes
red while active. Switching *to* such a workspace enters learning mode
(with its usual confirmation gate when toolchains are enabled); switching
*away* runs `scc egress learn-off` first, so a hardened workspace can never
inherit a leftover open proxy. There is deliberately **no** separate
"open egress" mode — see DECISIONS.md.

Pairing `EGRESS=learning` with empty `TOOLCHAINS` is the intended research
setup: slim image, no package managers, open-but-logged egress.

## Per-workspace egress domains

Projects often need a few extra domains (an API the app talks to, a
tile server, ...). Instead of editing the machine-global
`egress/allowlist.txt`, put them next to the workspace:

```
# workspaces/my-laravel-app.allowlist.txt
.api.stripe.com
.maptiler.com
```

The fragment is baked into the proxy on switch and disappears again when
you switch to a workspace without one. `scc denied` shows what got
blocked when curating the list.

## Consistency checking

`scc doctor` gains host-side check **26** whenever `.workspace` exists:
the generated `.env` must match its checksum and name the active
workspace, and the `.learning-mode` marker must agree with the declared
`EGRESS` posture. A red 26 almost always means "rerun
`scc ws switch NAME=<active>`".

One input is normalized instead of guarded: a `GITHUB_REPO` entry ending
in `.git` (copied from the clone URL, e.g. by hand) is stripped directly
in the sources — `scc ws switch` repairs it, says so, and continues
(check 37; docs/github.md "What `scc token` repairs"). Everything else a
switch would find inconsistent still fails the switch.
