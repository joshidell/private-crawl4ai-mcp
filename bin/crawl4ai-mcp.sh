#!/usr/bin/env bash
# Wrapper that connects an MCP client (over stdio) to a self-hosted Crawl4AI
# server's MCP endpoint (SSE) through mcp-remote. It is not Crawl4AI itself,
# and contains no Crawl4AI code. Authenticates with a bearer token read from
# a chmod 600 file at launch;
#
# The token is passed to mcp-remote through an environment variable that
# mcp-remote expands inside the header, so it never appears in the process
# arguments or the MCP client config, and this script never prints it.
#
# Environment (all optional):
#   CRAWL4AI_TOKEN_FILE  token file (default: $SECRETS_DIR/CRAWL4AI_API_TOKEN
#                        if SECRETS_DIR is set, else ~/.config/crawl4ai/token)
#   CRAWL4AI_BASE_URL    server base URL (default: http://127.0.0.1:11235)
#   CRAWL4AI_MCP_PATH    MCP SSE path (default: /mcp/sse)
#   MCP_REMOTE_VERSION   mcp-remote npm version to run (default: 0.17.4)
#   CRAWL4AI_MCP_PASSTHROUGH  set to 1 to skip lib/mcp-filter.mjs (server defaults, no Source line)
#
# Plain http:// is allowed only so you can reach a server on localhost or a
# private network (e.g. a VPN/overlay). Use https:// for anything else.
set -euo pipefail

# shellcheck disable=SC2034  # used by lib/token-file.sh
BRIDGE_NAME="crawl4ai-mcp"
# shellcheck source-path=SCRIPTDIR source=../lib/token-file.sh
source "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../lib/token-file.sh"

if [[ -n "${SECRETS_DIR:-}" ]]; then
  default_file="$SECRETS_DIR/CRAWL4AI_API_TOKEN"
else
  default_file="$HOME/.config/crawl4ai/token"
fi
token_file="${CRAWL4AI_TOKEN_FILE:-$default_file}"
base_url="${CRAWL4AI_BASE_URL:-http://127.0.0.1:11235}"
mcp_path="${CRAWL4AI_MCP_PATH:-/mcp/sse}"
url="${base_url%/}${mcp_path}"

extra=()
case "$url" in
  http://*) extra+=(--allow-http) ;;
  https://*) ;;
  *) bridge_die "CRAWL4AI_BASE_URL must start with http:// or https:// (got: $base_url)" ;;
esac

require_cmd npx
MCP_BRIDGE_AUTH_TOKEN="$(read_token_file "$token_file" "Crawl4AI")"
export MCP_BRIDGE_AUTH_TOKEN

# Single quotes are intentional: mcp-remote, not the shell, expands ${...}.
# By default the MCP stream goes through lib/mcp-filter.mjs, which makes the md
# tool default to plain (raw) markdown and prepends a "Source: <url>" line.
# Set CRAWL4AI_MCP_PASSTHROUGH=1 to talk to the server's tools unmodified.
remote=(npx -y "mcp-remote@${MCP_REMOTE_VERSION:-0.17.4}" "$url"
  "${extra[@]}"
  --transport sse-only
  --header 'Authorization:Bearer ${MCP_BRIDGE_AUTH_TOKEN}')

if [[ "${CRAWL4AI_MCP_PASSTHROUGH:-0}" == "1" ]]; then
  # shellcheck disable=SC2016
  exec "${remote[@]}"
fi
require_cmd node
exec node "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../lib/mcp-filter.mjs" -- "${remote[@]}"
