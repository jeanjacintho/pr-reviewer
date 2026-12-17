'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');
const { createServer } = require('../server');

const VALID = { repos: [{ repo: 'o/a', enabled: true, trusted_users: ['alice'], engine: 'codex', depth: 'quick', model: '', effort: '', test_cmd: '' }] };

async function withServer(fn) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'dash-'));
  fs.mkdirSync(path.join(root, 'state'));
  const engines = () => [{ id: 'codex', installed: true }];
  const server = createServer({ root, engines });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const port = server.address().port;
  try {
    await fn({ root, port, file: path.join(root, 'repos.json') });
  } finally {
    await new Promise((resolve) => server.close(resolve));
    fs.rmSync(root, { recursive: true, force: true });
  }
}

function request(port, { method = 'GET', url = '/', headers = {}, body } = {}) {
  return new Promise((resolve, reject) => {
    const req = http.request({ host: '127.0.0.1', port, method, path: url, headers: { Host: `127.0.0.1:${port}`, ...headers } }, (res) => {
      let text = '';
      res.on('data', (chunk) => (text += chunk));
      res.on('end', () => {
        const json = /json/.test(res.headers['content-type'] || '');
        resolve({ status: res.statusCode, headers: res.headers, text, body: json && text ? JSON.parse(text) : null });
      });
    });
    req.on('error', reject);
    req.end(body);
  });
}

const put = (port, payload, headers = {}) =>
  request(port, { method: 'PUT', url: '/api/repos', headers: { 'Content-Type': 'application/json', ...headers }, body: typeof payload === 'string' ? payload : JSON.stringify(payload) });

test('GET /api/repos returns an empty list when the file is missing', () =>
  withServer(async ({ port }) => {
    const res = await request(port, { url: '/api/repos' });
    assert.deepEqual([res.status, res.body], [200, { repos: [] }]);
  }));

test('PUT /api/repos stores the normalized settings atomically', () =>
  withServer(async ({ port, root, file }) => {
    const res = await put(port, { repos: [{ repo: 'o/a', trusted_users: ['alice'], extra: 1 }] });
    assert.deepEqual([res.status, res.body], [200, VALID]);
    assert.deepEqual(JSON.parse(fs.readFileSync(file, 'utf8')), VALID);
    assert.deepEqual(fs.readdirSync(root).filter((name) => name.includes('tmp')), []);
    assert.deepEqual((await request(port, { url: '/api/repos' })).body, VALID);
  }));

test('a failed write keeps the previous settings byte for byte', () =>
  withServer(async ({ port, root, file }) => {
    const before = JSON.stringify(VALID);
    fs.writeFileSync(file, before);
    fs.chmodSync(root, 0o555);
    try {
      const res = await put(port, { repos: [{ repo: 'o/other' }] });
      assert.equal(res.status, 500);
    } finally {
      fs.chmodSync(root, 0o755);
    }
    assert.equal(fs.readFileSync(file, 'utf8'), before);
    assert.deepEqual(fs.readdirSync(root).filter((name) => name.includes('tmp')), []);
  }));

test('invalid settings are rejected and leave the file unchanged', () =>
  withServer(async ({ port, file }) => {
    fs.writeFileSync(file, JSON.stringify(VALID));
    for (const payload of [{ repos: [{ repo: '../r' }] }, { repos: 'x' }, '{not json', '[]']) {
      const res = await put(port, payload);
      assert.equal(res.status, 400, JSON.stringify(payload));
      assert.ok(res.body.errors.length > 0);
    }
    assert.deepEqual(JSON.parse(fs.readFileSync(file, 'utf8')), VALID);
  }));

test('requests from foreign pages are refused and change nothing', () =>
  withServer(async ({ port, file }) => {
    const origin = await put(port, VALID, { Origin: 'https://evil.example' });
    assert.equal(origin.status, 403);
    const host = await put(port, VALID, { Host: `evil.example:${port}` });
    assert.equal(host.status, 403);
    assert.equal((await request(port, { url: '/api/repos', headers: { Host: 'evil.example' } })).status, 403);
    assert.equal(fs.existsSync(file), false);
    const own = await put(port, VALID, { Origin: `http://localhost:${port}`, Host: `localhost:${port}` });
    assert.equal(own.status, 200);
  }));

test('PUT needs a JSON content type and a bounded body', () =>
  withServer(async ({ port, file }) => {
    const wrongType = await request(port, { method: 'PUT', url: '/api/repos', headers: { 'Content-Type': 'text/plain' }, body: JSON.stringify(VALID) });
    assert.equal(wrongType.status, 415);
    const huge = await put(port, JSON.stringify({ repos: [], pad: 'x'.repeat(70 * 1024) }));
    assert.equal(huge.status, 413);
    assert.equal(fs.existsSync(file), false);
  }));

test('GET /api/repos reports a damaged file instead of crashing', () =>
  withServer(async ({ port, file }) => {
    fs.writeFileSync(file, '{broken');
    const res = await request(port, { url: '/api/repos' });
    assert.equal(res.status, 500);
    assert.match(res.body.error, /repos\.json/);
  }));

