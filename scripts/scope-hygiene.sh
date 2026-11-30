#!/usr/bin/env bash
# scope-hygiene.sh — pre-mint repairs for the GITHUB scope (docs/github.md).
# `scc token` runs this right before minting: it catches configs that would
# break token auth once the sandbox session starts, and offers a Y/N fix for
# each. Without a terminal nothing is modified — findings print as a list
# with the manual fix for each.
#
#   1. GITHUB_REPO entries ending in .git — rewritten to repo names. The
#      mint API call is immune (it strips the suffix), but anything comparing
#      the URL path against the raw entry (older sandbox images, doctor 33)
#      breaks on it. Sources fixed: the repo-anchored workspace.env and
#      workspaces/<name>.env; then .env is regenerated via
#      `scripts/workspace.sh switch`. In hand-managed (legacy, no .workspace)
#      setups .env is the only config — it is fixed directly.
#   2. github.com remotes using ssh — rewritten to https. The installation
#      token rides ONLY on HTTPS (credential helper `credential.<url>`
#      config, SSH transport never authenticates): an ssh remote looks
#      configured but can never push.
#   3. github.com remotes OUTSIDE the scope — WARN only. Pushing them will
#      be blocked by design; widening the scope is a mint-step/GitHub-side
#      decision, never a local rewrite.
#
# Exit 0 in all fix paths; only findings are reported. Test entry:
#   SCC_ROOT=/tmp/fake-root source scripts/scope-hygiene.sh && run_hygiene
# (real run: `scc token` → mint-github-token.sh mint → this script.)
set -u

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="${SCC_ROOT:-$(cd "$script_dir/.." && pwd)}"

env_get() { # env_get <file> <VAR> — last assignment wins, quotes stripped
    [ -f "$1" ] || return 0
    sed -n "s/^$2=//p" "$1" | tail -1 | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'$/\1/"
}
say()  { printf 'hygiene: %s\n' "$*" >&2; }

interactive() { [ -t 0 ] || [ -r /dev/tty ]; }

ask() { # ask <question> — Y/N, default No; false when not a terminal
    local a
    if ! interactive; then
        say "not a terminal — fix NOT applied: $1"
        return 1
    fi
    printf 'hygiene: %s [y/N] ' "$1" >&2
    # stdin may be consumed by the caller's loop (process substitution); the
    # tty is always the right place for an interactive yes/no.
    if [ -t 0 ]; then read -r a; else read -r a < /dev/tty; fi
    [ "${a:-}" = y ] || [ "${a:-}" = Y ]
}

normalize() { # normalize <owner/name[.git]?> -> owner/name
    local s="${1%/}"     # one trailing slash ("git@github.com:owner/")
    s="${s%.git}"        # then the .git suffix
    printf '%s\n' "$s"
}

