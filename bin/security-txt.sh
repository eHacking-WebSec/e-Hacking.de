#!/usr/bin/env bash
# Expiry guard for security.txt.
#
# RFC 9116 makes `Expires:` mandatory and recommends less than a year
# ahead. A stale file tells scanners to ignore it, which silently undoes
# the whole point of publishing it — so `just up` (and thereby
# `just update`) checks the date and shouts when it is time to renew.
#
# Never fails: a text file must not block a deployment. It only warns.
#
# Subcommands:
#   check       warn if Expires: is missing, past, or close
#
# Threshold in days (override via env):
#   SECURITY_TXT_WARN_DAYS   default 30
set -euo pipefail

cd "$(dirname "$0")/.."

say()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }
good() { printf '    \033[32m✓ %s\033[0m\n' "$*"; }
# Deliberately loud: this fires about once a year and must not drown in
# the compose output that follows.
alarm() {
    printf '\n\033[1;41;97m 🚨🚨🚨 %s 🚨🚨🚨 \033[0m\n' "$1" >&2
    shift
    for line in "$@"; do printf '\033[1;31m    %s\033[0m\n' "$line" >&2; done
    printf '\n' >&2
}

FILE="well-known/security.txt"
WARN_DAYS="${SECURITY_TXT_WARN_DAYS:-30}"

check() {
    say "security.txt"

    if [ ! -f "$FILE" ]; then
        alarm "security.txt MISSING" \
            "$FILE does not exist; /.well-known/security.txt will 404 on every host."
        return 0
    fi

    expires=$(sed -n 's/^Expires:[[:space:]]*//p' "$FILE" | head -n1)
    if [ -z "$expires" ]; then
        alarm "security.txt HAS NO Expires:" \
            "RFC 9116 requires an Expires: field. Add one to $FILE."
        return 0
    fi

    if ! expires_s=$(date -d "$expires" +%s 2>/dev/null); then
        alarm "security.txt Expires: UNPARSEABLE" \
            "Got '$expires' — expected ISO 8601, e.g. 2027-10-01T00:00:00.000Z."
        return 0
    fi

    days_left=$(( (expires_s - $(date +%s)) / 86400 ))
    renew_to=$(date -u -d '+11 months' +%Y-%m-01T00:00:00.000Z)

    if [ "$days_left" -lt 0 ]; then
        alarm "security.txt EXPIRED $(( -days_left )) DAYS AGO" \
            "Scanners now treat it as stale. Renew it:" \
            "  sed -i 's/^Expires:.*/Expires: $renew_to/' $FILE" \
            "then commit and redeploy (well-known/ is bind-mounted as a directory; no restart needed)."
    elif [ "$days_left" -lt "$WARN_DAYS" ]; then
        alarm "security.txt EXPIRES IN $days_left DAYS" \
            "Renew it before $expires:" \
            "  sed -i 's/^Expires:.*/Expires: $renew_to/' $FILE" \
            "then commit and redeploy (well-known/ is bind-mounted as a directory; no restart needed)."
    else
        good "Expires $expires ($days_left days left)"
    fi
}

case "${1:-}" in
    check) check ;;
    *) echo "Usage: $0 check" >&2; exit 2 ;;
esac
