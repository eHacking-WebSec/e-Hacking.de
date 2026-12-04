#!/usr/bin/env bash
# Writes mcp.env for the MCP module "modern calendar" (profile mcp). The
# module is opt-in: bin/compose enables the profile only while mcp.env exists.
#
#   * MODERN_*_HOST: the six hosts, derived from HOST1 (mcp.<HOST1>, ...).
#   * MODERN_SESSION_SECRET: signs the platform's cookies.
#   * MODERN_BOT_SHARED_SECRET: authenticates the app and its victim bot to
#     each other (and guards the bot's internal routes, which go through
#     Traefik like everything else, so it must be strong).
#   * MODERN_REWARD_ORDER: which security verifier awards which episode, a
#     permutation of the episode indices 0..95.
#
# docker-compose.yml hands them to the mcp / mcp-bot containers as
# SESSION_SECRET, BOT_SHARED_SECRET and REWARD_ORDER; bin/compose adds
# mcp.env to the interpolation chain. The secrets are alphanumeric, so
# neither Compose interpolation nor env-file parsing needs any quoting.
#
# The exercise sheets print the reward episodes from the course's copy of
# the order (REWARD_ORDER in task-collection/mcp/code/mcp.env), so a
# deployment students are graded on must use exactly that value. Pass it
# in; without it a fresh order is shuffled and the sheets no longer match:
#
#   MODERN_REWARD_ORDER="$(sed -n 's/^REWARD_ORDER=//p' <task-collection>/mcp/code/mcp.env)" \
#     ./bin/make-mcp-env.sh
#
# Usage:
#   ./bin/make-mcp-env.sh           # generate and write mcp.env
#   ./bin/make-mcp-env.sh --force   # rotate both secrets; keeps the file's
#                                   #   reward order unless MODERN_REWARD_ORDER
#                                   #   is set (`just reset` relies on that)
set -euo pipefail

# Resolve to the deployment root so mcp.env always lands beside .env,
# regardless of where the script is invoked from.
cd "$(dirname "$0")/.."

# Length of the episode list (src/core/rewards/episodes.ts in the mcp
# repository: seasons 1-4).
EPISODES=96

FORCE=0
if [ "${1:-}" = "--force" ] || [ "${1:-}" = "-f" ]; then
  FORCE=1
fi

if [ -e mcp.env ] && [ "$FORCE" -ne 1 ]; then
  echo "mcp.env already exists. Re-run with --force to rotate its secrets." >&2
  exit 1
fi

if [ ! -r /dev/urandom ]; then
  echo "Need /dev/urandom to generate the secrets." >&2
  exit 1
fi

secret() {
  # 48 alphanumeric chars (~285 bits). tr stops once head closes the pipe;
  # LC_ALL=C keeps a multibyte locale from rejecting the random bytes.
  ( set +o pipefail; LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 48 )
}

# Fisher-Yates over 0..EPISODES-1 with indices drawn from /dev/urandom
# (the modulo bias of a 32-bit draw over at most 96 values is negligible).
shuffled_order() {
  local -a order rand
  local i j tmp
  for ((i = 0; i < EPISODES; i++)); do order[i]=$i; done
  read -r -a rand <<< "$(od -An -v -t u4 -N $((4 * EPISODES)) /dev/urandom | tr -s ' \n' ' ')"
  for ((i = EPISODES - 1; i > 0; i--)); do
    j=$(( rand[i] % (i + 1) ))
    tmp=${order[i]}; order[i]=${order[j]}; order[j]=$tmp
  done
  (IFS=,; printf '%s' "${order[*]}")
}

valid_order() {
  [[ "$1" =~ ^[0-9]+(,[0-9]+)*$ ]] || return 1
  # A permutation of 0..EPISODES-1, as both generators write it. The app
  # refuses an index outside the episode list or too few indices at
  # startup, which would leave the module crash-looping.
  [ "$(tr ',' '\n' <<< "$1" | wc -l)" -eq "$EPISODES" ] || return 1
  [ "$(tr ',' '\n' <<< "$1" | sort -n | tail -n1)" -lt "$EPISODES" ] || return 1
  # Indices must be distinct, or two verifiers would award one episode.
  [ -z "$(tr ',' '\n' <<< "$1" | sort -n | uniq -d)" ]
}

