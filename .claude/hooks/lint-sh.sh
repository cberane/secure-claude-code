#!/usr/bin/env bash
# PostToolUse hook (Write|Edit): lint shell files the instant they change.
# Runs the exact CI shellcheck (pinned v0.10.0 image + this repo's
# .shellcheckrc policy) on the edited file only, and feeds findings back to
# the editor via decision:block so errors are fixed now, not at push time.
# Non-shell targets, non-repo files and docker-less environments all opt out
# silently: a hook must never stand in the way of the edit itself.
set -u

payload="$(cat)"
f="$(printf '%s' "$payload" | jq -r '.tool_input.file_path // .tool_response.filePath // empty' 2>/dev/null)"
[ -n "$f" ] || exit 0
case "${f##*.}" in sh) ;; *) exit 0 ;; esac
[ -f "$f" ] || exit 0

repo="$(git -C "$f" rev-parse --show-toplevel 2>/dev/null)" || repo=""
if [ -n "$repo" ]; then
    rel="${f#"$repo"/}"
    run_args=(docker run --rm -v "$repo:/mnt:ro" koalaman/shellcheck:v0.10.0 "$rel")
else
    dir="$(dirname "$f")"
    run_args=(docker run --rm -v "$dir:/mnt:ro" koalaman/shellcheck:v0.10.0 "${f##*/}")
    rel="${f##*/}"
fi

out="$("${run_args[@]}" 2>&1)"
rc=$?
if [ "$rc" = 125 ] && [ -n "$(command -v shellcheck 2>/dev/null || true)" ]; then
    out="$(shellcheck "$f" 2>&1)"
    rc=$?
fi

if [ "$rc" -ne 0 ] && [ -n "$out" ]; then
    # Cap the feedback: a huge finding dump is worse than the head of it.
    printf '%s' "$out" | head -c 4000 | jq -Rns \
        --arg f "$f" '{decision: "block",
                      reason: ("shellcheck findings in \($f) — fix before continuing:\n" + .)}'
fi
exit 0
