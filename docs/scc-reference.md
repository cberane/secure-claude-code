# scc — full command reference

Every `scc` command, grouped exactly as `scc` groups them (the group names
and spellings all render from the one command table in
`scripts/scc.sh`, which stays the single source of truth — this reference
explains each entry; that table lists them). `docs/scc.md` is the shorter
overview; the topical docs listed per group go deeper.

For every command:

- `-h` works at any level: `scc egress -h` lists the group,
  `scc egress learn -h` shows that command's detail instead of running it,
  bare `scc` lists everything.
- **Lifecycle verbs accept trailing `VAR=value` arguments** and forward
  them to the make command line, where they override `.env`
  (`scc build ENGINE=podman`, `scc up FORCE=1`). Other groups read
  named options the same way (`DOMAIN=`, `KEY=`, `NAME=`, `PROJECT=`).
- `scc` runs on the **host only**, in user context — never inside the
  sandbox. Every command maps to one make target (the plumbing); the
  mapping is listed per command so you can trace it in the Makefile and
  in [DECISIONS.md](../DECISIONS.md).
- Commands marked **mutating** change sandbox/workspace state; the rest
  are read-only.

## start — session start

| Command | Plumbing | Mutating |
|---|---|---|
| `scc claude` | `make claude` | starts a session |
| `scc yolo` | `make yolo` | starts a session |
| `scc shell` | `make shell` | starts a session |

- **`scc claude`** — starts a Claude Code session in the sandbox for the
  *active workspace's* project. Before starting, the **split-start
  guard** checks the folder you typed it from: from the sandbox checkout
  or the mounted project (including nested repos) it starts; from
  anywhere else it refuses (exit 2, nothing started) and prints both
  paths plus the way out (`scc status`, `scc ws list`,
  `scc switch NAME`). One container stack mounts one project, so a
  session "started for" folder B would silently run the agent against
  the active project A — the guard refuses that instead of risking it.
- **`scc yolo`** — same, with `--dangerously-skip-permissions` pre-set:
  the agent skips permission prompts. The sandbox hardening (egress
  allowlist, git wrapper, read-only rootfs) stays in force; what changes
  is how much the agent asks before acting inside the workspace.
- **`scc shell`** — an interactive bash *without* an agent, in the same
  container and context the agent would get. Useful to inspect what the
  agent sees.

## run — the same verbs, group-prefixed

`scc run claude|yolo|shell|build|up|down|stop|restart` — identical to the
bare/session spellings (`scc run claude` = `scc claude`), kept so the
surface stays enumerable in help and completion. The lifecycle verbs
under `scc run` forward trailing `VAR=value` args the same way.

## lifecycle — sandbox build and state

| Command | Plumbing | Mutating |
|---|---|---|
| `scc build` | `make build` | builds images |
| `scc up` | `make up` | starts containers |
| `scc down` | `make down` | removes containers |
| `scc stop` | `make stop` | stops containers |
| `scc restart` | `make restart` | down + up |

- **`scc build`** — builds/rebuilds the sandbox images. After editing
  `sandbox/CLAUDE.md` or anything baked in, run this, then `scc doctor`.
- **`scc up`** — starts the stack in the background: the sandbox, the
  egress proxy and the dind sidecar. Compose would also build missing
  images on demand, but a surprise multi-minute build is better done
  deliberately with `scc build`.
- **`scc down`** — stops and removes containers, including nested
  sidecars' state containers. `scc stop` only stops.
- **`scc restart`** — down + up. **Caution:** this drops the dind
  sidecar and with it every nested container (Sail databases, mailpit,
  …). For an allowlist change use `scc egress reload` instead — it
  rebuilds only the proxy and keeps sessions alive.

## onboarding — first contact and diagnosis

| Command | Plumbing | Mutating |
|---|---|---|
| `scc init [~/path]` | `make preflight` → `add-workspace` → `gh-app` → `workspace` → `gh-token` | onboards a project |
| `scc status [~/path]` | `make status` | read-only |

- **`scc init <path>`** — the full onboarding walk: host preflight →
  register the repo-anchored workspace (`.secure-container/`) → create
  the per-project GitHub App (manifest flow, two browser clicks;
  skipped when already wired) → activate the workspace → mint a 1 h
  token → print the "start working" summary. Deliberately *not* init's
  business: building images (run `scc build` once on a new machine) and
  authentication (`/login` in the first session, or `ANTHROPIC_API_KEY`
  in `.env`). Idempotent; safe to re-run. Non-interactive contexts get
  the exact commands instead of prompts.
