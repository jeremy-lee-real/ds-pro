// DeepSeek local-import route: every hit answers exactly once and says so.
// A route that writes a response but returns undefined would fall through to
// the bridge's 404 and throw ERR_HTTP_HEADERS_SENT.
//   node --test runtime/tests/deepseek-import-route.test.mjs
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';
import { resolve } from 'node:path';

const { createDeepSeekImport } = await import(
  pathToFileURL(resolve(process.env.DSH_DEEPSEEK_IMPORT_ROUTE ?? 'runtime/bridge/dsh-go-bridge/lib/deepseek-import.js'))
);

const ROOT = '/dsh-go/v1/deepseek-import/local';

function readBody(req, limit) {
  return new Promise((resolveBody, reject) => {
    const chunks = [];
    let size = 0;
    let over = false;
    req.on('data', (chunk) => {
      size += chunk.length;
      if (size > limit) over = true;
      else if (!over) chunks.push(chunk);
    });
    req.on('end', () => (over
      ? reject(Object.assign(new Error('body too large'), { status: 413 }))
      : resolveBody(Buffer.concat(chunks))));
    req.on('error', reject);
  });
}

function send(res, status, body) {
  const headers = { 'cache-control': 'no-store', 'x-content-type-options': 'nosniff' };
  if (body === undefined) {
    res.writeHead(status, headers);
    res.end();
    return true;
  }
  const text = typeof body === 'string' ? `${body}\n` : JSON.stringify(body);
  headers['content-type'] = typeof body === 'string' ? 'text/plain; charset=utf-8' : 'application/json; charset=utf-8';
  res.writeHead(status, headers);
  res.end(text);
  return true;
}

/** One real server around the route, plus the fallthrough the bridge would do. */
function harness({ services = {} } = {}) {
  const errors = [];
  const route = createDeepSeekImport(
    { get: (name) => services[name], logger: { warn: () => {} } },
    { readBody, send },
  );
  const hits = [];
  const server = createServer(async (req, res) => {
    const url = new URL(req.url ?? '/', 'http://dsh-go.invalid');
    try {
      const handled = await route.handle(req, res, url.pathname, url);
      hits.push(handled);
      if (!handled) send(res, 404, { error: { code: 'route-not-found', message: 'not found' } });
    } catch (error) {
      errors.push(error);
      if (!res.headersSent) send(res, 500, { error: { code: 'test', message: String(error) } });
    }
  });
  return { server, hits, errors };
}

async function withServer(run, options) {
  const h = harness(options);
  await new Promise((resolveListen) => h.server.listen(0, '127.0.0.1', resolveListen));
  const { port } = h.server.address();
  try {
    await run(`http://127.0.0.1:${port}`, h);
  } finally {
    await new Promise((resolveClose) => h.server.close(resolveClose));
  }
}

test('GET answers once, returns true, and never reaches the 404 fallback', async () => {
  await withServer(async (base, h) => {
    const response = await fetch(`${base}${ROOT}?ids=`);
    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), { v: 1, imported: {} });
    assert.deepEqual(h.hits, [true]);
    assert.deepEqual(h.errors, []);
  });
});

test('HEAD is answered without a body', async () => {
  await withServer(async (base, h) => {
    const response = await fetch(`${base}${ROOT}?ids=`, { method: 'HEAD' });
    assert.equal(response.status, 200);
    assert.deepEqual(h.hits, [true]);
    assert.deepEqual(h.errors, []);
  });
});

test('a non-GET/POST method answers 405 once', async () => {
  await withServer(async (base, h) => {
    const response = await fetch(`${base}${ROOT}`, { method: 'DELETE' });
    assert.equal(response.status, 405);
    assert.equal((await response.json()).error.code, 'method-not-allowed');
    assert.deepEqual(h.hits, [true]);
    assert.deepEqual(h.errors, []);
  });
});

test('non-JSON and malformed bodies answer once with 415/400', async () => {
  const services = {
    sessions: { prepare() {} },
    sessionPersistence: { create() {} },
    workspaceRegistry: { get() {} },
    attachments: { saveImage() {} },
  };
  await withServer(async (base, h) => {
    const plain = await fetch(`${base}${ROOT}`, {
      method: 'POST', headers: { 'content-type': 'text/plain' }, body: '{}',
    });
    assert.equal(plain.status, 415);

    const malformed = await fetch(`${base}${ROOT}`, {
      method: 'POST', headers: { 'content-type': 'application/json' }, body: 'not json',
    });
    assert.equal(malformed.status, 400);
    assert.equal((await malformed.json()).error.code, 'invalid-body');

    assert.deepEqual(h.hits, [true, true]);
    assert.deepEqual(h.errors, []);
  }, { services });
});

test('an unavailable host answers 503 once and returns true', async () => {
  await withServer(async (base, h) => {
    const response = await fetch(`${base}${ROOT}`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ v: 1, workspaceId: 'w', conversation: {} }),
    });
    assert.equal(response.status, 503);
    assert.equal((await response.json()).error.code, 'not-installed');
    assert.deepEqual(h.hits, [true]);
    assert.deepEqual(h.errors, []);
  });
});

test('invalid ids answer 400 once', async () => {
  await withServer(async (base, h) => {
    const response = await fetch(`${base}${ROOT}?ids=${encodeURIComponent('__proto__')}`);
    // __proto__ passes cleanId; it is a valid key and reads as missing, not a 400.
    assert.equal(response.status, 200);
    const long = await fetch(`${base}${ROOT}?ids=${'x'.repeat(300)}`);
    assert.equal(long.status, 400);
    assert.deepEqual(h.hits, [true, true]);
    assert.deepEqual(h.errors, []);
  });
});
