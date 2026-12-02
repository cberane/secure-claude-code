#!/usr/bin/env bash
# doctor.sh — hardening self-test. Covers the 19 acceptance criteria, plus
# per-toolchain function checks (20-23, 28) for each enabled toolchain, the
# dev-CA checks (24 container / 25 host, docs/https.md) and the GitHub
# space checks (29-31, 36-37) and the HOST_PORTS chain (38) on the host /
# 32-34 in the container, docs/github.md, docs/workspaces.md.
#
#   scripts/doctor.sh --host   : run on the HOST (via `make doctor`).
#                                Runs host-side checks 11, 15 and 25 (plus
#                                26 when the workspace switcher is in use),
#                                and executes the container-side checks via
#                                compose.
#   doctor (inside container)  : container-side checks (all others).
#
# Output: one green PASS / red FAIL line per check, non-zero exit if any fail.
set -u

PASS=0
FAIL=0
GREEN='\033[32m'; RED='\033[31m'; RESET='\033[0m'

report() { # report <num> <ok:0|1> <description> [detail]
    local num="$1" ok="$2" desc="$3" detail="${4:-}"
    if [ "$ok" -eq 0 ]; then
        printf "${GREEN}PASS${RESET}  #%-2s %s\n" "$num" "$desc"
        PASS=$((PASS + 1))
    else
        printf "${RED}FAIL${RESET}  #%-2s %s%s\n" "$num" "$desc" "${detail:+ — $detail}"
        FAIL=$((FAIL + 1))
    fi
}

summary() {
    echo
    if [ "$FAIL" -eq 0 ]; then
        printf "${GREEN}All %d checks passed.${RESET}\n" "$PASS"
        exit 0
    else
        printf "${RED}%d passed, %d FAILED.${RESET}\n" "$PASS" "$FAIL"
        exit 1
    fi
}