- **`scc status [<path>]`** — read-only feedback for a folder: onboarded
  or fresh, workspace registered/active and generated `.env` in sync,
  GitHub App wired and its token still valid, containers up, egress
  posture. Ends with one "next" line — usually `scc init`,
  `scc ws switch <name>`, or `scc claude`. No side effects.

## github — per-project automation

Details in [docs/github.md](github.md).

| Command | Plumbing | Mutating |
|---|---|---|
| `scc token` | `make gh-token` | mints a token |
| `scc renew` | `make gh-renew` | refresh loop |
| `scc gh app` | `make gh-app` | wires an App |
| `scc gh app-rescue KEY=<path> [APP_ID=<id>]` | `make gh-app-wire` | re-wires an App |

- **`scc token`** — mints a fresh 1 h project-scoped installation token
  and hands it to the host `gh`. Break-glass / manual use. Right before
  minting, `scope-hygiene.sh` repairs configs that would break token
  push (see docs/github.md, "What `scc token` repairs").
- **`scc renew`** — keeps the token fresh (~every 50 min) beside a
  running session for long work. The token's lifetime is one hour by
  design; `scc doctor`'s GitHub checks fail with 401 on a stale one and
  point here.
- **`scc gh app`** — creates + wires the per-project GitHub App (manifest
  flow, two browser clicks), `PROJECT=<path>` defaults to `$PWD`.
- **`scc gh app-rescue KEY=<pem> [APP_ID=<id>]`** — re-wires an App from
  an existing PEM key; the key file is required.

## egress — network posture

Details in [docs/egress.md](egress.md).

| Command | Plumbing | Mutating |
|---|---|---|
| `scc egress reload` | `make reload-egress` | rebakes proxy |
| `scc egress reload-images` | `make reload-images` | recreates dind guard |
| `scc egress reload-ingress` | `make reload-ingress` | recreates ingress |
| `scc egress reload-ports` | `make reload-ports` | recreates ingress + dind guard (HOST_PORTS chain) |
| `scc egress learn` | `make learn` | opens + logs egress |
| `scc egress learn-off` | `make learn-off` | closes + rebakes |
| `scc egress learned` | `make learned` | distills allowlist |
| `scc egress scope-off` / `scope-on` | `make scope-off` / `make scope-on` | machine-local override |
| `scc egress denied` | `make denied` | read-only |
| `scc egress allowlist` | (prints instructions) | read-only |

- **`scc egress reload`** — apply an allowlist edit by rebuilding only
  the proxy; sessions and nested containers survive. Prefer this over
  `scc restart` for any egress change. Per-project allowlist lives at
  `<project>/egress/allowlist.txt` with `# why` comments (machine-local,
  never committed).
- **`scc egress reload-images`** — recreate only the dind guard after an
  edit to `dind/images-allowlist.txt`; **`reload-ports`** — after a
  HOST_PORTS change (the whole generated chain, [docs/workspaces.md](workspaces.md));
  **`reload-ingress`** — after a manual ingress config change.
- **`scc egress learn`** — opens + logs ALL egress for one research pass
  (the signing key is removed while it is on, and doctor intentionally
  goes red). Gated: with language toolchains active, `confirm-learn`
  spells out the exposure and asks for a typed `yes`; with a GITHUB
  scope, it refuses outright (open proxy + live repo-write token is the
  one pairing the design never allows) and offers `scc egress
  scope-off`. `scc egress learn-off` leaves learning mode and rebakes
  the allowlist; `scc egress learned` distills the logged domains into a
  minimal `allowlist.txt` proposal.
- **`scc egress scope-off` / `scope-on`** — machine-local, temporary
  switch-off/restore of the active workspace's GITHUB scope (override in
  the active workspace env; the committed repo profile is never
  touched). Learning mode requires scope-off; `learn-off` offers the
  restore.
- **`scc egress denied`** — shows the domains the proxy has denied (since
  the last proxy restart). Read-only. Shortcut: bare `scc denied`.
