#!/bin/bash
# Public source snapshot of a release (GPLv3 source offer), without the private history.
#
# Usage: release/make-source-snapshot.sh <out-dir> [git-ref]
#
# Exports <git-ref> (default HEAD) with `git archive` into a temp dir, drops internal files,
# puts in the public README (release/public/README.md of that same ref), hides the server's
# SSH login in ops notes, then fails if gitleaks or the byte-level checks find anything that
# should not be public. Only a clean snapshot replaces <out-dir>. <out-dir> must not be a git
# checkout: to update the public repo, rsync the snapshot into it (--delete --exclude .git).
#
# Private markers (server login, home path) come from release/private-markers.txt, which is
# untracked (.gitignore) and never exported, or from MVOICE_PRIVATE_MARKERS (one fixed
# string per line).

set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:?usage: make-source-snapshot.sh <out-dir> [git-ref]}"
REF="${2:-HEAD}"

[ ! -e "$OUT/.git" ] || { echo "refusing: $OUT is a git checkout" >&2; exit 1; }
COMMIT="$(git -C "$ROOT" rev-parse --verify "$REF^{commit}")"

# Internal-only paths: session notes, server ops, private CI.
EXCLUDE=(
    CLAUDE.md
    .github
    tools/feedback-server
    scripts/publish-update.sh
    release/public
)

MARKERS="$(mktemp)"; TMP="$(mktemp -d)"
trap 'rm -rf "$TMP" "$MARKERS"' EXIT
if [ -n "${MVOICE_PRIVATE_MARKERS:-}" ]; then
    printf '%s\n' "$MVOICE_PRIVATE_MARKERS" > "$MARKERS"
elif [ -f "$ROOT/release/private-markers.txt" ]; then
    grep -v -e '^#' -e '^$' "$ROOT/release/private-markers.txt" > "$MARKERS" || true
fi
[ -s "$MARKERS" ] || { echo "no private markers (release/private-markers.txt)" >&2; exit 1; }

SNAP="$TMP/snap"; mkdir "$SNAP"
git -C "$ROOT" archive "$COMMIT" | tar -x -C "$SNAP"
[ -f "$SNAP/release/public/README.md" ] || { echo "no release/public/README.md at $COMMIT" >&2; exit 1; }
cp "$SNAP/release/public/README.md" "$TMP/README.md"
for p in "${EXCLUDE[@]}"; do rm -rf "${SNAP:?}/$p"; done
cp "$TMP/README.md" "$SNAP/README.md"
echo "$COMMIT" > "$SNAP/.source-commit"

# Ops notes mention the server's SSH login: keep the docs, replace the login
# (the first marker line containing @ is the login).
LOGIN="$(grep -m1 '@' "$MARKERS" || true)"
if [ -n "$LOGIN" ]; then
    { LC_ALL=C grep -rlF -- "$LOGIN" "$SNAP" || true; } | while IFS= read -r f; do
        LOGIN="$LOGIN" perl -0pi -e 's/\Q$ENV{LOGIN}\E/<server>/g' "$f"
    done
fi

fail=0
echo "== gitleaks"
if command -v gitleaks >/dev/null; then
    gitleaks dir "$SNAP" --no-banner --redact || fail=1
else
    echo "gitleaks not installed"; fail=1
fi
echo "== private markers (all files, binary too; file names only)"
rc=0; LC_ALL=C grep -r -a -l -F -f "$MARKERS" "$SNAP" || rc=$?
case $rc in 0) fail=1 ;; 1) ;; *) echo "grep error $rc"; fail=1 ;; esac
rc=0; LC_ALL=C grep -r -a -l -E 'BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY|sk-[A-Za-z0-9]{20,}|ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|AIza[0-9A-Za-z_-]{30}|xox[bp]-[A-Za-z0-9-]{10,}' "$SNAP" || rc=$?
case $rc in 0) fail=1 ;; 1) ;; *) echo "grep error $rc"; fail=1 ;; esac
find "$SNAP" \( -name '.env*' -o -name '*.p8' -o -name '*.p12' -o -name '*.pem' -o -name '*.key' -o -name '*.mobileprovision' \) -print | grep . && fail=1
[ "$fail" = 0 ] || { echo "snapshot check FAILED, $OUT not touched" >&2; exit 1; }

rm -rf "$OUT"; mkdir -p "$(dirname "$OUT")"; mv "$SNAP" "$OUT"
echo "snapshot ok: $OUT ($(find "$OUT" -type f | wc -l | tr -d ' ') files, commit $COMMIT)"
