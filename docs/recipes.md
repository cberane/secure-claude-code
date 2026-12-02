# scc — recipes: you are in situation X

The situation-first entry point. Every recipe is a real state of the
system and the shortest correct path out of it; entries link the
detailed explanation in [docs/scc-reference.md](scc-reference.md) and the
topical docs. Ordered by journey: set up once → work daily → move
between projects → adjust the network → fix what broke.

## First contact

**You are on a fresh machine with a fresh clone of this repo. The sandbox
images don't exist yet.**
→ Run `scc build` once, deliberately — a controlled, visible build. Don't
start a session first: compose would build on demand inside your first
session, which is a poor way to find out ([scc-reference.md](scc-reference.md)).

**You have a project and want to work on it through the sandbox.**
→ `cd ~/projects/<repo>` and run `scc init` — it walks preflight →
workspace registration → GitHub App → activation → token, then prints
the "start working" summary. Re-running it later is safe.
Not init's business: auth goes through `/login` in the first session
(or `ANTHROPIC_API_KEY` in `.env`) — see [docs/setup.md](setup.md).

**You're unsure what state a folder is in (onboarded? active? token
fresh?).**
→ `scc status` in that folder. Reading is free; it ends with the one
"next" command that closes the gap.

## Every day

**You want to start working.**
→ `scc claude`. If the agent should stop asking for every action:
`scc yolo` (the sandbox hardening stays — only the prompting changes).
To look around without an agent: `scc shell`.

**Your environment should be rebuilt after editing sandbox rules**
(e.g. `sandbox/CLAUDE.md`), or after a version bump.
→ `scc build`, then `scc doctor` — several doctor checks assert the
behavior those rules describe.

**You need a build flag passed through — `ENGINE=podman`, say.**
→ `scc build ENGINE=podman`. Trailing `VAR=value` args go to the make
command line and override `.env` (an exported env var would not).

## Between projects

**You want to switch to another registered project.**
→ `scc ws list` finds the name, `scc switch <name>` activates it
(regenerates `.env`, applies only what changed). One stack mounts one
project at a time.

**You tried `scc claude` from a different project's folder and it
refused.**
→ That's the split-start guard — a session "started for" folder B would
silently run the agent against the mounted project A. Follow the
refusal's own list: `scc status`, then `scc ws list` /
`scc switch NAME`, then run again. Global commands (`scc build`,
`scc status`, `scc doctor`, egress/tls) don't need a folder and work
from anywhere.

**You registered a new project and want its workspace.**
→ `scc init ~/projects/<new>` (registers + activates + wires), or just
register it for later: `scc ws add PROJECT=~/projects/<new>`.

**A workspace definition is stale — you moved the project or changed
toolchains.**
→ Edit `workspaces/<name>.env`, then `scc ws switch NAME=<name>` to
re-apply ([docs/workspaces.md](workspaces.md)).

**A definition points at a folder that's gone, or you want one removed.**
→ `scc ws prune` (dry run without a tty; `FORCE=1` skips the prompt)
cleans up definitions whose project folder disappeared;
`scc ws rm <name>` removes one (the project repo itself is untouched).

## The network

**The agent says a domain is unreachable / a package manager can't
install.**
→ `scc denied` shows the proxy's recent denials. If it should be
allowed: edit `<project>/egress/allowlist.txt` (with a `# why` comment
per domain — every entry is a potential exfiltration channel), then
`scc egress reload` — only the proxy rebuilds, sessions survive.
`scc egress allowlist` prints where to edit what.

**A nested docker image pull fails inside the sandbox.**
→ The dind guard has its own list: `dind/images-allowlist.txt` in **this
repo** (machine-local, seeded from the template — unlike the egress
allowlist there is no per-project fragment). Add the image reference,
then `scc egress reload-images`.

**One research pass needs the wide internet, ephemerally.**
→ `scc egress learn`. Know what it does: the signing key is removed and
doctor intentionally goes red; with language toolchains active it asks
you to confirm the wider blast radius; with a GITHUB scope it refuses
(open proxy + live repo-write token never pair) and offers
`scc egress scope-off`. Afterwards: `scc egress learned` distills the
log into a minimal allowlist proposal, `scc egress learn-off` restores
the hardened posture ([docs/egress.md](egress.md)).

**You temporarily turned a scope off for learning mode.**
→ `scc egress learn-off` offers the restore; otherwise
`scc egress scope-on` puts it back (machine-local override only — the
committed profile never changed).

## Certificates and the signing key

**A project needs a new `.test` domain with valid HTTPS.**
→ `scc tls cert DOMAIN=<name>.test` — a 3-day leaf signed by the local
dev CA (leafs are short-lived by design; hosts-entry steps: the skill
`.claude/skills/setup-https-in-project`). Existing project certs
expired: `scc tls renew`.

**A session starts with a yellow warning about signing-key age — or
refuses commits past the age limit.**
→ `scc tls rotate-key`. Warning at 30 days, enforcement at 45; rotation
never deletes the old key (deleting it would un-verify every commit it
signed) — [docs/signing.md](signing.md).

## Something's stuck

**`scc doctor` is red.**
→ Read the failing checks' fix lines first — each names its own fix
(`scc renew`, `scc ws switch NAME=…`, …). Common non-failures: a stale
1 h GitHub token (401) fixed by `scc renew`; leftover state from an
older session. Learning mode is red *by design*.

**A GitHub token expired mid-session (401 from `gh` or doctor).**
→ `scc renew` beside the running session, or `scc token` for a fresh
mint. Tokens live one hour by design.

**Disk is filling up.**
→ `scc df` first — host *and* the nested dind daemon. Then the gentle
ladder: `scc maintain prune` → `prune-build` → `prune-dind`; the full
table including what each removes is in
[docs/troubleshooting.md](troubleshooting.md).

**The sandbox itself is broken** (won't start, state confused).
→ `scc maintain clean`, then `scc build` and `scc up`. `scc maintain
distclean` is the last resort — it removes volumes and logins, you'll
need `/login` again.

**The agent wrecked the project.**
→ On the host, in `$PROJECTS_DIR`: `git status` → `git restore` /
`git reset --hard origin/<branch>`. That is the whole accepted blast
radius.

**Commits from the sandbox are unsigned or rejected.**
→ Signing is automatic (read-only key mount; the commit-msg hook
rejects Co-Authored-By trailers by design). If doctor's key checks fail:
`scc tls keygen` first, `scc tls rotate-key` for an old key; never
disable the checks as a "fix" — `SIGNING_KEY_ENFORCE=false` is an
emergency override, not a state ([docs/signing.md](signing.md)).
