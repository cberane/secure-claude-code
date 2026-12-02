# Intent: scc copy precision, command reference, recipes (confirmed 2026-11-20)

- **Outcome:** Three deliverables. (1) Script hint/output precision pass —
  user-facing hints valid and paste-able; in *comments*, `make` is kept
  where it names the real plumbing target a maintainer traces through,
  and is replaced by the scc spelling only where it names what the user
  should run. (2) `docs/scc-reference.md` — every `scc_table` command,
  grouped as scc groups them, with a detailed per-command explanation
  (what it does, when to use it, what it touches, which plumbing it maps
  to). (3) `docs/recipes.md` — new-user stories "you are in situation X →
  run Y", ordered by journey (fresh machine → first project → daily loop
  → trouble). `docs/scc.md` stays the overview and links both; README
  indexes both.
- **User:** new users onboarding to the sandbox (reference, recipes) and
  the project maintainer reading script source (plumbing trace survives
  in comments).
- **Why now:** scc just landed as the front-end (PR #10); docs are
  topically split with no complete command reference and no
  situation-first entry point, and script copy still names pre-scc
  spellings.
- **Success:** every user-facing hint in scripts is valid and
  paste-able; every `scc_table` command has a detailed entry; a stuck
  new user finds their situation in recipes.md and lands on a working
  command without reading five topical docs; the maintainer can trace
  every scc front-end down to its make target from the comments.
- **Constraint:** `scc_table` in `scripts/scc.sh` stays the single source
  of truth for spellings — the reference renders around it and topical
  docs are linked, not absorbed. Signed conventional commits; no command
  behavior changes; machine-local policy files untouched.
- **Out of scope:** changing command behavior, banner redesign, absorbing
  the topical docs (egress.md, github.md, https.md, …) into the
  reference, and any `make` target that has no scc equivalent
  (`make doctor`, `make update-sandbox-skills`).