in_scope() { # in_scope <owner/name> — against the (normalized) GITHUB_REPO
    local r want
    want="$(normalize "$1")"
    for r in ${REPOS//,/ }; do
        [ "$want" = "$(normalize "$r")" ] && return 0
    done
    return 1
}

# --- fix 1: .git suffix in GITHUB_REPO ------------------------------------
fix_dotgit() {
    local f fixed=0 name=""
    local sources=()
    if [ -f "$repo_root/.workspace" ]; then
        name="$(cat "$repo_root/.workspace" 2>/dev/null)" || name=""
        # .env itself is NOT touched: it is regenerated (and edit-guarded);
        # only the merge-chain sources are rewritten, switch then replaces it.
        [ -n "$(env_get "$repo_root/.env" SECURE_PROJECT_PATH)" ] &&
            sources+=("$(env_get "$repo_root/.env" SECURE_PROJECT_PATH | sed "s|~|$HOME|")"/.secure-container/workspace.env)
        [ -n "$name" ] && sources+=("$repo_root/workspaces/$name.env")
    else
        sources+=("$repo_root/.env")   # legacy hand-managed setup: .env is the config
    fi
    for f in ${sources[@]+"${sources[@]}"}; do
        [ -f "$f" ] || continue
        grep -q '^GITHUB_REPO=.*\.git' "$f" || continue
        if ask "GITHUB_REPO in $(basename "$f") uses a .git suffix — strip it?"; then
            sed -i -e '/^GITHUB_REPO=/s/\.git,/,/g;/^GITHUB_REPO=/s/\.git$//' "$f"
            fixed=1
            say "stripped .git from GITHUB_REPO in $f"
        fi
    done
    [ "$fixed" = 1 ] || return 0
    if [ -n "$name" ]; then
        say "regenerating .env (scripts/workspace.sh switch $name)"
        if ! "$repo_root/scripts/workspace.sh" switch "$name" >&2; then
            say "WARNING: .env regeneration failed — fixing .env directly instead"
            sed -i -e '/^GITHUB_REPO=/s/\.git,/,/g;/^GITHUB_REPO=/s/\.git$//' "$repo_root/.env"
        fi
    fi
    return 0
}

# --- fix 2/3: remotes -----------------------------------------------------
# Match a remote URL as a github.com SSH URL (scp-style, ssh://, optional
# :port) → REPO_PATH=<owner/name, .git stripped>. The separator is REQUIRED
# (a "/" after the ssh:// host, a ":" for scp-style) so look-alike hosts
# (github.com.evil) never match. Non-matches (https, foreign hosts) return 1.
ssh_repo_of() { # ssh_repo_of <url>
    local re='^(ssh://([^@/]+@)?github\.com(:[0-9]+)?/(.+)|git@github\.com:(.+))$'
    [[ "$1" =~ $re ]] || return 1
    local rest="${BASH_REMATCH[4]:-${BASH_REMATCH[5]}}"
    rest="${rest%%\?*}"
    REPO_PATH="$(normalize "$rest")"
    [ -n "$REPO_PATH" ]
}

remote_hygiene() {
    local proj name url out new_url
    proj="$(env_get "$repo_root/.env" SECURE_PROJECT_PATH)"
    [ -n "$proj" ] || return 0
    proj="${proj/#\~/$HOME}"
    [ -d "$proj/.git" ] || { say "no .git in $proj — skipping remote checks"; return 0; }
    while read -r name url; do
        [ -n "${name:-}" ] || continue
        if ssh_repo_of "$url"; then
            if in_scope "$REPO_PATH"; then
                new_url="https://github.com/$REPO_PATH.git"
                if ask "remote '$name' is ssh ($url) — gh tokens are HTTPS-only; switch to $new_url?"; then
                    if git -C "$proj" remote set-url "$name" "$new_url"; then
                        say "remote '$name' switched to https"
                    else
                        say "FAILED to switch remote '$name' — run: git -C $proj remote set-url $name $new_url"
                    fi
                fi
            else
                say "NOTE: ssh remote '$name' ($url) is INSIDE github.com but OUTSIDE the GITHUB scope ($REPOS) — pushes there will be blocked; widen the scope on GitHub, not locally"
            fi
        elif printf '%s' "$url" | grep -Eq '^https?://([^@/]+@)?github\.com/'; then
            out="${url#*github.com/}"; out="${out%%\?*}"; out="${out%.git}"; out="${out%/}"
            if ! in_scope "$out"; then
                say "NOTE: remote '$name' ($url) is OUTSIDE the GITHUB scope ($REPOS) — pushes there will be blocked by proxy and token"
            fi
        fi
    done < <(git -C "$proj" remote -v 2>/dev/null | awk '$3 == "(fetch)" {print $1, $2}')
    return 0
}

run_hygiene() {
    REPOS="$(env_get "$repo_root/.env" GITHUB_REPO)"
    [ -n "$(env_get "$repo_root/.env" GITHUB_APP_ID)" ] && [ -n "$REPOS" ] || return 0
    fix_dotgit
    REPOS="$(env_get "$repo_root/.env" GITHUB_REPO)"   # re-read: fix 1 may have changed it
    remote_hygiene
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    run_hygiene
fi
