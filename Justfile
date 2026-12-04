# eHacking deployment recipes for e-hacking.de.
#
# All recipes inherit COMPOSE_ENV_FILES so compose interpolation sees
# every secret file; ./bin/compose appends mcp.env and modules.env when
# they exist. Requires Compose v2.24+ (Jan 2024) — either via
# `docker compose` or `podman compose` (the compose-go wrapper, not
# the legacy Python `podman-compose`).
#
# Container runtime is auto-detected by ./bin/compose, in this order:
# rootless podman > rootful podman > docker.
#
# auth.env is gone — basicauth lives in traefik/dynamic/basicauth.yml
# and is loaded by Traefik's file provider, not Compose interpolation.

export COMPOSE_ENV_FILES := ".env,cloudflare.env,bot.env,credentials.env"

default:
    @just --list

# Bring the stack up in the background. Refuses to start if basicauth
# isn't configured — without it the dashboard router would attach no
# middleware and the API would be open — or if mcp.env is missing, without
# which the MCP module crash-loops. Run `just init` first. 🚨 Warns
# (never refuses) when security.txt's Expires: is near or past. Also
# refuses on a nearly-full disk; override with SKIP_DISK_CHECK=1.
up:
    @test -e traefik/dynamic/basicauth.yml || { echo "Missing traefik/dynamic/basicauth.yml — run 'just init' or 'just add-basicauth-user <name>' first."; exit 1; }
    @test -e mcp.env || { echo "Missing mcp.env — run 'just init' first, with MODERN_REWARD_ORDER set (README → \"modern calendar\")."; exit 1; }
    ./bin/disk.sh check
    ./bin/security-txt.sh check
    ./bin/compose up -d

# Tear the stack down (containers only; named volumes are kept).
down:
    ./bin/compose down

# Pull-rebuild-restart cycle. Equivalent to `./bin/update.sh`.
update:
    git pull
    # Before the pull, not after: a disk that fills mid-pull leaves
    # half-extracted layers behind.
    ./bin/disk.sh check
    # Top up flags_<svc>.env so new FLAG_ keys get a real value before
    # the container starts. Existing flags are preserved (no --force).
    # Before `compose pull`, not after: compose refuses to load the config
    # while a newly added module's flags_<svc>.env is still missing.
    # make-flags.sh pulls the flag-bearing images itself.
    ./bin/make-flags.sh
    ./bin/compose pull
    @just up

# Pull all images without restarting anything.
pull:
    ./bin/compose pull

# First-time setup: bootstrap every secret + flag file the stack needs.
# Each helper refuses to overwrite an existing file, so re-running is
# safe — it only fills in what's missing. cloudflare.env is
# operator-supplied (LE DNS-01 token). Pass the course's reward order
# for mcp.env: `MODERN_REWARD_ORDER=<order> just init` (README →
# "modern calendar"); without it a fresh one is shuffled, with a warning.
init:
    @test -e cloudflare.env || { echo "Missing cloudflare.env. Create it first:"; echo "  echo CF_DNS_API_TOKEN=<zone-dns-edit-token> > cloudflare.env"; exit 1; }
    @test -e traefik/dynamic/basicauth.yml || ./bin/make-auth.sh
    @test -e bot.env || ./bin/make-bot-env.sh
    @test -e credentials.env || ./bin/make-credentials.sh
    @test -e mcp.env || ./bin/make-mcp-env.sh
    ./bin/make-flags.sh
    @echo
    @echo "Ready. Run 'just up' to start the stack."

# Rotate every flag + credential. Wipes basicauth / bot / credentials
# and the managed flag files, rotates the mcp.env secrets, then re-runs
# init. cloudflare.env, letsencrypt state, any third-party flag file
# (e.g. flags_crawling-maze.env) and mcp.env's MODERN_REWARD_ORDER — the
# exercise sheets are computed from it — are preserved.
reset:
    rm -f auth.env bot.env credentials.env \
        traefik/dynamic/basicauth.yml \
        flags_axis2-flag.env flags_json-sec.env flags_oidc.env \
        flags_rest-api-sec.env flags_saml.env flags_soap-sec.env \
        flags_xml-sec.env flags_noodle.env \
        flag_xslt1.xml flag_xxe1.txt flag_xxe2.txt
    ./bin/make-mcp-env.sh --force
    @just init

