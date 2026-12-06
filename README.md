# private-crawl4ai-mcp

A self-hosted [Crawl4AI](https://github.com/unclecode/crawl4ai) web scraper for a private network, with an
**optional** WireGuard VPN, an exit-IP rotation script, and an MCP stdio bridge so AI clients can use it.

**Setting this up with an AI assistant?** Point it at [AGENTS.md](AGENTS.md), a step-by-step guide with checks and fixes.

This repository only configures and wraps other projects. It vendors none of their code (see [Credits](#credits--third-party)).

- **Standalone mode** (default): `docker compose up -d` runs Crawl4AI by itself, published on the address and port you choose.
- **VPN mode** (opt-in): an override file puts Crawl4AI behind a [gluetun](https://github.com/qdm12/gluetun)
  WireGuard container. All scraper traffic leaves through the VPN, and if the tunnel drops there is no route out.
- **Rotation**: `scripts/rotate-exit-ip.sh` reconnects the VPN to get a fresh exit IP when a site blocks you.
- **MCP bridge**: `bin/crawl4ai-mcp.sh` is a small wrapper that connects an MCP client (stdio) to Crawl4AI's MCP endpoint, with the API token read from a file. It also makes plain markdown the default (see [below](#why-raw-markdown-is-the-default)). It is not Crawl4AI itself.

## Architecture

```
MCP client --stdio--> bin/crawl4ai-mcp.sh --HTTP + Bearer token--> BIND_ADDRESS:CRAWL4AI_PORT
                                                                            |
 standalone:  crawl4ai container                                            |
 VPN mode:    gluetun container (WireGuard, kill switch) <-- crawl4ai shares its network namespace
                                   |
                                   +--> internet (via the VPN exit IP)
```

The API is meant for a **private network only**: this host (`127.0.0.1`), your LAN, or an overlay such as
Tailscale. Set `BIND_ADDRESS` to the IP of that interface. Do not publish it to the internet.

## Get the code

```bash
git clone https://github.com/joshidell/private-crawl4ai-mcp.git
cd private-crawl4ai-mcp
```

## Setup (standalone)

Requires Docker with Compose v2.

```sh
cp .env.example .env
chmod 600 .env
# edit .env: set CRAWL4AI_API_TOKEN (openssl rand -hex 32) and BIND_ADDRESS;
# optionally CRAWL4AI_PORT (default 11235) and CRAWL4AI_CONTAINER (default private-crawl4ai-mcp)
docker compose up -d
curl -s "http://127.0.0.1:11235/health"      # use your BIND_ADDRESS / CRAWL4AI_PORT
```

Token checks are basic: Compose stops with an error if `CRAWL4AI_API_TOKEN` is unset or blank, and a startup
guard in the container exits (code 64, reason in `docker compose logs`; the restart policy keeps retrying until you
fix `.env`) if the token is blank or still starts with `CHANGE_ME`.
Neither checks the token's strength, so generate a long random value. Compose interpolation cannot match a prefix,
which is why the `CHANGE_ME` check runs at container start rather than at `docker compose config` time.

The Compose project name is fixed to `private-crawl4ai-mcp` (the `name:` key in `docker-compose.yml`). To run a
second copy or use another name, pass `-p <name>` (or set `COMPOSE_PROJECT_NAME`), which overrides it; also set a
different `CRAWL4AI_CONTAINER` (and `GLUETUN_CONTAINER` in VPN mode), because container names must be unique per host.
 The container runs as a non-root user with a read-only
root filesystem, all capabilities dropped, and Crawl4AI's SSRF guard left on (it blocks crawls of private/internal addresses).

## Setup (VPN mode)

Requires Docker Compose v2.24.4+ (the override uses the `!reset` tag) and a WireGuard-capable VPN account
supported by gluetun (the example uses Proton VPN; see the gluetun wiki for other providers and their variables).

1. In `.env`, uncomment the VPN section and set `WIREGUARD_PRIVATE_KEY` and `WIREGUARD_ADDRESSES` (both required;
   Compose stops with an error if either is blank), `VPN_SERVICE_PROVIDER`, and the server pool with
   `SERVER_COUNTRIES` and/or `SERVER_CITIES` (comma-separated, spelled as gluetun lists them; empty means any server).
   Optionally set `GLUETUN_CONTAINER` (default `private-crawl4ai-mcp-gluetun`).
2. Start both files together:

   ```sh
   docker compose -f docker-compose.yml -f docker-compose.vpn.yml up -d
   ```

3. Check the exit IP is the VPN's, not yours:

   ```sh
   docker exec private-crawl4ai-mcp-gluetun wget -qO- http://127.0.0.1:8000/v1/publicip/ip
   ```

To go back to standalone, run `docker compose -f docker-compose.yml -f docker-compose.vpn.yml down`, then
`docker compose up -d`. Tip: add `COMPOSE_FILE=docker-compose.yml:docker-compose.vpn.yml` to `.env` to make plain
`docker compose` commands use VPN mode.

## Rotating the exit IP

```sh
scripts/rotate-exit-ip.sh "429 example.com"
# status=OK old=203.0.113.5 new=203.0.113.9 location=United_States/Chicago tries=1 took=14s
```

Rotate only when a site blocks you: HTTP 429/403, or a challenge page (Cloudflare "Just a moment...", captcha).
Do not rotate for timeouts, DNS errors, or 5xx responses. The script:

- does nothing in standalone mode: it prints `VPN mode not enabled, skipping` and exits 0;
- reconnects gluetun through its loopback control API, so it picks a random server from your configured pool;
- retries up to `ROTATE_MAX_TRIES` times if the IP is unchanged, was used in the last 5 rotations, or is in `ROTATE_AVOID_IPS`;
- enforces one rotation at a time, a cooldown, and per-hour and per-day caps (all configurable in `.env`).

| Status | Exit | Meaning |
|---|---|---|
| `OK` | 0 | New exit IP. Retry the failed URL once; if it is still blocked, back off. |
| (skip message) | 0 | VPN mode is not running. |
| `BUSY` | 3 | Another rotation is running. Wait about 30 s. |
| `COOLDOWN` | 4 | Wait `retry_in` seconds. |
| `LIMIT` | 5 | Hourly or daily cap reached. Stop rotating. |
| `FAILED` | 6 | No new IP came back. The tunnel is left running; non-VPN traffic stays blocked. |

Rotation interrupts in-flight crawls for roughly 10-15 seconds.

## MCP client config

`bin/crawl4ai-mcp.sh` needs Node.js (`npx`) and runs [`mcp-remote`](https://www.npmjs.com/package/mcp-remote).
Put the token in a file only you can read:

```sh
install -d -m 700 ~/.config/crawl4ai
install -m 600 /dev/null ~/.config/crawl4ai/token
# paste the same value as CRAWL4AI_API_TOKEN into that file
```

Then register the bridge in your MCP client:

```json
{
  "mcpServers": {
    "crawl4ai": {
      "command": "/path/to/private-crawl4ai-mcp/bin/crawl4ai-mcp.sh",
      "env": {
        "CRAWL4AI_BASE_URL": "http://<your-bind-address>:11235",
        "CRAWL4AI_TOKEN_FILE": "/home/you/.config/crawl4ai/token"
      }
    }
  }
}
```

The bridge fails with a clear message if the token file is missing, empty, or readable by others. The token
is passed to `mcp-remote` through an environment variable, so it never appears in process arguments or in the
client config, and the script never prints it. Plain `http://` is accepted so you can reach a private-network
address; use `https://` through a reverse proxy for anything else.

## Why raw markdown is the default

Crawl4AI's `md` tool defaults to the `fit` filter, which is great for articles but can silently damage tables.
`lib/mcp-filter.mjs` (run by `bin/crawl4ai-mcp.sh`) therefore changes three things for MCP clients:

- `md` defaults to `f=raw` (plain markdown). `fit`, `bm25` and `llm` stay available: pass `f` explicitly. The tool
  descriptions say that `fit` and `bm25` are for prose only and can drop table cells or whole columns.
- `md` returns plain markdown that starts with `Source: <url>` so the agent can cite the page. The crawl tool
  prepends the same line (using `redirected_url`, else `url`) to each markdown field. `raw:` HTML input gets no Source line.
- Everything else (`html`, `pdf`, `screenshot`, `execute_js`, `ask`) passes through untouched.

Benchmark (cl100k tokens, one run on 2026-12-05, Crawl4AI 0.9.6; the second page is live, so its numbers will drift):

| Page | Raw HTML | Plain (`raw`) | `fit` | `bm25` |
|---|---|---|---|---|
| Test docs page (nav/sidebar/footer + a table where "Installer" appears twice, 2.3.1 and 3.0.0, each with its own link) | 2,853 | 1,313 (54% saved), both version/URL pairs correct | 445 (84% saved), dropped a link cell so a row shifted columns | 155 (95% saved), table garbled |
| Node.js previous-releases page (public) | 110,052 | 3,082 (97.2% saved), 25/25 version/link pairs correct | dropped the version column | not tested |

Plain markdown saves most of the tokens on bloated pages and keeps each row's version next to its own link. The
extra savings from `fit` and `bm25` were not worth a wrong citation. The method follows a suggestion from
[@jul1anodev](https://x.com/jul1anodev/status/2129361126102274075): put the same label in two table rows with
different versions and links, then check the Markdown still cites the right one.

To get the server's own defaults back (no filter, no Source line), set `CRAWL4AI_MCP_PASSTHROUGH=1`. The filter
needs Node.js 18+ and has no dependencies. Run its tests with `node --test tests/*.test.mjs`.

## Security notes

- Keep this server **private**. Do not forward its port on a router or bind it to `0.0.0.0` on an internet-facing host.
- Every API call needs the Bearer token. Use a long random value and keep it only in `.env` and the bridge's token file.
- `.env`, WireGuard configs, and token files are git-ignored. Never commit them.
- Crawl4AI's SSRF guard stays on, so it will not fetch private or internal addresses. Leave
  `CRAWL4AI_ALLOW_INTERNAL_URLS` unset unless you understand the risk.
- A VPN hides your own IP from scraped sites; it is not authorization to scrape. Respect each site's terms and `robots.txt`.
- Pin image versions (`CRAWL4AI_VERSION`, `GLUETUN_VERSION`) and review upgrades before applying them.

## Files

| File | Purpose |
|---|---|
| `AGENTS.md` | End-to-end setup guide for AI assistants, with checks and fixes |
| `docker-compose.yml` | Crawl4AI, standalone |
| `docker-compose.vpn.yml` | Override: gluetun WireGuard VPN, Crawl4AI routed through it |
| `.env.example` | Configuration template (placeholders only) |
| `scripts/rotate-exit-ip.sh` | Exit-IP rotation (VPN mode only) |
| `bin/crawl4ai-mcp.sh` | MCP stdio wrapper for the Crawl4AI MCP endpoint, token-file auth |
| `lib/mcp-filter.mjs` | Stdio filter: `md` defaults to raw markdown, adds a `Source:` line |
| `tests/mcp-filter.test.mjs` | Unit tests for the filter (`node --test tests/*.test.mjs`) |
| `lib/token-file.sh` | Token-file checks used by the wrapper (exists, non-empty, mode 600) |

## Credits / Third-party

This repository does not copy or vendor any upstream code. It contains Compose files that reference
published container images, and shell scripts that invoke other tools. Each project below keeps its own license.

| Project | Used for | License |
|---|---|---|
| [Crawl4AI](https://github.com/unclecode/crawl4ai) by UncleCode, image `unclecode/crawl4ai` | The scraper itself (pulled as a container image) | Apache-2.0, plus the project's attribution requirement (below) |
| [gluetun](https://github.com/passteque/gluetun) (formerly qdm12/gluetun) by Quentin McGaw, image `qmcgaw/gluetun` | WireGuard VPN client container for VPN mode | MIT |
| [mcp-remote](https://github.com/punkpeye/mcp-remote) (npm `mcp-remote`) | Run through `npx` by the wrapper to bridge stdio to the SSE endpoint | MIT |
| [Docker Compose](https://github.com/docker/compose) / Docker Engine | Run the stacks | Apache-2.0 |
| Node.js (`npx`), `curl`, `wget` | Invoked by the scripts; not bundled | Their own licenses |

Crawl4AI's license asks that distributions and public uses of the software include this notice, so it is repeated here:

> This product includes software developed by UncleCode (https://x.com/unclecode) as part of the Crawl4AI project (https://github.com/unclecode/crawl4ai).

This project is not affiliated with or endorsed by Crawl4AI, gluetun, mcp-remote, or any VPN provider. Names are used
only to describe what the files connect to. `bin/crawl4ai-mcp.sh` is a wrapper that connects an MCP client to Crawl4AI;
it is not Crawl4AI. The images and `mcp-remote` are downloaded at run time from their own registries and are never
stored in this repository.

## License

MIT (see `LICENSE`). Third-party software keeps its own licenses, listed above.