- **`scc egress allowlist`** — prints where/how to edit the allowlist
  (it never edits for you). Shortcut spelling:
  `scc egress-reload` (old spelling) still maps to `reload`.

## workspace — project profiles

Details in [docs/workspaces.md](workspaces.md).

| Command | Plumbing | Mutating |
|---|---|---|
| `scc ws list` | `make workspaces` | read-only |
| `scc ws switch NAME=<name>` | `make workspace NAME=…` | activates |
| `scc ws new NAME=<name>` | `make new-workspace` | creates definition |
| `scc ws add PROJECT=<path>` | `make add-workspace` | registers workspace |
| `scc ws prune` | `make ws-prune` | removes stale definitions |
| `scc ws rm <name>` | `make ws-rm NAME=…` | removes one definition |

- **`scc ws list`** — definitions with the active one marked. Shortcut:
  `scc workspaces`.
- **`scc ws switch NAME=<name>`** — activates a definition: regenerates
  `.env` from it and applies the cheapest sufficient apply (learn-off,
  build, egress reload, restart, or learn — exactly what changed, each
  printed). Shortcut: `scc switch <name>`.
- **`scc ws new NAME=<name>`** — creates a machine-local definition;
  interactive interview version: `.claude/skills/new-workspace`.
- **`scc ws add PROJECT=<path>`** — registers a repo-anchored workspace
  for a project (`PROJECT=` defaults to `$PWD`), writing its
  `.secure-container/` definition. The committed counterpart of
  onboarding.
- **`scc ws prune`** — removes definitions whose project folder is gone;
  dry run without a tty, `FORCE=1` skips the prompt.
- **`scc ws rm <name>`** — removes ONE machine-local definition (asks
  which when omitted; the name is taken from the argument only, so an
  ambient `NAME` env var can never pick the deletion target; the
  project repo is untouched). `FORCE=1` skips the prompt.

## tls + signing — certificates and the commit key

Details in [docs/https.md](https.md) and [docs/signing.md](signing.md).

| Command | Plumbing | Mutating |
|---|---|---|
| `scc tls certs` | `make certificates` | (re)mints CA + certs |
| `scc tls cert DOMAIN=<name> [DIR=<sub>]` | `make cert` | mints one cert |
| `scc tls renew` | `make renew-certs` | re-mints project certs |
| `scc tls keygen` | `make keygen` | generates signing key |
| `scc tls rotate-key` | `make rotate-signing-key` | rotates signing key |
| `scc tls hooks` | `make install-hooks` | installs pre-commit hook |

- **`scc tls certs`** — (re)mint the local dev CA (host-only,
  name-constrained) and the project certificates. `scc tls cert
  DOMAIN=myapp.test [DIR=subdir]` — one short-lived leaf for one .test
  domain; `DIR=` overrides the target directory.
- **`scc tls renew`** — re-mints all project certs with fresh 3-day
  validity (deliberately short — enough to survive a weekend). Renewal
  is also automatic on build/up/session start.
- **`scc tls keygen`** — idempotent first-time provisioning of the
  dedicated commit-signing key (called automatically by
  `make up|claude|shell|yolo` when missing).