# Append a new user to the shared Traefik basicauth middleware. First
# call creates traefik/dynamic/basicauth.yml; subsequent calls append.
# Traefik watches the file and hot-reloads, so no restart is needed.
add-basicauth-user USER='':
    ./bin/make-auth.sh {{USER}}

# Report free space at the container image store and what can be
# reclaimed. Run automatically by `up` and `update`.
disk-check:
    ./bin/disk.sh check

# Reclaim disk: dangling images, stopped containers, build cache. Safe —
# touches nothing a configured module needs.
prune:
    ./bin/disk.sh prune

# Also drop images no running container uses. Asks first: a module
# disabled via COMPOSE_PROFILES would have to be pulled again.
prune-all:
    ./bin/disk.sh prune-all

# Run automatically by `up` and `update`; warns loudly within
# SECURITY_TXT_WARN_DAYS (default 30) of the date.
# 🚨 Check security.txt's Expires: date (RFC 9116: renew yearly).
security-txt-check:
    ./bin/security-txt.sh check

# Tail logs. Pass a service name to scope: `just logs catcher`.
logs SERVICE='':
    ./bin/compose logs -f {{SERVICE}}

# Show service status.
ps:
    ./bin/compose ps

# Restart a single service. Useful after editing its flag file.
restart SERVICE:
    ./bin/compose up -d --force-recreate {{SERVICE}}

# Snapshot the whole deployment (gitignored secret/flag files + stateful
# volume data) into a single timestamped tarball under backups/. This is
# everything needed to move e-hacking.de to another server.
backup:
    ./bin/backup.sh

# Restore a snapshot created by `just backup`. Lists the archives in
# backups/ and asks which one to restore. Recreates the secret files and
# refills the named volumes under this host's runtime (Docker<->Podman
# portable). Prompts before overwriting anything.
restore:
    ./bin/restore.sh

# Report whether the host firewall matches the 80->10080 / 443->10443
# split: the inbound redirect, the INPUT accepts, and whether anything is
# listening behind them. Read-only.
firewall-check:
    ./bin/firewall.sh check

# Report whether containers can reach the platform under the hostnames
# students use — including a catcher salt subdomain nobody has created.
# This is what the mIdP challenges and out-of-band XXE/SSRF depend on.
dns-check:
    ./bin/dns.sh check

# Report whether the stack survives logging out and rebooting: linger, the
# podman-restart unit, and the restart policy. Read-only, no root.
linger:
    ./bin/linger.sh check

# Turn on what `just linger` reports as missing. The podman-restart unit
# needs no root; enabling linger asks for sudo once.
linger-enable:
    ./bin/linger.sh enable

# Under podman that is the ehacking-autoupdate timer (watchtower breaks
# containers there — see bin/autoupdate.sh); under Docker, watchtower.
# Report whether images get updated daily. Read-only.
autoupdate:
    ./bin/autoupdate.sh check

# Install the daily image-update timer (systemd user unit, no root).
autoupdate-enable:
    ./bin/autoupdate.sh enable

# Remove the daily image-update timer.
autoupdate-disable:
    ./bin/autoupdate.sh disable

# Run one image-update cycle now: compose pull + up -d, no git pull.
autoupdate-run:
    ./bin/autoupdate.sh run

# Show past image-update runs; `updated:` lines name what changed.
autoupdate-logs:
    journalctl --user -u ehacking-autoupdate --no-pager -n 200

# Prepare a bare server to run the stack, then restore a backup if one is
# present (else tell you what's still needed). Root-free by default: steps
# that need root abort with the command to hand the host admin. Prepend
# ALLOW_SUDO=1 to have it install podman, the compose provider and
# subuid/linger itself. Pass a backup path to force which archive to
# restore: `just init-podman backups/foo.tar.gz`.
init-podman ARCHIVE='':
    ./bin/init-podman.sh {{ARCHIVE}}