ORDER_SOURCE="MODERN_REWARD_ORDER"
ORDER="${MODERN_REWARD_ORDER:-}"
if [ -z "$ORDER" ] && [ -e mcp.env ]; then
  ORDER=$(sed -n 's/^MODERN_REWARD_ORDER=//p' mcp.env | tail -n1)
  ORDER_SOURCE="the existing mcp.env"
fi
if [ -n "$ORDER" ] && ! valid_order "$ORDER"; then
  echo "The reward order from $ORDER_SOURCE is not a permutation of 0..$((EPISODES - 1)) (comma-separated)." >&2
  exit 1
fi
GENERATED=0
if [ -z "$ORDER" ]; then
  ORDER=$(shuffled_order)
  GENERATED=1
fi

# Last value of NAME in .env and modules.env (modules.env wins, as in bin/compose).
env_value() {
  sed -n "s/^$1=//p" .env $([ -f modules.env ] && echo modules.env) 2>/dev/null | tail -n1
}

HOST1_VALUE="${HOST1:-$(env_value HOST1)}"
if [ -z "$HOST1_VALUE" ]; then
  echo "HOST1 is not set in .env (or modules.env); the module's hosts are derived from it." >&2
  exit 1
fi

# One host per system below mcp.<HOST1>. A value already in mcp.env (edited by
# hand) survives --force.
host_value() {
  local current=""
  [ -e mcp.env ] && current=$(sed -n "s/^$1=//p" mcp.env | tail -n1)
  printf '%s' "${current:-$2}"
}
CALENDAR_HOST=$(host_value MODERN_CALENDAR_HOST "mcp.$HOST1_VALUE")
HOST_HOST=$(host_value MODERN_HOST_HOST "host.mcp.$HOST1_VALUE")
DESKTOP_HOST=$(host_value MODERN_DESKTOP_HOST "desktop.mcp.$HOST1_VALUE")
AS_HOST=$(host_value MODERN_AS_HOST "as.mcp.$HOST1_VALUE")
MCP_HOST=$(host_value MODERN_MCP_HOST "mcp.mcp.$HOST1_VALUE")
CLOSETS_HOST=$(host_value MODERN_CLOSETS_HOST "closets.mcp.$HOST1_VALUE")

umask 077
cat > mcp.env.tmp <<EOF
# MCP module "modern calendar", written by bin/make-mcp-env.sh on
# $(date -u +%Y-%m-%dT%H:%M:%SZ). Its presence enables the compose profile mcp
# (bin/compose); delete it to switch the module off again.

# One host per system, derived from HOST1 ($HOST1_VALUE).
MODERN_CALENDAR_HOST=$CALENDAR_HOST
MODERN_HOST_HOST=$HOST_HOST
MODERN_DESKTOP_HOST=$DESKTOP_HOST
MODERN_AS_HOST=$AS_HOST
MODERN_MCP_HOST=$MCP_HOST
MODERN_CLOSETS_HOST=$CLOSETS_HOST

# docker-compose.yml passes these to mcp / mcp-bot as SESSION_SECRET,
# BOT_SHARED_SECRET and REWARD_ORDER.
MODERN_SESSION_SECRET=$(secret)
MODERN_BOT_SHARED_SECRET=$(secret)

# Must equal REWARD_ORDER in task-collection/mcp/code/mcp.env, from which
# the exercise sheets' reward table (code/rewards.tex) is computed. Keep it
# stable once students have started: it changes every reward they found.
MODERN_REWARD_ORDER=$ORDER
EOF
mv mcp.env.tmp mcp.env

echo "mcp.env written; the MCP module is enabled. Run \`just up\` to start it."
if [ "$GENERATED" -eq 1 ]; then
  echo "warn: MODERN_REWARD_ORDER was shuffled fresh, so it does not match the exercise sheets." >&2
  echo "      To use the course's order, re-run with it (see README -> \"modern calendar\"):" >&2
  echo "        MODERN_REWARD_ORDER=<REWARD_ORDER of task-collection/mcp/code/mcp.env> ./bin/make-mcp-env.sh --force" >&2
fi
