# AGENTS.md: end-to-end setup guide for AI assistants

This file is for an AI assistant (or a careful human) setting up **private-crawl4ai-mcp** for someone from
scratch. Do the steps in order, run the check after each one, and stop if a check fails. See the
[README](README.md) for background.

Rules for the assistant:

- Never print, log, paste into chat, or commit the API token, the WireGuard private key, or `.env`.
  Read secrets from files; when you need to confirm a secret is set, check that it is non-empty, not its value.
- Never bind the API to `0.0.0.0` on a host that is reachable from the internet, and never add a router port forward.
- Ask the user before restarting or replacing containers that already exist on their host.
- Only rotate the exit IP when a site actually blocks you (see Step 6).

## 0. Prerequisites

| Need | Version / detail | Check |
|---|---|---|
| Linux host or NAS that runs Docker | x86_64 or arm64, about 3 GB RAM free for Crawl4AI | `uname -m; free -h` |
| Docker Engine | 24 or newer recommended | `docker version --format '{{.Server.Version}}'` |
| Docker Compose v2 | any v2 for standalone; **2.24.4 or newer for VPN mode** (`!reset` tag) | `docker compose version` |
| `/dev/net/tun` on the host | VPN mode only (gluetun needs it) | `ls -l /dev/net/tun` |
| A WireGuard VPN account supported by gluetun | VPN mode only. You need its **WireGuard private key** and **interface address** from the provider's WireGuard config file, plus the provider name gluetun uses (e.g. `protonvpn`) | the provider's dashboard |
| `openssl` (or another random source) | to generate the API token | `openssl version` |
| On each MCP client machine: `bash`, Node.js 18+ (`npx`) | runs `bin/crawl4ai-mcp.sh` and `mcp-remote` | `bash --version; node --version` |
| Optional: Tailscale (or another private overlay / LAN) | for reaching the API from other machines without exposing it | `tailscale ip -4` |

## 1. Get the code and create `.env`

Run on the Docker host, in the folder that will hold the stack (for a NAS stack manager such as Dockge or
Portainer, that is the stack's own folder; see 1b).

```sh
git clone https://github.com/joshidell/private-crawl4ai-mcp.git
cd private-crawl4ai-mcp
cp .env.example .env
chmod 600 .env
```

Generate the API token **straight into `.env`** so it is never shown on screen:

```sh
TOKEN="$(openssl rand -hex 32)"
sed -i "s|^CRAWL4AI_API_TOKEN=.*|CRAWL4AI_API_TOKEN=${TOKEN}|" .env
unset TOKEN
```

(On macOS use `sed -i ''`.) Then set `BIND_ADDRESS` (see the variable table below):

- `127.0.0.1` if only this host will use it (the default),
- the host's LAN IP for LAN clients, or
- the host's Tailscale IP (`tailscale ip -4`) for tailnet-only access (what we use: nothing on LAN or WAN).

**Check:** the token is set and not a placeholder, and `.env` is private (prints no secret):

```sh
grep -q '^CRAWL4AI_API_TOKEN=.\{32,\}' .env && ! grep -q '^CRAWL4AI_API_TOKEN=CHANGE_ME' .env && echo token-ok
stat -c '%a' .env    # expect 600
docker compose config -q && echo compose-ok
```

### 1b. NAS stack managers (Dockge, Portainer, TrueNAS custom apps, and similar)

- **Dockge / folder-based managers:** put `docker-compose.yml` (rename to `compose.yaml` if the manager expects it)
  and `.env` in the stack's folder, then deploy from the UI. Keep `.env` owned by root (or the manager's user) with
  mode 600. Copy `scripts/`, `bin/` and `lib/` too if you will run rotation from the NAS.
- **Managers that take pasted YAML and env vars in a form (Portainer stacks, TrueNAS "custom app" YAML):** paste
  `docker-compose.yml`, and enter `CRAWL4AI_API_TOKEN`, `BIND_ADDRESS`, `CRAWL4AI_PORT` as stack environment variables.
  For VPN mode, paste a merged file instead (on any machine with Compose:
  `docker compose -f docker-compose.yml -f docker-compose.vpn.yml config > merged.yml`, then **remove the
  resolved secret values from merged.yml** and enter them as env vars in the form).
- Make sure the bind address you choose exists on the NAS (for Tailscale, the NAS itself must be on the tailnet).

## 2. Start in standalone mode

```sh
docker compose up -d
docker compose ps
```

**Check: health (no token needed).** Use your `BIND_ADDRESS` and `CRAWL4AI_PORT`. The first start can take
30-60 s while the browser pool warms up.

```sh
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:11235/health     # expect 200
```