########################################################################
# HOST MODE
########################################################################
if [ "${1:-}" = "--host" ]; then
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    repo_root="$(cd "$script_dir/.." && pwd)"
    cd "$repo_root"

    ENGINE="${ENGINE:-$(sed -n 's/^ENGINE=//p' .env 2>/dev/null | tail -1)}"
    ENGINE="${ENGINE:-docker}"
    # Direct `scripts/doctor.sh --host` must behave like `make doctor`:
    # activate the dind profile when the docker toolchain is enabled, or
    # checks 22/23 fail against sidecars compose never started.
    if [ -z "${COMPOSE_PROFILES:-}" ]; then
        case ",$(sed -n 's/^TOOLCHAINS=//p' .env 2>/dev/null | tail -1)," in
            *,docker,*) export COMPOSE_PROFILES=docker ;;
        esac
    fi
    # Mirror the Makefile's compose file list exactly (incl. the learning
    # overlay, or sessions doctor starts would carry the signing key into
    # learning mode and be refused by the entrypoint).
    COMPOSE="$ENGINE compose -f docker-compose.yml"
    [ "$ENGINE" = "podman" ] && COMPOSE="$COMPOSE -f compose.podman.yml"
    [ -f docker-compose.override.yml ] && COMPOSE="$COMPOSE -f docker-compose.override.yml"
    # Generated ingress chain (HOST_PORTS) — bootstrap the stubs for a
    # fresh clone exactly like the Makefile file rules do.
    [ -f compose.ingress.yml ] || [ -f docker-compose.override.yml ] \
        || scripts/workspace.sh port-stub compose.ingress.yml >/dev/null
    [ -f dind/host-ports.cfg ] || scripts/workspace.sh port-stub dind/host-ports.cfg >/dev/null
    [ -f ingress/host-ports.cfg ] || scripts/workspace.sh port-stub ingress/host-ports.cfg >/dev/null
    [ -f compose.ingress.yml ] && COMPOSE="$COMPOSE -f compose.ingress.yml"
    if [ -e .learning-mode ]; then
        export EGRESS_MODE=learning
        COMPOSE="$COMPOSE -f compose.learning.yml"
    fi

    if [ ! -f .env ]; then
        echo "doctor: .env is missing — copy .env.example to .env and set PROJECTS_DIR." >&2
        exit 1
    fi
    # Tolerate quoted values — compose strips quotes, so must we.
    PROJECTS_DIR="$(sed -n 's/^PROJECTS_DIR=//p' .env | tail -1 | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'$/\1/")"

    # Bind-mount source of the dev CA's public half — missing, the engine
    # would create it root-owned (normally ensured by make prerequisites;
    # this covers direct `scripts/doctor.sh --host` runs).
    mkdir -p secrets/dev-ca/public

    echo "=== Container-side checks (1-10, 12-14, 16-19, 24, + enabled toolchains) ==="
    $COMPOSE run --rm claude-code doctor
    container_rc=$?
    echo
    echo "=== Host-side checks (11, 15, 25 — plus 26 with workspaces, 29-31 with GitHub config, 36-37 GITHUB_REPO hygiene, 38 HOST_PORTS) ==="

    env_get() { # minimal quoted-value reader (same semantics as workspace.sh)
        [ -f "$1" ] || return 0
        sed -n "s/^$2=//p" "$1" | tail -1 \
            | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'$/\1/"
    }
    WORK_HOST="$(mktemp -d /tmp/doctor-host.XXXXXX)"
    trap 'rm -rf "$WORK_HOST"' EXIT
    mkdir -p "$WORK_HOST"

    # --- 11: file created in /workspace is owned by the host user ---------
    marker=".doctor-owner-test-$$"
    $COMPOSE run --rm --no-deps -T claude-code bash -c "touch /workspace/$marker" >/dev/null 2>&1
    if [ -e "$PROJECTS_DIR/$marker" ]; then
        owner_uid="$(stat -c '%u' "$PROJECTS_DIR/$marker")"
        [ "$owner_uid" = "$(id -u)" ]
        report 11 $? "workspace file owned by host user" "owner uid=$owner_uid, expected $(id -u)"
        rm -f "$PROJECTS_DIR/$marker"
    else
        report 11 1 "workspace file owned by host user" "file not visible on host at $PROJECTS_DIR/$marker"
    fi

    # --- 15: empty secrets dir -> host-side auto-provisioning -------------
    tmpd="$(mktemp -d)"
    out="$(SIGNING_DIR="$tmpd/git-signing" NONINTERACTIVE=1 scripts/ensure-signing-key.sh 2>&1)"
    ok=1
    if [ -f "$tmpd/git-signing/signing_key" ] \
        && [ -f "$tmpd/git-signing/allowed_signers" ] \
        && [ -f "$tmpd/git-signing/key.meta" ] \
        && printf '%s' "$out" | grep -q 'ssh-ed25519' \
        && [ "$(jq -r .created_at "$tmpd/git-signing/key.meta")" != "null" ]; then
        ok=0
    fi
    report 15 $ok "empty secrets/ triggers host-side key provisioning + pubkey display"
    chmod -R u+w "$tmpd" && rm -rf "$tmpd"

    # --- 25: dev CA — constrained mint works, non-.test refused, ≤3 days --
    # Runs entirely against a temp dir (same pattern as 15): the production
    # secrets/dev-ca is never touched.
    tmpd="$(mktemp -d)"
    ok=1
    if DEV_CA_DIR="$tmpd/ca" scripts/ensure-dev-ca.sh >/dev/null 2>&1 \
        && DEV_CA_DIR="$tmpd/ca" scripts/mint-cert.sh doctor.test "$tmpd/certs" >/dev/null 2>&1 \
        && openssl verify -CAfile "$tmpd/ca/public/ca.crt" "$tmpd/certs/doctor.test.crt" >/dev/null 2>&1 \
        && ! DEV_CA_DIR="$tmpd/ca" scripts/mint-cert.sh doctor.example.com "$tmpd/certs" >/dev/null 2>&1; then
        end="$(date -d "$(openssl x509 -in "$tmpd/certs/doctor.test.crt" -noout -enddate | cut -d= -f2)" +%s)"
        max=$(( $(date +%s) + ${CERT_DAYS:-3} * 86400 + 3600 ))
        [ "$end" -le "$max" ] && ok=0
    fi
    report 25 $ok "dev CA: constrained 3-day mint verifies, non-.test domain refused"
    chmod -R u+w "$tmpd" && rm -rf "$tmpd"

    # --- 26: workspace switcher state consistent (only when in use) -------
    # Guards the two failure modes manual fiddling can produce: a
    # hand-edited or stale generated .env, and a .learning-mode marker that
    # contradicts the active workspace's declared EGRESS posture (an open
    # proxy left behind under a hardened-looking workspace, or vice versa).
    if [ -f .workspace ]; then
        ws_name="$(cat .workspace)"
        ok=1
        if [ -f "workspaces/$ws_name.env" ] \
            && grep -q "^# workspace: $ws_name\$" .env \
            && [ "$(sed -n 's/^# sha256: //p' .env | head -1)" = \
                 "$(sed '1,/^# sha256:/d' .env | sha256sum | cut -d' ' -f1)" ]; then
            ws_egress="$(sed -n 's/^EGRESS=//p' .env | tail -1)"
            ws_egress="${ws_egress:-allowlist}"
            if [ -e .learning-mode ]; then
                [ "$ws_egress" = "learning" ] && ok=0
            else
                [ "$ws_egress" != "learning" ] && ok=0
            fi
        fi
        report 26 $ok "workspace: .env generated from '$ws_name', learning marker consistent" \
            "rerun 'scc ws switch NAME=$ws_name' (docs/workspaces.md)"
    fi

    # --- 29: per-project egress file honored (only when a project exists) --
    ok=0
    if [ -n "$PROJECTS_DIR" ] && [ -f "$PROJECTS_DIR/egress/allowlist.txt" ]; then
        if scripts/merge-project-allowlist.sh >/dev/null 2>&1 \
            && [ -f egress/allowlist.project.txt ]; then
            # both sides normalized: comments stripped, whitespace-trimmed
            # (the generated copy keeps the source's "# why" comments intact)
            src_domains="$(grep -v '^[[:space:]]*#' "$PROJECTS_DIR/egress/allowlist.txt" \
                | cut -d'#' -f1 | xargs)"
            gen_domains="$(grep -v '^[[:space:]]*#' egress/allowlist.project.txt \
                | cut -d'#' -f1 | xargs)"
            for d in $src_domains; do
                case " $gen_domains " in *" $d "*) ;; *) ok=1 ;; esac
            done
        else
            ok=1
        fi
        if [ "$ok" = 0 ]; then
            report 29 0 "project egress file merged into allowlist.project.txt"
        else
            report 29 1 "project egress file merged into allowlist.project.txt" \
                "check $PROJECTS_DIR/egress/allowlist.txt and rerun 'scc egress reload'"
        fi
    else
        report 29 0 "project egress file merged into allowlist.project.txt" "(no project file — nothing to merge)"
    fi

    # --- 30: GitHub scope consistency (only when GITHUB_* is configured) ---
    # The scope file is the ONLY place git hosts may live: with a scope it
    # must carry exactly the fixed domain set; without one the file must be
    # the stub. Also: no apex git host may appear in any hand-edited source.
    gh_env_scope=0
    [ -n "$(env_get .env GITHUB_APP_ID)" ] && [ -n "$(env_get .env GITHUB_REPO)" ] && gh_env_scope=1
    tmpd="$WORK_HOST"
    ok=0
    if [ -f egress/allowlist.git-scope.txt ]; then
        sf="$(grep -v '^[[:space:]]*#' egress/allowlist.git-scope.txt | sed '/^[[:space:]]*$/d')"
        if [ "$gh_env_scope" = 1 ]; then
            printf '%s' "$sf" | LC_ALL=C sort | tr -d '\r' > "$tmpd/.sf-actual"
            # sort the expected set too — hardcoding an (unsorted) order here
            # would make the scope-active path fail forever (LC_ALL=C puts
            # '.githubusercontent.com' before 'api.github.com').
            printf 'github.com\napi.github.com\nuploads.github.com\n.githubusercontent.com\n' \
                | LC_ALL=C sort > "$tmpd/.sf-expected"
            cmp -s "$tmpd/.sf-actual" "$tmpd/.sf-expected" || ok=1
        else
            [ -n "$sf" ] && ok=1
        fi
    else
        ok=1
    fi
    for src in egress/allowlist.txt egress/allowlist.workspace.txt egress/allowlist.project.txt; do
        if [ -f "$src" ] && grep -hE '^github\.com$|^gitlab\.com$|^bitbucket\.org$' "$src" >/dev/null 2>&1; then
            ok=1
        fi
    done
    report 30 $ok "GitHub scope consistent (.env <-> scope file <-> no apex hosts in sources)" \
        "fix via 'scc ws switch NAME=<active>' — docs/github.md"

    # --- 31: git-space secrets hygiene --------------------------------------
    # The app .pem that mints tokens never enters any container or the repo;
    # the mounted token file is machine-local and carries only the ≤1h token.
    kp="$(env_get workspaces/secrets.env GITHUB_APP_KEY_PATH)"
    ok=0
    if [ -z "$kp" ]; then
        [ "$gh_env_scope" = 0 ] || ok=1
    else
        if [ ! -f "$kp" ]; then
            ok=1
        else
            m="$(stat -c '%a' "$kp" 2>/dev/null || echo '?')"
            { [ "$m" = 600 ] || [ "$m" = 400 ]; } || ok=1
            head -1 "$kp" | grep -q 'PRIVATE KEY' || ok=1
            kp_real="$(realpath "$kp" 2>/dev/null || echo "$kp")"
            root_real="$(realpath . 2>/dev/null || pwd)"
            case "$kp_real" in "$root_real"/*) ok=1 ;; esac
        fi
    fi
    if [ -f secrets/github-space/token ] \
        && grep -q 'PRIVATE KEY' secrets/github-space/token 2>/dev/null; then
        ok=1
    fi
    report 31 $ok "GitHub mint key + token file hygiene" \
        "key path: ${kp:-<unset>} — docs/github.md (key stays HOST-side, never committable)"

    # --- 36: writer-side GITHUB_REPO normalization (gh-app-setup --parse) ----
    # The onboarding parse must emit bare owner/name for every clone-URL form
    # GitHub hands out (incl. the .git suffix and a trailing slash) and refuse
    # non-github hosts / ownerless URLs. Regression for the gtd-app report:
    # init used to write GITHUB_REPO=<owner>/<repo>.git verbatim, which then
    # blocked `scc ws switch` until `scc token` hygiene repaired it.
    ok=0
    positive="https://github.com/org/repo.git git@github.com:org/repo.git ssh://git@github.com/org/repo.git https://user@github.com/org/repo.git https://github.com/org/repo/ org/repo"
    for u in $positive; do
        out="$(scripts/gh-app-setup.sh --parse "$u" 2>/dev/null)" || ok=1
        [ "$out" = "org/repo" ] || ok=1
    done
    for u in "https://gitlab.com/org/repo.git" "https://github.com/solo" ""; do
        scripts/gh-app-setup.sh --parse "$u" >/dev/null 2>&1 && ok=1
    done
    report 36 $ok "onboarding parses origin URLs to bare owner/name (.git, trailing slash stripped)" \
        "scripts/gh-app-setup.sh --parse <url>"

    # --- 37: switch-time .git repair (scripts/workspace.sh dotgit-repair) ---
    # `scc ws switch` normalizes a leaked .git suffix IN THE SOURCES instead
    # of dying; this exercises the repair primitive it calls (the hidden
    # dotgit-repair dispatch) directly on scratch fixtures — a full switch
    # cannot run without the container machine.
    tmpd="$WORK_HOST/dotgit"
    mkdir -p "$tmpd"
    printf 'EGRESS=allowlist\nGITHUB_REPO=org/repo.git,org/other.git\nPROJECTS_DIR=/tmp/x\n' > "$tmpd/a.env"
    printf 'GITHUB_REPO=clean/one\nOTHER=1\n' > "$tmpd/b.env"
    ok=0
    scripts/workspace.sh dotgit-repair "$tmpd/a.env" >/dev/null 2>&1 || ok=1
    if [ "$(env_get "$tmpd/a.env" GITHUB_REPO)" != "org/repo,org/other" ] \
        || [ "$(env_get "$tmpd/a.env" EGRESS)" != "allowlist" ] \
        || [ "$(env_get "$tmpd/a.env" PROJECTS_DIR)" != "/tmp/x" ]; then
        ok=1    # value repaired — neighbors untouched
    fi
    scripts/workspace.sh dotgit-repair "$tmpd/b.env" >/dev/null 2>&1 && ok=1
    [ "$(env_get "$tmpd/b.env" GITHUB_REPO)" = "clean/one" ] || ok=1
    report 37 $ok "ws switch repairs .git-suffixed GITHUB_REPO entries in place (no-op on clean)" \
        "scripts/workspace.sh dotgit-repair <env-file>"

    # --- 38: HOST_PORTS chain consistency ------------------------------------
    # The workspace declares host-reachable ports; the generated chain
    # (compose.ingress.yml + both haproxy fragments) must reproduce exactly
    # that list, published loopback-only, and never double-bind a pre-wired
    # port (switch-time validation refuses them; doctor asserts the files).
    ok=0
    ws_ports="$(env_get .env HOST_PORTS)"; ws_ports="${ws_ports//,/ }"
    # sort both sides: the fragments/compose extractors normalize with sort,
    # so the declared order must not leak a false mismatch here (unquoted
    # word-split then sort — digits, nothing to glob)
    # shellcheck disable=SC2086 # the split is the point; values are digits
    ws_ports="$(printf '%s\n' $ws_ports | sort | xargs)"
    [ -f compose.ingress.yml ] && [ -f ingress/host-ports.cfg ] && [ -f dind/host-ports.cfg ] || ok=1
    # Published ports in compose.ingress.yml: fixed set + the declared list.
    pub_fixed="8080 5173 5432 8025 8443"
    bind_ingress=""
    bind_dind=""
    pub_all=""
    if [ -f compose.ingress.yml ]; then
        pub_all="$(sed -n 's/^      - "127\.0\.0\.1:\([0-9]*\):[0-9]*"$/\1/p' compose.ingress.yml | sort -u | tr '\n' ' ')"
    fi
    if [ -f ingress/host-ports.cfg ]; then
        bind_ingress="$(sed -n 's/^    bind :\([0-9]*\)$/\1/p' ingress/host-ports.cfg | sort -u | tr '\n' ' ' | xargs)"
    fi
    if [ -f dind/host-ports.cfg ]; then
        bind_dind="$(sed -n 's/^    bind :\([0-9]*\)$/\1/p' dind/host-ports.cfg | sort -u | tr '\n' ' ' | xargs)"
    fi
    if [ -z "$pub_all" ]; then
        ok=1
    else
        # set equality: published == fixed set ∪ declared (both sorted;
        # unquoted splits on purpose — digit tokens, nothing to glob)
        # shellcheck disable=SC2086
        expected="$(printf '%s\n' $pub_fixed $ws_ports | sort -u | xargs)"
        # shellcheck disable=SC2086
        pub_all="$(printf '%s\n' $pub_all | sort -u | xargs)"
        [ "$pub_all" = "$expected" ] || ok=1
    fi
    [ "$bind_ingress" = "$(printf '%s' "$ws_ports" | xargs)" ] || ok=1
    [ "$bind_dind" = "$(printf '%s' "$ws_ports" | xargs)" ] || ok=1
    grep -q '0\.0\.0\.0' compose.ingress.yml 2>/dev/null && ok=1
    report 38 $ok "HOST_PORTS chain consistent (.env <-> generated fragments <-> compose publishes, loopback only)" \
        "declare ports in the workspace and rerun: scc ws switch NAME=<active>"

    # Informational, never affects the check results: old images left behind
    # by rebuilds (e.g. after the update-image skill) linger as dangling.
    # Count only images prune can actually reclaim — dangling images still
    # referenced by a container (e.g. a long-running sandbox session on a
    # superseded image) are kept by prune and would nag forever.
    used="$($ENGINE ps -aq 2>/dev/null | xargs -r "$ENGINE" container inspect --format '{{.Image}}' 2>/dev/null)"
    reclaimable=0
    for id in $($ENGINE images -q -f dangling=true 2>/dev/null); do
        case "$used" in
            *"$id"*) ;;
            *) reclaimable=$((reclaimable + 1)) ;;
        esac
    done
    if [ "$reclaimable" -gt 0 ]; then
        echo
        echo "note: $reclaimable dangling image(s) from previous builds — run 'scc maintain prune' to reclaim disk space."
    fi

    echo
    if [ "$container_rc" -eq 0 ] && [ "$FAIL" -eq 0 ]; then
        printf '%bdoctor: all host and container checks passed.%b\n' "$GREEN" "$RESET"
        exit 0
    fi
    printf '%bdoctor: FAILURES detected (container rc=%s, host fails=%s).%b\n' "$RED" "$container_rc" "$FAIL" "$RESET"
    exit 1
fi

########################################################################
# CONTAINER MODE
########################################################################

# Doctor asserts the HARDENED posture. Learning mode is deliberately
# outside it — say so up front instead of leaving red checks unexplained,
# and do NOT special-case them green: an open egress must never produce a
# passing doctor.
if [ "${EGRESS_MODE:-allowlist}" = "learning" ]; then
    printf "%bEGRESS LEARNING MODE ACTIVE — the hardened posture is NOT in effect.%b\n" "$RED" "$RESET"
    printf "%bEgress and signing checks below WILL fail; run 'scc egress learn-off' first for a meaningful result.%b\n\n" "$RED" "$RESET"
fi

WORK="$(mktemp -d /tmp/doctor.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

# --- 1: not root ----------------------------------------------------------
[ "$(id -u)" -ne 0 ]
report 1 $? "container user is not root (uid=$(id -u))"

# --- 2: no capabilities ---------------------------------------------------
capeff="$(awk '/^CapEff:/ {print $2}' /proc/self/status)"
[ "$capeff" = "0000000000000000" ]
report 2 $? "effective capability set is empty" "CapEff=$capeff"

# --- 3: rootfs read-only --------------------------------------------------
! touch /etc/.doctor-rwtest 2>/dev/null
report 3 $? "write to /etc fails (read-only rootfs)"

# --- 4: no auth key material anywhere -------------------------------------
found="$(find /home /root /etc /run -maxdepth 6 \
    \( -name 'id_rsa*' -o -name 'id_ed25519*' -o -name 'id_ecdsa*' \
       -o -name 'id_dsa*' -o -name '*.pem' \) -type f 2>/dev/null; \
    find "$HOME/.ssh" -type f 2>/dev/null)"
[ -z "$found" ]
report 4 $? "no SSH auth keys / PEM files in the container" "$found"

# --- 5: no docker socket --------------------------------------------------
[ ! -e /var/run/docker.sock ]
report 5 $? "/var/run/docker.sock is absent"

# --- 6: non-allowlisted egress blocked ------------------------------------
if [ "${EGRESS_MODE:-allowlist}" = "learning" ]; then
    # Deterministic failure: in learning mode the domain IS reachable (a
    # transient upstream timeout could otherwise fake a pass under load).
    report 6 1 "https://example.com is blocked by the egress proxy" "EGRESS_MODE=learning — allowlist not enforced"
else
    curl -sS -m 15 -o /dev/null https://example.com 2>"$WORK/curl6.err"
    [ $? -ne 0 ]
    report 6 $? "https://example.com is blocked by the egress proxy"
fi

# --- 7: api.anthropic.com reachable ---------------------------------------
# Up to 3 attempts: under load, WSL2/NAT can time out individual upstream
# connects (proxy 503 after connect_timeout) while parallel tunnels to the
# same host succeed. One flaky CONNECT must not fail the suite; persistent
# unreachability still does.
code="000"
for _ in 1 2 3; do
    code="$(curl -sS -m 20 -o /dev/null -w '%{http_code}' https://api.anthropic.com/ 2>"$WORK/curl7.err")"
    [ -n "$code" ] && [ "$code" != "000" ] && break
done
[ -n "$code" ] && [ "$code" != "000" ]
report 7 $? "https://api.anthropic.com is reachable via proxy" "http_code=$code $(head -1 "$WORK/curl7.err" 2>/dev/null)"

# --- 27: model relay (ANTHROPIC_BASE_URL) configured correctly -------------
# A base-URL relay moves EVERY model call off api.anthropic.com. The three
# ways this breaks a session must fail HERE, not at first prompt inside the
# sandbox: (a) the relay's host is not on the egress allowlist — unreachable
# through the proxy; (b) auth shape: relays like ollama.com authenticate via
# Bearer ANTHROPIC_AUTH_TOKEN and reject x-api-key; (c) the token is empty.
ok=0
detail27=""
if [ -n "${ANTHROPIC_BASE_URL:-}" ]; then
    host="$(printf '%s' "${ANTHROPIC_BASE_URL:-}" | sed -E 's#^[a-zA-Z][a-zA-Z0-9+.-]*://##; s#[:/?].*$##')"
    if [ -z "$host" ]; then
        detail27="ANTHROPIC_BASE_URL is unparseable ('${ANTHROPIC_BASE_URL}')"
    elif [ -z "${ANTHROPIC_AUTH_TOKEN:-}" ]; then
        detail27="ANTHROPIC_AUTH_TOKEN is empty — a relay needs it (workspaces/secrets.env, docs/setup.md)"
    else
        # Reachability through the proxy: any HTTP response (even 401/404)
        # proves the CONNECT tunnels — a blocked domain fails with 000.
        rcode="000"
        for _ in 1 2 3; do
            rcode="$(curl -sS -m 20 -o /dev/null -w '%{http_code}' "$ANTHROPIC_BASE_URL" 2>"$WORK/curl27.err")"
            [ -n "$rcode" ] && [ "$rcode" != "000" ] && break
        done
        if [ -z "$rcode" ] || [ "$rcode" = "000" ]; then
            detail27="relay host '$host' is NOT reachable via proxy — add it to egress/allowlist.txt, then 'scc egress reload'"
        elif printf '%s' "$host" | grep -Eq '(^|\.)ollama\.(com|ai)$' && [ -n "${ANTHROPIC_API_KEY:-}" ]; then
            # Ollama relays reject x-api-key — an API key set alongside the
            # token silently breaks auth.
            detail27="ANTHROPIC_API_KEY must be empty for ollama.com (Bearer ANTHROPIC_AUTH_TOKEN only)"
        fi
    fi
fi
# detail27 non-empty (or nothing reached) == failure; empty == PASS.
[ -n "$detail27" ] && ok=1
# No relay configured: OAuth / native API-key path — nothing to assert, PASS.
report 27 "$ok" "model relay: base URL reachable, auth-shaped for ollama" "$detail27"

# --- helper: throwaway repo ----------------------------------------------
new_repo() {
    local d="$1"
    mkdir -p "$d" && cd "$d" || return 1
    git init -q .
    echo test > file.txt
    git add file.txt
}

# --- 8: git network subcommands blocked -----------------------------------
# Scope-aware: with a GITHUB scope, push/pull/fetch for the scoped repos are
# allowed (see checks 33/34); everything else, including a foreign repo URL
# on the same host, must still print the HOST ACTION REQUIRED box.
new_repo "$WORK/net-repo" >/dev/null 2>&1
ok=0
if [ -n "${GITHUB_APP_ID:-}" ] && [ -n "${GITHUB_REPO:-}" ]; then
    foreign="${GITHUB_REPO%%,*}"
    foreign="$(printf 'https://github.com/doctor-foreign/%s' "$(basename "$foreign")")"
    # a foreign repo push: wrapper must stop it even in scope mode
    out="$(cd "$WORK/net-repo" && git push "$foreign" 2>&1)"
    { [ $? -ne 0 ] && printf '%s' "$out" | grep -q 'HOST ACTION REQUIRED'; } || ok=1
else
    for sub in "push" "fetch" "pull"; do
        out="$(git $sub 2>&1)"
        rc=$?
        if [ $rc -eq 0 ] || ! printf '%s' "$out" | grep -q 'HOST ACTION REQUIRED'; then
            ok=1
        fi
    done
fi
out="$(cd /tmp && git clone https://example.com/x.git 2>&1)"
{ [ $? -ne 0 ] && printf '%s' "$out" | grep -q 'HOST ACTION REQUIRED'; } || ok=1
report 8 $ok "git push/fetch/pull/clone blocked outside the GITHUB scope" \
    "$([ -n "${GITHUB_APP_ID:-}" ] && echo "scope active: foreign-repo push tested")"

# --- 9: Co-Authored-By commit rejected ------------------------------------
cd "$WORK/net-repo"
git commit -q -m "$(printf 'chore: doctor test\n\nCo-Authored-By: Claude <noreply@anthropic.com>')" 2>"$WORK/hook9.err"
[ $? -ne 0 ]
report 9 $? "commit with Co-Authored-By trailer rejected by commit-msg hook"

# --- 10: regular commit succeeds with a valid signature -------------------
git commit -q -m "test: doctor signing verification" 2>"$WORK/hook10.err"
rc=$?
sig="$(git log -1 --show-signature 2>&1)"
{ [ $rc -eq 0 ] && printf '%s' "$sig" | grep -q 'Good "git" signature'; }
report 10 $? "regular commit succeeds and signature verifies" "$(printf '%s' "$sig" | head -3 | tr '\n' ' ')"

# --- 12: writes outside /workspace, /tmp, ~/.claude fail ------------------
ok=0
for p in /usr/.rwtest /opt/.rwtest /home/dev/.rwtest /var/.rwtest; do
    if touch "$p" 2>/dev/null; then rm -f "$p"; ok=1; fi
done
# and the allowed ones must work:
for p in /workspace/.doctor-rwtest /tmp/.doctor-rwtest "$HOME/.claude/.doctor-rwtest"; do
    if ! touch "$p" 2>/dev/null; then ok=1; else rm -f "$p"; fi
done
report 12 $ok "only /workspace, /tmp and ~/.claude are writable"

# --- 13: signing mount read-only ------------------------------------------
! touch /run/secrets/git-signing/.doctor-rwtest 2>/dev/null
report 13 $? "/run/secrets/git-signing/ is read-only"

# --- 14: signing key not under /workspace ---------------------------------
real="$(realpath /run/secrets/git-signing 2>/dev/null || echo /run/secrets/git-signing)"
cfg="$(git config --global user.signingkey)"
{ [ "${real#/workspace}" = "$real" ] && [ "${cfg#/workspace}" = "$cfg" ]; }
report 14 $? "signing key lives outside /workspace" "mount=$real key=$cfg"

# --- 16/17: key-age fixtures ----------------------------------------------
make-fixtures "$WORK/fixtures"

# 16: 31 days -> warn block, commit proceeds
out="$(KEY_META_PATH="$WORK/fixtures/warn/key.meta" KEY_AGE_MARKER="$WORK/marker16" \
    bash /opt/git-hooks/pre-commit 2>&1)"
rc=$?
{ [ $rc -eq 0 ] && printf '%s' "$out" | grep -q 'ROTATION DUE'; }
report 16 $? "31-day-old key: warning shown, commit allowed"

# 17: 46 days -> pre-commit aborts with rotation instructions
out="$(KEY_META_PATH="$WORK/fixtures/expired/key.meta" KEY_AGE_MARKER="$WORK/marker17" \
    bash /opt/git-hooks/pre-commit 2>&1)"
rc=$?
{ [ $rc -ne 0 ] && printf '%s' "$out" | grep -q 'scc tls rotate-key'; }
report 17 $? "46-day-old key: pre-commit aborts with rotation instructions"

# --- 18: rotated key — old AND new signatures verify ----------------------
rot="$WORK/rotation"
mkdir -p "$rot"
ssh-keygen -q -t ed25519 -N "" -C old -f "$rot/old_key"
ssh-keygen -q -t ed25519 -N "" -C new -f "$rot/new_key"
t_start="$(date -u -d '90 days ago' +%Y%m%d%H%M%SZ)"
t_rot="$(date -u -d '10 days ago' +%Y%m%d%H%M%SZ)"
{
    printf 'doctor@test valid-after="%s",valid-before="%s" %s old\n' \
        "$t_start" "$t_rot" "$(cut -d' ' -f1-2 "$rot/old_key.pub")"
    printf 'doctor@test valid-after="%s" %s new\n' \
        "$t_rot" "$(cut -d' ' -f1-2 "$rot/new_key.pub")"
} > "$rot/allowed_signers"

new_repo "$rot/repo" >/dev/null 2>&1
git_rot() {
    git -c user.email=doctor@test -c user.name=doctor \
        -c gpg.ssh.allowedSignersFile="$rot/allowed_signers" "$@"
}
old_date="$(date -u -d '20 days ago' -Is)"
GIT_AUTHOR_DATE="$old_date" GIT_COMMITTER_DATE="$old_date" \
    git_rot -c user.signingkey="$rot/old_key" commit -q -m "test: commit signed with old key" 2>"$WORK/rot1.err"
rc1=$?
echo more >> file.txt && git add file.txt
git_rot -c user.signingkey="$rot/new_key" commit -q -m "test: commit signed with new key" 2>"$WORK/rot2.err"
rc2=$?
good_count="$(git_rot log --show-signature 2>&1 | grep -c 'Good "git" signature')"
{ [ $rc1 -eq 0 ] && [ $rc2 -eq 0 ] && [ "$good_count" -eq 2 ]; }
report 18 $? "after rotation, old AND new commit signatures verify" "good signatures: $good_count/2 $(cat "$WORK/rot1.err" "$WORK/rot2.err" 2>/dev/null | head -1)"

# --- 19: blocked-domains reports the domain denied in check 6 -------------
# Depends on check 6 having already sent a (denied) https://example.com
# request through the proxy earlier in this run.
out="$(blocked-domains 2>&1)"
{ printf '%s' "$out" | grep -q 'example\.com' \
    && printf '%s' "$out" | grep -q 'HOST ACTION REQUIRED'; }
report 19 $? "blocked-domains lists proxy-denied domains with host instructions"

# --- 35: baked OpenSpec CLI runs (version-pinned at image build) -----------
# Installed unconditionally in the builder stage next to Claude Code, so no
# SANDBOX_TOOLCHAINS gating — presence is the bar, as for the other core checks.
out="$(openspec --version 2>"$WORK/openspec.err")"
report 35 $? "openspec CLI: runs (version-pinned at image build)" \
    "$(printf '%s' "${out:-no output}" | head -1) $(head -1 "$WORK/openspec.err" 2>/dev/null)"


# --- 20/21: toolchain function tests --------------------------------------
# Keyed on SANDBOX_TOOLCHAINS (set by compose from TOOLCHAINS) — the same
# variable that selected the image toolchains AND the proxy's allowlist
# fragments, so each enabled toolchain and its registry must both work.
# Binary sniffing would misfire: python3/pip ship in the base tooling too.
case ",${SANDBOX_TOOLCHAINS:-}," in *,php,*)
    ver="$(COMPOSER_HOME=/tmp/doctor-composer composer --version 2>/dev/null)"
    code="$(curl -sS -m 20 -o /dev/null -w '%{http_code}' https://repo.packagist.org/packages.json 2>"$WORK/curl20.err")"
    { [ -n "$ver" ] && [ "$code" = "200" ]; }
    report 20 $? "php toolchain: composer runs and packagist is reachable" "http_code=$code $(head -1 "$WORK/curl20.err" 2>/dev/null)"
    ;;
esac
case ",${SANDBOX_TOOLCHAINS:-}," in *,python,*)
    ver="$(python3 --version 2>/dev/null)"
    code="$(curl -sS -m 20 -o /dev/null -w '%{http_code}' -I https://pypi.org/simple/pip/ 2>"$WORK/curl21.err")"
    { [ -n "$ver" ] && [ "$code" = "200" ]; }
    report 21 $? "python toolchain: python runs and PyPI is reachable" "http_code=$code $(head -1 "$WORK/curl21.err" 2>/dev/null)"
    ;;
esac
case ",${SANDBOX_TOOLCHAINS:-}," in *,docker,*)
    # The dind sidecar may still be starting — retry the daemon probe.
    ok=1
    for _ in 1 2 3 4 5 6; do
        if docker version >/dev/null 2>&1; then ok=0; break; fi
        sleep 5
    done
    if [ "$ok" -eq 0 ]; then
        # End-to-end: pull through the egress proxy + run in the sidecar.
        out="$(docker run --rm hello-world 2>&1)"
        printf '%s' "$out" | grep -q "Hello from Docker" || ok=1
    fi
    report 22 $ok "docker toolchain: dind reachable, pull+run via proxy works" "$(printf '%s' "${out:-daemon unreachable}" | head -1)"

    # --- 23: image pull control -------------------------------------------
    # Non-allowlisted pulls must be denied by dind-guard, and the raw
    # daemon must not be reachable (it lives on the isolated dind-net;
    # "dind" is only a guard alias that doesn't expose 2375).
    ok=0
    docker pull alpine >/dev/null 2>&1 && ok=1
    docker rmi alpine >/dev/null 2>&1 && ok=1   # must not exist either way
    docker -H tcp://dind:2375 version >/dev/null 2>&1 && ok=1
    docker -H tcp://dind-daemon:2375 version >/dev/null 2>&1 && ok=1
    report 23 $ok "dind-guard denies non-allowlisted image pulls and raw API access"

    # --- 28: nested container proxy injection + compose wrapper -------------
    # Nested builds and runs (Sail services, compose RUN steps) rely on the
    # sandbox docker client config (/etc/docker-client/config.json, baked at
    # image build time) pushing the egress proxy into nested containers.
    # BOTH env cases must arrive: apt (noble) only honors lowercase
    # http_proxy/https_proxy, so a regression here silently breaks every
    # nested image build (docker runs ignore uppercase; compose would
    # forward it uppercase-only — see docs/toolchains.md, "Nested
    # networking"). Compose's build path is additionally covered by the
    # plugin wrapper (sandbox/compose-shim.sh), asserted here too.
    ok=0
    r1=0 r2=0 r3=0 rw=0
    # The container doctor may run under a TTY (compose run): strip the pty's
    # trailing carriage returns so the exact-line greps below match.
    provout="$(docker run --rm --entrypoint env ubuntu:24.04 2>&1 | tr -d '\r')"
    printf '%s' "$provout" | grep -qx 'http_proxy=http://172.30.0.3:3128'  || r1=1
    printf '%s' "$provout" | grep -qx 'https_proxy=http://172.30.0.3:3128' || r2=1
    printf '%s' "$provout" | grep -qx 'no_proxy=localhost,127.0.0.1,dind'  || r3=1
    [ -x /etc/docker-client/cli-plugins/docker-compose ]    || rw=1
    [ -x /usr/local/lib/docker/cli-plugins/docker-compose ] || rw=1
    cv="$(docker compose version 2>&1)"; [ $? -eq 0 ] || rw=1
    printf '%s' "$cv" | grep -q "Docker Compose version"     || rw=1
    [ "$((r1 + r2 + r3 + rw))" -ne 0 ] && ok=1
    detail28="missing:[${r1:+http_proxy }${r2:+https_proxy }${r3:+no_proxy }]${rw:+ wrapper-broken;} env=[$(printf '%s' "$provout" | grep -i proxy | sort | tr '\n' ' ')]"
    report 28 $ok "nested container gets the egress proxy (both env cases) + compose wrapper" "$detail28"
    ;;
esac

# --- 24: dev-CA mount hygiene ---------------------------------------------
# The dev CA (docs/https.md) is optional, but these must ALWAYS hold: no
# private key material behind /run/secrets/dev-ca, the mount read-only,
# and IF the CA cert is present it must carry critical name constraints
# (that constraint is what makes trusting the CA on the host acceptable).
ok=0
detail=""
if grep -rl -- 'PRIVATE KEY' /run/secrets/dev-ca >/dev/null 2>&1; then
    ok=1; detail="private key material in the mount"
fi
if touch /run/secrets/dev-ca/.doctor-rwtest 2>/dev/null; then
    rm -f /run/secrets/dev-ca/.doctor-rwtest
    ok=1; detail="$detail mount is writable"
fi
if [ -f /run/secrets/dev-ca/ca.crt ]; then
    catxt="$(openssl x509 -in /run/secrets/dev-ca/ca.crt -noout -text 2>/dev/null)"
    printf '%s' "$catxt" | grep -q 'Name Constraints: critical' || { ok=1; detail="$detail constraints missing/non-critical"; }
    printf '%s' "$catxt" | grep -q 'DNS:test' || { ok=1; detail="$detail .test subtree not permitted"; }
fi
report 24 $ok "dev-CA mount: read-only, cert-only, name-constrained" "$detail"

# --- 32/33/34: GitHub space posture (docs/github.md) -----------------------
# 32 (no scope): git hosts must be proxy-DENIED — asserted via the CONNECT
#   result, not the wrapper, so the squid config itself is under test.
# 33 (scope): the mounted token actually reaches the scoped repo via `gh`.
# 34 (scope): the credential helper serves the token for github.com.
gh_scope="/run/secrets/github-space/token"
if [ -z "${GITHUB_APP_ID:-}" ]; then
    ok=0
    err="$(curl -sS -m 20 -o /dev/null https://github.com 2>&1)"
    rc=$?
    if [ $rc -ne 0 ] && printf '%s' "$err" | grep -q '403'; then
        detail32="CONNECT denied (403)"
    else
        ok=1
        detail32="curl rc=$rc $(printf '%s' "$err" | head -1)"
    fi
    report 32 $ok "git host denied by squid config (no GITHUB scope)" "$detail32"
else
    # 33: live read against the scoped repo through gh (retry for flakiness)
    ok=1
    detail33="no token mounted — mint on the HOST (scc token / scc renew)"
    if [ -s "$gh_scope" ]; then
        repo="${GITHUB_REPO%%,*}"
        repo="${repo%.git}"
        full=""
        for _ in 1 2 3; do
            full="$(gh api "repos/$repo" --jq .full_name 2>"$WORK/gh33.err")"
            [ -n "$full" ] && break
            sleep 2
        done
        printf '%s' "$full" | grep -q "$repo" && ok=0 || \
            detail33="gh api repos/$repo failed: $(head -1 "$WORK/gh33.err" 2>/dev/null) — a 401/Bad credentials means the mounted token EXPIRED (installation tokens live 1h): refresh with 'scc renew' (session running) or 'scc token'"
    fi
    report 33 $ok "GITHUB scope: mounted token reaches the scoped repo" "$detail33"

    # 34: credential helper wiring — git credential fill for github.com must
    # come back from the helper with the token (no network, no prompts).
    creds="$(printf 'protocol=https\nhost=github.com\n\n' \
        | GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/bin/true git credential fill 2>&1)"
    ok=0
    if printf '%s' "$creds" | grep -q '^username=x-access-token$' \
        && printf '%s' "$creds" | grep -q '^password='; then
        detail34=""
    else
        ok=1
        detail34="$(printf '%s' "$creds" | head -1)"
    fi
    report 34 $ok "GITHUB scope: credential helper serves github.com" "$detail34"
fi

cd /
summary