- **`scc tls rotate-key`** — rotates + re-wraps the signing key: the
  outgoing entry is bounded with `valid-before=`, the new one appended
  with `valid-after=`. The age clock comes from `key.meta → created_at`;
  doctor warns at 30 d (`SIGNING_KEY_WARN_DAYS`) and stops work at 45 d
  (`SIGNING_KEY_MAX_DAYS`; the `SIGNING_KEY_ENFORCE=false` override
  exists, don't leave it set).
- **`scc tls hooks`** — installs the secret-blocking pre-commit hook into
  this repo (docs/signing.md).

## inspect — state and diagnosis

| Command | Plumbing | Mutating |
|---|---|---|
| `scc doctor` | `make doctor` | self-tests; read-only |
| `scc ps` | `make ps` | read-only |
| `scc logs` | `make logs` | read-only |
| `scc df` | `make df` | read-only |

- **`scc doctor`** — the full hardening self-test, host + container. It
  asserts the egress policy, the dind image allowlist, the git wrapper,
  commit trailer rejection, signing, and the GitHub token model — which
  is why it is also the PR gate (`scc doctor` fully green) and why it
  goes red *on purpose* in learning mode. Stale-session artifacts (an
  old 1 h token, a scope marker) fail individual checks and each fails
  with its fix line (`scc renew`, `scc ws switch NAME=…`, …).
- **`scc ps`** — containers, outer **and** the ones nested inside dind.
- **`scc logs`** — follow proxy/dind/ingress logs.
- **`scc df`** — disk usage on the host *and* inside the nested dind
  daemon (invisible to plain `docker system df`); see
  [docs/troubleshooting.md](troubleshooting.md) for what removes what.

## maintenance — disk and teardown

| Command | Plumbing | Mutating |
|---|---|---|
| `scc maintain prune` | `make prune` | safe |
| `scc maintain prune-build` | `make prune-build` | host build cache |
| `scc maintain prune-dind` | `make prune-dind` | dind-internal |
| `scc maintain clean` | `make clean` | containers + local images |
| `scc maintain clean-dind` | `make clean-dind` | whole nested image store |
| `scc maintain distclean` | `make distclean` | destructive |

- **`prune`** — dangling images on the host (safe). **`prune-build`** —
  host build cache, often the largest item. **`prune-dind`** — stopped
  containers + dangling images inside dind.
- **`clean`** — removes containers + local images.
  **`clean-dind`** — the whole nested image store, but keeps your Claude
  login (unlike `distclean`).
- **`distclean`** — removes everything including volumes and logins;
  you will need `/login` again. [docs/troubleshooting.md](troubleshooting.md)
  lists the gentle alternatives first.

## meta

| Command | Notes |
|---|---|
| `scc` (bare) / `scc -h` / `scc help` | full grouped help — every spelling |
| `scc <command> -h` | detail view for that command instead of running it |
| `scc version` | prints scc's version and the repo path it is installed from |
| `scc completion [bash\|zsh]` | prints the tab-completion script to stdout; covers `scc` only; you wire it into your rc yourself ($SHELL auto-detects) |

## Plumbing map (scc → make)

Maintainer's trace table — every scc entry-point down to the make target
it calls (all in the Makefile, the implementation in `scripts/`):

| scc | make target |
|---|---|
| `claude` / `run claude` | `claude` |
| `yolo` / `run yolo` | `yolo` |
| `shell` / `run shell` | `shell` |
| `build` / `run build` | `build` |
| `up` / `run up` | `up` |
| `down` / `run down` | `down` |
| `stop` / `run stop` | `stop` |
| `restart` / `run restart` | `restart` |
| `init` | `preflight` → `add-workspace` → `gh-app` → `workspace` → `gh-token` |
| `status` | `status PROJECT=…` |
| `token` / `gh token` | `gh-token` |
| `renew` / `gh renew` | `gh-renew` |
| `gh app` | `gh-app` |
| `gh app-rescue` | `gh-app-wire` |
| `egress reload` / `egress-reload` | `reload-egress` |
| `egress reload-images` / `reload-ingress` / `reload-ports` | `reload-images` / `reload-ingress` / `reload-ports` |
| `egress learn` / `learn-off` / `learned` | `learn` / `learn-off` / `learned` |
| `egress scope-off` / `scope-on` | `scope-off` / `scope-on` |
| `egress denied` / `denied` | `denied` |
| `egress allowlist` | — (prints instructions) |
| `ws list` / `workspaces` | `workspaces` |
| `ws switch NAME=x` / `switch x` | `workspace NAME=…` |
| `ws new NAME=` | `new-workspace NAME=…` |
| `ws add PROJECT=` | `add-workspace PROJECT=…` |
| `ws prune` | `ws-prune` |
| `ws rm NAME` | `ws-rm NAME=…` |
| `tls certs` | `certificates` |
| `tls cert DOMAIN=` | `cert DOMAIN=…` |
| `tls renew` | `renew-certs` |
| `tls keygen` | `keygen` |
| `tls rotate-key` | `rotate-signing-key` |
| `tls hooks` | `install-hooks` |
| `doctor` / `inspect doctor` | `doctor` |
| `ps` / `logs` / `df` | `ps` / `logs` / `df` |
| `maintain prune` / `prune-build` / `prune-dind` | `prune` / `prune-build` / `prune-dind` |
| `maintain clean` / `clean-dind` / `distclean` | `clean` / `clean-dind` / `distclean` |
