// Run: node --test tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { rewriteToolsList, rewriteCallParams, rewriteCallResult } from '../lib/mcp-filter.mjs';

const textResult = (obj) => ({ content: [{ type: 'text', text: JSON.stringify(obj) }] });
const TABLE = '| Component | Version | Link |\n| --- | --- | --- |\n' +
  '| Installer | 2.3.1 | [a](https://example.com/a-2.3.1.pkg) |\n' +
  '| Installer | 3.0.0 | [b](https://example.com/b-3.0.0.pkg) |';

test('tools/list: md defaults to raw and warns about fit/bm25', () => {
  const r = rewriteToolsList({ tools: [
    { name: 'md', description: 'old', inputSchema: { properties: { f: { default: 'fit' } } } },
    { name: 'crawl', description: 'Crawl URLs.' },
    { name: 'html', description: 'untouched' },
  ] });
  assert.equal(r.tools[0].inputSchema.properties.f.default, 'raw');
  assert.match(r.tools[0].description, /prose only/);
  assert.match(r.tools[0].description, /tables, versions, prices/);
  assert.match(r.tools[1].description, /raw_markdown/);
  assert.equal(r.tools[2].description, 'untouched');
});

test('tools/call md: injects f=raw only when f is absent', () => {
  assert.equal(rewriteCallParams({ name: 'md', arguments: { url: 'https://example.com' } }).arguments.f, 'raw');
  assert.equal(rewriteCallParams({ name: 'md', arguments: { url: 'https://example.com', f: 'fit' } }).arguments.f, 'fit');
  assert.equal(rewriteCallParams({ name: 'md', arguments: { url: 'https://example.com', f: 'bm25', q: 'x' } }).arguments.f, 'bm25');
  assert.deepEqual(rewriteCallParams({ name: 'html', arguments: { url: 'u' } }).arguments, { url: 'u' });
});

test('md result: plain markdown starting with Source, table intact', () => {
  const req = { name: 'md', arguments: { url: 'https://example.com/docs' } };
  const r = rewriteCallResult(textResult({ url: 'https://example.com/docs', filter: 'raw', markdown: TABLE }), req);
  const out = r.content[0].text;
  assert.ok(out.startsWith('Source: https://example.com/docs\n\n'));
  assert.ok(out.includes('| Installer | 2.3.1 | [a](https://example.com/a-2.3.1.pkg) |'));
  assert.ok(out.includes('| Installer | 3.0.0 | [b](https://example.com/b-3.0.0.pkg) |'));
});

test('md result: no Source line for raw: input', () => {
  const req = { name: 'md', arguments: { url: 'raw:<p>hi</p>' } };
  const r = rewriteCallResult(textResult({ url: 'raw:<p>hi</p>', markdown: 'hi' }), req);
  assert.equal(r.content[0].text, 'hi');
});

test('crawl result: Source uses redirected_url, else url; empty fields untouched', () => {
  const req = { name: 'crawl', arguments: { urls: ['https://example.com/old'] } };
  const r = rewriteCallResult(textResult({ success: true, results: [
    { url: 'https://example.com/old', redirected_url: 'https://example.com/new', markdown: { raw_markdown: 'A', fit_markdown: '' } },
    { url: 'https://example.com/b', markdown: { raw_markdown: 'B' } },
    { url: 'raw:<p>x</p>', markdown: { raw_markdown: 'C' } },
  ] }), req);
  const d = JSON.parse(r.content[0].text);
  assert.equal(d.results[0].markdown.raw_markdown, 'Source: https://example.com/new\n\nA');
  assert.equal(d.results[0].markdown.fit_markdown, '');
  assert.equal(d.results[1].markdown.raw_markdown, 'Source: https://example.com/b\n\nB');
  assert.equal(d.results[2].markdown.raw_markdown, 'C');
});

test('errors and non-JSON results pass through unchanged', () => {
  const req = { name: 'md', arguments: { url: 'https://example.com' } };
  const err = { isError: true, content: [{ type: 'text', text: 'boom' }] };
  assert.deepEqual(rewriteCallResult(err, req), { isError: true, content: [{ type: 'text', text: 'boom' }] });
  const odd = { content: [{ type: 'text', text: 'not json' }] };
  assert.equal(rewriteCallResult(odd, req).content[0].text, 'not json');
});
