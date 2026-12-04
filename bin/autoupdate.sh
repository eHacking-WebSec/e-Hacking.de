#!/usr/bin/env bash
# Daily image updates under podman, replacing watchtower.
#
# Watchtower recreates a container from the HostConfig it reads back over
# the Docker compat API. Podman reports an unset swappiness there as 0,
# watchtower passes that 0 back on create, and crun refuses any swappiness
# under cgroup v2:
#
#   crun: cannot set memory swappiness with cgroupv2: OCI runtime error
#
# The updated container then never starts again, and `compose start` keeps
# failing because the bad setting is baked into the container. So under
# podman, compose.podman.yml scales watchtower to 0 and this script does
# the update the way `just update` does — through Compose, which builds
# every container from docker-compose.yml — minus the `git pull`.
#
# A systemd user timer runs it at 07:00, the slot watchtower used. Under
# Docker watchtower keeps working; `enable` refuses there.
#
#   check     report whether the timer is installed and when it fires next
#   enable    install + start the timer (no root)
#   disable   stop + remove the timer
#   run       one update cycle now (what the timer runs)
#
# Each run logs to the user journal and ends with one "updated: <image>"
# line per image that changed:
#   journalctl --user -u ehacking-autoupdate     (just autoupdate-logs)
set -euo pipefail

cd "$(dirname "$0")/.."

say()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '    \033[33m! %s\033[0m\n' "$*" >&2; }
bad()  { printf '    \033[31m✗ %s\033[0m\n' "$*" >&2; }
good() { printf '    \033[32m✓ %s\033[0m\n' "$*"; }

UNIT=ehacking-autoupdate
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"

# Same chain as the Justfile; bin/compose appends mcp.env and modules.env itself.
export COMPOSE_ENV_FILES="${COMPOSE_ENV_FILES:-.env,cloudflare.env,bot.env,credentials.env}"

# Same probe as bin/linger.sh: `systemctl --user` can exit 0 on a host
# without a usable user manager.
systemd_ok() {
    systemctl --user show --property=Version 2>/dev/null | grep -q '^Version='
}

runtime_env=$(./bin/runtime-env.sh) || exit 1
eval "$runtime_env"

do_check() {
    say "Image auto-update"
    if [ "$RUNTIME" != "podman" ]; then
        good "Docker runtime — watchtower handles updates"
        return 0
    fi
    if ! systemd_ok; then
        warn "No usable user systemd here — cannot tell. Run this on the host."
        return 1
    fi
    if systemctl --user is-active --quiet "${UNIT}.timer"; then
        good "${UNIT}.timer is active"
        systemctl --user list-timers "${UNIT}.timer" --no-pager 2>/dev/null \
            | sed -n '2p' | sed 's/^/    next: /'
        return 0
    fi
    bad "${UNIT}.timer is not active — images are never updated"
    info "Fix: just autoupdate-enable"
    return 1
}

do_enable() {
    say "Image auto-update"
    if [ "$RUNTIME" != "podman" ]; then
        info "Docker runtime — watchtower handles updates, nothing to install."
        return 0
    fi
    if ! systemd_ok; then
        bad "No usable user systemd in this session (no user D-Bus?)."
        info "Log in again and re-run: just autoupdate-enable"
        return 1
    fi

    mkdir -p "$UNIT_DIR"
    cat >"${UNIT_DIR}/${UNIT}.service" <<EOF
[Unit]
Description=e-hacking.de: pull new images and recreate changed containers
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
WorkingDirectory=${PWD}
ExecStart=${PWD}/bin/autoupdate.sh run
EOF
    cat >"${UNIT_DIR}/${UNIT}.timer" <<EOF
[Unit]
Description=e-hacking.de: daily image update (replaces watchtower)

[Timer]
OnCalendar=*-*-* 07:00:00
Persistent=true

[Install]
WantedBy=timers.target
EOF
    systemctl --user daemon-reload
    systemctl --user enable --now "${UNIT}.timer"
    good "installed ${UNIT_DIR}/${UNIT}.{service,timer}"
    info "Runs from ${PWD} — re-run this after moving the checkout."
    do_check
}

do_disable() {
    say "Image auto-update"
    if systemd_ok; then
        systemctl --user disable --now "${UNIT}.timer" 2>/dev/null || true
    fi
    rm -f "${UNIT_DIR}/${UNIT}.service" "${UNIT_DIR}/${UNIT}.timer"
    if systemd_ok; then
        systemctl --user daemon-reload
    fi
    good "removed ${UNIT}.timer"
}

# "<image> <id>" for every image the enabled services use. `compose
# config` fails while a newly added module's flags file is missing, so a
# failure here only means fewer lines, never an aborted run.
image_ids() {
    local img
    { ./bin/compose config --images 2>/dev/null || true; } | sort -u |
        while read -r img; do
            printf '%s %s\n' "$img" \
                "$("$RUNTIME" image inspect --format '{{.Id}}' "$img" 2>/dev/null || echo none)"
        done
}

do_run() {
    # A disk that fills mid-pull leaves half-extracted layers behind, so
    # check first. SKIP_DISK_CHECK=1 overrides.
    ./bin/disk.sh check
    # Before make-flags.sh: it pulls the flag-bearing images itself.
    local before after
    before=$(image_ids)
    # New FLAG_ keys need a value before compose loads the config; see
    # the `update` recipe in the Justfile.
    ./bin/make-flags.sh
    ./bin/compose pull
    ./bin/compose up -d
    # What WATCHTOWER_CLEANUP=true did: drop the superseded images.
    "$RUNTIME" image prune -f

    # One greppable line per changed image, so `just autoupdate-logs`
    # answers "what changed" without wading through pull progress.
    after=$(image_ids)
    say "Summary"
    local changed
    changed=$(comm -13 <(printf '%s\n' "$before" | sort) <(printf '%s\n' "$after" | sort) |
        cut -d' ' -f1)
    if [ -z "$changed" ]; then
        info "no image changed"
    else
        printf '%s\n' "$changed" | sed 's/^/    updated: /'
    fi
}

case "${1:-check}" in
    check)   do_check ;;
    enable)  do_enable ;;
    disable) do_disable ;;
    run)     do_run ;;
    *) echo "usage: $0 [check|enable|disable|run]" >&2; exit 1 ;;
esac
