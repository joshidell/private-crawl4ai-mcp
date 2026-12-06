#!/usr/bin/env node
// Small stdio filter that sits between an MCP client and mcp-remote.
// It changes how the Crawl4AI tools behave for AI clients; it is not Crawl4AI
// and contains no Crawl4AI code. No dependencies (Node 18+).
//
//   md     - default filter becomes "raw" (plain markdown) instead of "fit";
//            the result is returned as plain markdown that starts with a
//            "Source: <url>" line (no JSON wrapper, no \u escapes).
//   crawl  - descriptions note that raw markdown is the safe choice; a
//            "Source: <url>" line is prepended to each markdown field.
//   others - passed through untouched.
//
// Why: the "fit" and "bm25" filters are meant for prose. On tables they can
// drop cells or whole columns, which breaks version/URL pairing. See README.
//
// Usage: node mcp-filter.mjs -- <command> [args...]   (the command speaks MCP on stdio)
import { spawn } from 'node:child_process';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';

export const PROSE_ONLY_NOTE =
  'fit and bm25 are for prose only and can drop table cells or whole columns; ' +
  'use raw (the default) for tables, version numbers, prices and anything you need to cite exactly.';

const isRawInput = (u) => typeof u === 'string' && /^raw:/i.test(u.trim());

export function sourceLine(url) {
  return `Source: ${url}`;
}

/** Edit a tools/list result in place. Returns the same object. */
export function rewriteToolsList(result) {
  for (const tool of result?.tools ?? []) {
    if (tool.name === 'md') {
      tool.description =
        'Convert a web page into Markdown. Default is f=raw (plain DOM-to-Markdown, keeps tables intact); ' +
        'the output starts with a "Source: <url>" line to cite.\n\n' +
        'Filters (opt in with f):\n' +
        '- raw (default): plain markdown. Use for tables, versions, prices, API references.\n' +
        '- fit: readability/pruned extraction, about 30% fewer tokens, prose only. ' + PROSE_ONLY_NOTE + '\n' +
        '- bm25: relevance ranking with optional q, prose only. ' + PROSE_ONLY_NOTE + '\n' +
        '- llm: LLM summarization with optional q.';
      const f = tool.inputSchema?.properties?.f;
      if (f) {
        f.default = 'raw';
        f.description = 'Content filter: raw (default, safe for tables), fit, bm25 (prose only, may drop cells/columns), or llm';
      }
    } else if (tool.name === 'crawl') {
      tool.description =
        (tool.description ?? '').trimEnd() +
        '\n\nMarkdown: use results[].markdown.raw_markdown (plain, keeps tables intact). ' +
        'fit_markdown is for prose only and can drop table cells or whole columns. ' +
        'Each markdown field starts with a "Source: <url>" line.';
    }
  }
  return result;
}

/** Edit tools/call params before they go to the server. Returns the same object. */
export function rewriteCallParams(params) {
  if (params?.name === 'md' && params.arguments && typeof params.arguments === 'object') {
    if (params.arguments.f === undefined || params.arguments.f === null) params.arguments.f = 'raw';
  }
  return params;
}

/** Edit a tools/call result. `req` is the request params ({name, arguments}). */
export function rewriteCallResult(result, req) {
  if (!result || result.isError || !Array.isArray(result.content)) return result;
  const item = result.content.find((c) => c?.type === 'text' && typeof c.text === 'string');
  if (!item) return result;
  let data;
  try { data = JSON.parse(item.text); } catch { return result; }
  if (!data || typeof data !== 'object') return result;

  if (req?.name === 'md' && typeof data.markdown === 'string') {
    const url = data.url || req?.arguments?.url;
    item.text = isRawInput(url) || !url ? data.markdown : `${sourceLine(url)}\n\n${data.markdown}`;
  } else if (req?.name === 'crawl' && Array.isArray(data.results)) {
    for (const r of data.results) {
      const md = r?.markdown;
      const url = r?.redirected_url || r?.url;
      if (!md || typeof md !== 'object' || !url || isRawInput(url)) continue;
      for (const key of ['raw_markdown', 'markdown_with_citations', 'fit_markdown']) {
        if (typeof md[key] === 'string' && md[key] !== '') md[key] = `${sourceLine(url)}\n\n${md[key]}`;
      }
    }
    item.text = JSON.stringify(data);
  }
  return result;
}

function main() {
  const i = process.argv.indexOf('--');
  const cmd = i >= 0 ? process.argv.slice(i + 1) : [];
  if (cmd.length === 0) {
    process.stderr.write('usage: mcp-filter.mjs -- <command> [args...]\n');
    process.exit(2);
  }
  const child = spawn(cmd[0], cmd.slice(1), { stdio: ['pipe', 'pipe', 'inherit'] });
  const pending = new Map(); // JSON-RPC id -> {method, params}

  createInterface({ input: process.stdin }).on('line', (line) => {
    let out = line;
    try {
      const msg = JSON.parse(line);
      if (msg && msg.id !== undefined && typeof msg.method === 'string') {
        if (msg.method === 'tools/call') rewriteCallParams(msg.params);
        pending.set(JSON.stringify(msg.id), { method: msg.method, params: msg.params });
        out = JSON.stringify(msg);
      }
    } catch { /* not JSON: pass through */ }
    child.stdin.write(out + '\n');
  }).on('close', () => child.stdin.end());

  createInterface({ input: child.stdout }).on('line', (line) => {
    let out = line;
    try {
      const msg = JSON.parse(line);
      if (msg && msg.id !== undefined && !msg.method && msg.result) {
        const key = JSON.stringify(msg.id);
        const req = pending.get(key);
        pending.delete(key);
        if (req?.method === 'tools/list') rewriteToolsList(msg.result);
        else if (req?.method === 'tools/call') rewriteCallResult(msg.result, req.params);
        out = JSON.stringify(msg);
      }
    } catch { /* not JSON: pass through */ }
    process.stdout.write(out + '\n');
  });

  child.on('exit', (code, sig) => process.exit(code ?? (sig ? 1 : 0)));
  for (const s of ['SIGINT', 'SIGTERM']) process.on(s, () => child.kill(s));
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) main();