**Check: auth is enforced.** A crawl without the token must be refused:

```sh
curl -s -o /dev/null -w '%{http_code}\n' -X POST http://127.0.0.1:11235/crawl \
  -H 'Content-Type: application/json' -d '{"urls":["https://example.com"]}'   # expect 401 (or 403)
```

**Check: it is not reachable where it should not be.** From another machine that is *not* meant to reach it
(or with the host's public/LAN IP if you bound to Tailscale), the same `/health` call must fail to connect.

## 3. Create the client token file (on each MCP client machine)

The MCP wrapper reads the token from a file that only the user can read.

```sh
install -d -m 700 ~/.config/crawl4ai
install -m 600 /dev/null ~/.config/crawl4ai/token
```

Copy the token into it without echoing it. If the client is the Docker host itself:

```sh
grep '^CRAWL4AI_API_TOKEN=' /path/to/private-crawl4ai-mcp/.env | cut -d= -f2- > ~/.config/crawl4ai/token
```

Otherwise transfer it over a secure channel (password manager, `scp` of a 600 file) and paste it into the file.

**Check: an authenticated request works, without the token appearing in the process list or output:**

```sh
printf 'header = "Authorization: Bearer %s"\n' "$(cat ~/.config/crawl4ai/token)" \
  | curl -s -K - -o /dev/null -w '%{http_code}\n' -X POST http://127.0.0.1:11235/crawl \
      -H 'Content-Type: application/json' -d '{"urls":["https://example.com"]}'     # expect 200
stat -c '%a' ~/.config/crawl4ai/token                                              # expect 600
```

## 4. Optional: VPN mode

All scraper traffic then leaves through a WireGuard VPN, and gluetun's firewall blocks everything else if the
tunnel drops.

1. In `.env`, uncomment and fill in the VPN section. Write the private key into the file with an editor; do not
   paste it into a shell command or chat.
   - `VPN_SERVICE_PROVIDER`: gluetun's provider name (e.g. `protonvpn`)
   - `WIREGUARD_PRIVATE_KEY`, `WIREGUARD_ADDRESSES`: the `PrivateKey` and `Address` lines from the provider's WireGuard config
   - `SERVER_COUNTRIES` / `SERVER_CITIES`: the server pool (comma-separated, spelled as gluetun lists them)
2. Switch modes (this stops the standalone container and recreates it inside the VPN namespace):

   ```sh
   docker compose down
   docker compose -f docker-compose.yml -f docker-compose.vpn.yml up -d
   ```

   To make plain `docker compose` use VPN mode from now on, add
   `COMPOSE_FILE=docker-compose.yml:docker-compose.vpn.yml` to `.env`.

**Check: the exit IP is the VPN's, not the host's.**

```sh
docker exec private-crawl4ai-mcp-gluetun wget -qO- http://127.0.0.1:8000/v1/publicip/ip   # VPN exit IP + location
curl -s https://api.ipify.org; echo                                                       # host's own IP: must differ
```

Then repeat the Step 2 checks (`/health` 200, unauthenticated crawl 401).

## 5. Optional: Tailscale-only access

To reach the API from your other devices without exposing it on the LAN or internet:

1. Install Tailscale on the Docker host and on each client, and sign them in to the same tailnet.
2. Set `BIND_ADDRESS` to the host's Tailscale IPv4 (`tailscale ip -4`) and re-run `docker compose up -d`
   (with both `-f` files in VPN mode). In VPN mode the port is published by gluetun, so this still applies.
3. Optionally restrict access further with Tailscale ACLs (only the devices that need it, port `CRAWL4AI_PORT`).

**Check:** from a tailnet client, `curl -s -o /dev/null -w '%{http_code}\n' http://<host-tailscale-ip>:11235/health`
returns 200; using the host's LAN IP returns a connection error.

Note: if the bind address does not exist when Docker starts (e.g. Tailscale comes up after Docker at boot), the
container fails to start with "cannot assign requested address". Restart the stack after Tailscale is up, or make
Docker start after Tailscale.

## 6. Exit-IP rotation (VPN mode only)

Run `scripts/rotate-exit-ip.sh` on the Docker host (or any shell that has the `docker` CLI pointed at that
daemon, e.g. inside a stack-manager container that has the Docker socket). It reads settings from `.env`.

```sh
scripts/rotate-exit-ip.sh "429 example.com"
# status=OK old=203.0.113.5 new=203.0.113.9 location=United_States/Chicago tries=1 took=14s
```

When to rotate: only for HTTP 429 or 403, or a challenge page (title "Just a moment...", `cf-chl` in the HTML,
"Attention Required", or a captcha iframe). Not for timeouts, DNS errors, 5xx errors, or Crawl4AI's own
"minimal_text" anti-bot flag on tiny pages. After `status=OK`, retry the URL once; if it is still blocked, stop
and report that the site blocks VPN IPs. Do not loop.

**Check:** in standalone mode the script prints `VPN mode not enabled, skipping` and exits 0. In VPN mode the
`new=` IP differs from `old=` and the Step 4 exit-IP check shows the new IP.

## 7. MCP client config

`bin/crawl4ai-mcp.sh` is a wrapper that connects an MCP client (stdio) to the server's MCP endpoint (SSE)
through `mcp-remote`. Use an absolute path to the script on the client machine; it needs the token file from
Step 3 and `npx`.

Wrapper variables (all optional): `CRAWL4AI_BASE_URL` (default `http://127.0.0.1:11235`), `CRAWL4AI_TOKEN_FILE`
(default `~/.config/crawl4ai/token`, or `$SECRETS_DIR/CRAWL4AI_API_TOKEN` if `SECRETS_DIR` is set),
`CRAWL4AI_MCP_PATH` (default `/mcp/sse`), `MCP_REMOTE_VERSION` (default `0.17.4`), `CRAWL4AI_MCP_PASSTHROUGH`
(set to `1` to skip `lib/mcp-filter.mjs`).

By default the wrapper runs the stream through `lib/mcp-filter.mjs` (Node 18+, no dependencies): the `md` tool
defaults to `f=raw` (plain markdown), output starts with a `Source: <url>` line, and the tool descriptions warn that
`fit`/`bm25` are for prose only and can drop table cells or columns. Use `raw` for tables, versions and prices.
See the README section "Why raw markdown is the default".

**Check the wrapper first** (it should start and wait on stdin; press Ctrl-C after a few seconds; a missing or
loose token file fails immediately with a clear message):

```sh
CRAWL4AI_BASE_URL=http://127.0.0.1:11235 /path/to/private-crawl4ai-mcp/bin/crawl4ai-mcp.sh
```

### Grok Bot

Add a custom MCP connector that runs a local command (stdio) on the machine that holds the token file:

- command: `/path/to/private-crawl4ai-mcp/bin/crawl4ai-mcp.sh`
- environment: `CRAWL4AI_BASE_URL=http://<bind-address>:11235` and, if not the default,
  `CRAWL4AI_TOKEN_FILE=/path/to/token`

Never put the token itself in the connector settings.

### Claude Desktop

Edit `claude_desktop_config.json` (macOS: `~/Library/Application Support/Claude/`, Windows: `%APPDATA%\Claude\`;
on Windows run the wrapper through WSL or Git Bash), then restart Claude Desktop:

```json
{
  "mcpServers": {
    "crawl4ai": {
      "command": "/path/to/private-crawl4ai-mcp/bin/crawl4ai-mcp.sh",
      "env": {
        "CRAWL4AI_BASE_URL": "http://<bind-address>:11235",
        "CRAWL4AI_TOKEN_FILE": "/Users/you/.config/crawl4ai/token"
      }
    }
  }
}
```

### Cursor

Add the same block to `~/.cursor/mcp.json` (all projects) or `.cursor/mcp.json` in a project, then enable the
server in Cursor's MCP settings.

**Check:** the client lists the Crawl4AI tools (e.g. `md`, `html`, `screenshot`, `pdf`, `execute_js`, `crawl`,
`ask`), and a call such as `md` on `https://example.com` returns the page as Markdown.

## Variables

| Variable | Used by | Meaning |
|---|---|---|
| `CRAWL4AI_API_TOKEN` | compose | **Required.** Bearer token for every API call. Blank or `CHANGE_ME...` is refused. |
| `BIND_ADDRESS` | compose | Host interface the API is published on (`127.0.0.1`, a LAN IP, or a Tailscale IP). |
| `CRAWL4AI_PORT` | compose | Host port for the API (default 11235). |
| `CRAWL4AI_VERSION` | compose | `unclecode/crawl4ai` image tag (default 0.9.6). |
| `CRAWL4AI_CONTAINER` | compose, rotation | Container name (default `private-crawl4ai-mcp`). |
| `CRAWL4AI_CPUS`, `CRAWL4AI_MEMORY` | compose | Resource limits (defaults 3.0 CPUs, 2560M). |
| `CRAWL4AI_ALLOW_DEEP_CRAWL` | compose | Allow deep crawls (server clamps still apply; default true). |
| `VPN_SERVICE_PROVIDER` | VPN | gluetun provider name (default `protonvpn`). |
| `WIREGUARD_PRIVATE_KEY` | VPN | **Secret.** WireGuard private key from the provider config. |
| `WIREGUARD_ADDRESSES` | VPN | WireGuard interface address from the provider config. |
| `SERVER_COUNTRIES`, `SERVER_CITIES` | VPN | Server pool for exit IPs; each reconnect picks a random match. |
| `GLUETUN_VERSION` | VPN | `qmcgaw/gluetun` image tag (default v3.41.3). |
| `GLUETUN_CONTAINER` | VPN, rotation | gluetun container name (default `private-crawl4ai-mcp-gluetun`). |
| `TZ` | VPN | Time zone for gluetun logs (default UTC). |
| `ROTATE_AVOID_IPS` | rotation | Space-separated public IPs never to land on (e.g. another VPN's exit, your home IP). |
| `ROTATE_COOLDOWN_SECONDS`, `ROTATE_MAX_PER_HOUR`, `ROTATE_MAX_PER_DAY` | rotation | Guards (defaults 120, 10, 40). |
| `ROTATE_MAX_TRIES`, `ROTATE_WAIT_SECONDS` | rotation | Reconnect attempts and seconds to wait for a new IP (defaults 3, 30). |
| `ROTATE_STATE_DIR` | rotation | Lock, state and log folder (default `./.rotate-state`, git-ignored). |
| `COMPOSE_FILE`, `COMPOSE_PROJECT_NAME` | compose | Standard Compose settings; the project name defaults to `private-crawl4ai-mcp`. |

## Common failures and fixes

| Symptom | Cause | Fix |
|---|---|---|
| `required variable CRAWL4AI_API_TOKEN is missing a value` | token blank in `.env` | Do Step 1's token generation. |
| Container restarts; logs say `CRAWL4AI_API_TOKEN is blank or still a CHANGE_ME placeholder`; exit code 64 | the startup guard saw a placeholder | Generate a real token (Step 1), then `docker compose up -d`. |
| `required variable WIREGUARD_ADDRESSES/WIREGUARD_PRIVATE_KEY is missing a value` | VPN mode without VPN values | Fill in the VPN section of `.env` (Step 4), or start without the VPN override. |
| `yaml: unknown tag !reset` or ports error in VPN mode | Compose older than 2.24.4 | Upgrade Docker Compose. |
| `cannot assign requested address` on start | `BIND_ADDRESS` not present on the host (often Tailscale not up yet) | Check `ip addr`; start Tailscale first, then the stack. |
| `port is already allocated` | another service on `CRAWL4AI_PORT` | Pick a free port in `.env`. |
| `container name ... is already in use` | a second copy or an old container | Use `-p <name>` and different `CRAWL4AI_CONTAINER` / `GLUETUN_CONTAINER`, or remove the old container (ask the user first). |
| gluetun unhealthy, crawl4ai never starts | wrong key/address, unknown server filter, or no `/dev/net/tun` | `docker logs private-crawl4ai-mcp-gluetun`; fix the `.env` values or server names. |
| `/health` OK but crawls time out in VPN mode | tunnel down or DNS blocked | Check gluetun logs and the exit-IP check; gluetun restarts the VPN on health failure. |
| 401 from the MCP client | token file differs from `.env` | Re-copy the token (Step 3). |
| Wrapper says the token file has mode 644 | file readable by others | `chmod 600 ~/.config/crawl4ai/token` |
| Wrapper: `npx` not found | Node.js missing on the client | Install Node.js 18+. |
| Site returns 429/403 or a Cloudflare "Just a moment..." page | the site rate-limits or blocks the exit IP | VPN mode: `scripts/rotate-exit-ip.sh "429 example.com"`, retry once, then back off. Standalone: wait, or enable VPN mode. |
| Rotation prints `COOLDOWN` (exit 4) / `LIMIT` (exit 5) / `BUSY` (exit 3) | guards | Wait `retry_in` seconds / stop rotating for now / wait about 30 s. |
| Rotation prints `FAILED` (exit 6) | no new IP within the wait | The tunnel is left running and non-VPN traffic stays blocked; check gluetun logs and try later. |
| Crawl of a private/internal address is refused | Crawl4AI's SSRF guard (intended) | Leave it on. |

## What NOT to expose publicly

- The API port: no `0.0.0.0` bind on an internet-facing host, no router port forwards, no public reverse proxy or
  tunnel without extra authentication in front. Private network only (localhost, LAN, Tailscale).
- gluetun's control API: it listens on `127.0.0.1:8000` inside the VPN namespace only. Do not publish port 8000.
- Secrets: `.env`, the WireGuard private key and config files, and token files. Never commit, paste or log them.
- `CRAWL4AI_ALLOW_INTERNAL_URLS`: leave unset so the scraper cannot be used to reach your internal network.