test('GET /api/activity lists reviews newest first and the log tail', () =>
  withServer(async ({ port, root }) => {
    const reviewed = { 'o/a#1': { sha: 'aaa', at: '2026-10-30T10:00:00Z' }, 'o/b#22': { sha: 'bbb', at: '2026-10-31T10:00:00Z' } };
    fs.writeFileSync(path.join(root, 'state', 'reviewed.json'), JSON.stringify(reviewed));
    const lines = Array.from({ length: 250 }, (_, i) => `line ${i}`);
    fs.writeFileSync(path.join(root, 'state', 'poll.log'), lines.join('\n') + '\n');
    const res = await request(port, { url: '/api/activity' });
    assert.equal(res.status, 200);
    assert.deepEqual(res.body.reviews, [
      { repo: 'o/b', pr: 22, sha: 'bbb', at: '2026-10-31T10:00:00Z' },
      { repo: 'o/a', pr: 1, sha: 'aaa', at: '2026-10-30T10:00:00Z' },
    ]);
    assert.equal(res.body.log.length, 200);
    assert.equal(res.body.log[199], 'line 249');
  }));

test('GET /api/activity works with no state yet', () =>
  withServer(async ({ port }) => {
    const res = await request(port, { url: '/api/activity' });
    const empty = { calls: 0, input_tokens: 0, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 0, num_turns: 0 };
    assert.deepEqual([res.status, res.body], [200, { reviews: [], log: [], usage: { all: empty, last5h: empty, by_repo: {} } }]);
  }));

test('GET /api/activity summarizes Claude usage over the last five hours', () =>
  withServer(async ({ port, root }) => {
    const now = Date.now();
    const records = [
      { at: new Date(now - 3600 * 1000).toISOString(), repo: 'o/a', input_tokens: 10, cache_creation_input_tokens: 5, cache_read_input_tokens: 20, output_tokens: 30, num_turns: 2 },
      { at: new Date(now - 6 * 3600 * 1000).toISOString(), repo: 'o/a', input_tokens: 1, cache_creation_input_tokens: 2, cache_read_input_tokens: 3, output_tokens: 4, num_turns: 1 },
      { at: new Date(now - 3600 * 1000).toISOString(), repo: 'O/B', input_tokens: 7, output_tokens: 8 },
    ];
    fs.writeFileSync(path.join(root, 'state', 'usage.jsonl'), `${records.map((record) => JSON.stringify(record)).join('\n')}\nnot json\n[]\n`);
    const res = await request(port, { url: '/api/activity' });
    assert.equal(res.status, 200);
    assert.deepEqual(res.body.usage.all, {
      calls: 3, input_tokens: 18, cache_creation_input_tokens: 7, cache_read_input_tokens: 23, output_tokens: 42, num_turns: 3,
    });
    assert.deepEqual(res.body.usage.last5h, {
      calls: 2, input_tokens: 17, cache_creation_input_tokens: 5, cache_read_input_tokens: 20, output_tokens: 38, num_turns: 2,
    });
    assert.deepEqual(res.body.usage.by_repo['o/a'].last5h, {
      calls: 1, input_tokens: 10, cache_creation_input_tokens: 5, cache_read_input_tokens: 20, output_tokens: 30, num_turns: 2,
    });
    assert.equal(res.body.usage.by_repo['o/b'].all.calls, 1);
  }));

test('unknown paths are 404 and wrong methods are 405', () =>
  withServer(async ({ port }) => {
    assert.equal((await request(port, { url: '/api/nope' })).status, 404);
    assert.equal((await request(port, { method: 'DELETE', url: '/api/repos' })).status, 405);
    assert.equal((await request(port, { method: 'POST', url: '/api/activity' })).status, 405);
  }));

test('serves the page with a strict content security policy', () =>
  withServer(async ({ port }) => {
    const page = await request(port, { url: '/' });
    assert.equal(page.status, 200);
    assert.match(page.headers['content-type'], /^text\/html/);
    assert.match(page.text, /<title>/);
    assert.match(page.headers['content-security-policy'], /default-src 'self'/);
    assert.match(page.headers['content-security-policy'], /frame-ancestors 'none'/);
    assert.match((await request(port, { url: '/app.js' })).headers['content-type'], /javascript/);
    assert.match((await request(port, { url: '/style.css' })).headers['content-type'], /css/);
  }));

test('static files cannot escape the public folder', () =>
  withServer(async ({ port }) => {
    for (const url of ['/server.js', '/../server.js', '/%2e%2e%2fserver.js', '/..%2fserver.js', '/%00', '/%zz', '/.hidden', '/public/app.js']) {
      assert.equal((await request(port, { url })).status, 404, url);
    }
    assert.equal((await request(port, { method: 'POST', url: '/' })).status, 404);
  }));

test('the page is also refused to foreign hosts', () =>
  withServer(async ({ port }) => {
    assert.equal((await request(port, { url: '/', headers: { Host: 'evil.example' } })).status, 403);
  }));

test('GET /api/engines returns what the machine has', () =>
  withServer(async ({ port }) => {
    const res = await request(port, { url: '/api/engines' });
    assert.deepEqual([res.status, res.body], [200, { engines: [{ id: 'codex', installed: true }] }]);
    assert.equal((await request(port, { method: 'PUT', url: '/api/engines' })).status, 405);
  }));
