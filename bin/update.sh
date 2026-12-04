#!/usr/bin/env bash
# Pull the latest stack revision and restart. Equivalent to `just update`.
# Kept around for operators who don't have `just` installed.
set -e

# Operate from the deployment root regardless of where this is invoked from.
cd "$(dirname "$0")/.."

# Make every compose invocation in this script see the split secret
# files. Requires Compose v2.24+ (Jan 2024).
# auth.env is gone — basicauth lives in traefik/dynamic/basicauth.yml,
# which Traefik's file provider picks up directly (no Compose interpolation).
# bin/compose appends mcp.env and modules.env when they exist.
export COMPOSE_ENV_FILES=.env,cloudflare.env,bot.env,credentials.env

git pull
# Same guard as `just up`: without mcp.env the MCP module crash-loops.
if [ ! -e mcp.env ]; then
    echo "Missing mcp.env — run MODERN_REWARD_ORDER=<order> ./bin/make-mcp-env.sh first (README → \"modern calendar\")." >&2
    exit 1
fi
# Before the pull, not after: a disk that fills mid-pull leaves
# half-extracted layers behind. SKIP_DISK_CHECK=1 overrides.
./bin/disk.sh check
./bin/compose pull
# Top up flags_<svc>.env with any new FLAG_ keys the freshly-pulled
# images added. Existing values are preserved; without this step a new
# challenge would silently run against its image's `_dummy` default
./bin/make-flags.sh
./bin/compose up -d
