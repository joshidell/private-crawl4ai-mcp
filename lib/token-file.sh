#!/usr/bin/env bash
# Token-file helpers for the Crawl4AI MCP bridge. Source this file; do not run it.
#
# read_token_file <path> <label>
#   Prints the token on stdout so the caller can capture it into a variable.
#   Fails (exit 1) with a clear message on stderr if the file is missing,
#   empty, unreadable, or readable by group/other. Never prints the token
#   in any message.

bridge_die() {
  printf '%s: %s\n' "${BRIDGE_NAME:-mcp-bridge}" "$*" >&2
  exit 1
}

# Octal permission bits of a file, on GNU (Linux) or BSD (macOS) stat.
file_mode() {
  stat -c '%a' -- "$1" 2>/dev/null || stat -f '%Lp' -- "$1" 2>/dev/null
}

check_token_file() {
  local path="$1" label="$2" mode
  [[ -e "$path" ]] || bridge_die "$label token file not found: $path (create it with: install -m 600 /dev/null \"$path\" and paste the token in)"
  [[ -f "$path" ]] || bridge_die "$label token path is not a regular file: $path"
  [[ -r "$path" ]] || bridge_die "$label token file is not readable by $(id -un): $path"
  [[ -s "$path" ]] || bridge_die "$label token file is empty: $path"
  mode="$(file_mode "$path")" || bridge_die "could not read permissions of $path"
  if (( 8#$mode & 8#077 )); then
    bridge_die "$label token file $path has mode $mode; it must not be readable by group or others (run: chmod 600 \"$path\")"
  fi
}

read_token_file() {
  local path="$1" label="$2" token
  check_token_file "$path" "$label"
  # Read the first line only and strip surrounding whitespace / CR.
  IFS= read -r token < "$path" || [[ -n "$token" ]] || bridge_die "$label token file could not be read: $path"
  token="${token//$'\r'/}"
  token="${token#"${token%%[![:space:]]*}"}"
  token="${token%"${token##*[![:space:]]}"}"
  [[ -n "$token" ]] || bridge_die "$label token file has no token on its first line: $path"
  printf '%s' "$token"
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || bridge_die "required command not found on PATH: $1"
}
