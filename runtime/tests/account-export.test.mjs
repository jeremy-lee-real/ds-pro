// DeepSeek account-export route: recoverable states retry once, a slow
// upstream cannot hold the single export slot, and a closed client frees it.
//   node --test runtime/tests/account-export.test.mjs
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';
import { resolve } from 'node:path';

const { createAccountExport } = await import(
  pathToFileURL(resolve(process.env.DSH_ACCOUNT_EXPORT_ROUTE ?? 'runtime/bridge/dsh-go-bridge/lib/account-export.js'))
);

const ROOT = '/dsh-go/v1/deepseek-export';

function answer(value) {
  return {
    status: 200,
    ok: true,
    body: { cancel: async () => {} },
    text: async () => JSON.stringify(value),
  };
}

const started = { code: 0, data: { biz_code: 0, biz_data: null } };
const exists = { code: 0, data: { biz_code: 2, biz_data: null } };
const finished = {
  code: 0,
  data: { biz_code: 0, biz_data: { status: 'FINISHED', history_download_url: 'https://cdn.example/export.zip', exported_at: 10 } },
};
const failed = { code: 0, data: { biz_code: 0, biz_data: { status: 'FAILED' } } };

function harness(fetchImpl, { timeout = 30_000 } = {}) {
  const logs = [];
  const route = createAccountExport(
    {
      logger: { warn: () => {} },
      get: (name) => name === 'deepseekAccount'
        ? { getPlatformSession: async () => ({ token: 't', requestHeaders: {} }) }
        : undefined,
    },
    { send: (res, status, body) => logs.push([status, body]), version: '1.4.0', fetch: fetchImpl, requestTimeoutMs: timeout },
  );
  const response = () => {
    const handlers = new Map();
    const res = {
      writableFinished: false,
      writableEnded: false,
      destroyed: false,
      on(event, callback) { handlers.set(event, callback); },
      close() {
        this.destroyed = true;
        handlers.get('close')?.();
      },
      finish() { this.writableFinished = true; this.writableEnded = true; },
    };
    return res;
  };
  const request = async (res) => {
    const handled = await route.handle(
      { method: 'POST', headers: { 'content-type': 'application/json' }, resume() {} },
      res,
      ROOT,
    );
    return handled;
  };
  return { route, logs, response, request };
}

test('a normal export returns the signed URL', async () => {
  const calls = [];
  const h = harness(async (url) => {
    calls.push(url);
    return answer(url.endsWith('/export') ? started : finished);
  });
  const res = h.response();
  assert.equal(await h.request(res), true);
  assert.equal(h.logs.at(-1)[0], 200);
  assert.equal(h.logs.at(-1)[1].url, 'https://cdn.example/export.zip');
  assert.deepEqual(calls, [
    'https://harness.deepseek.com/api/v0/chat_history/export',
    'https://harness.deepseek.com/api/v0/chat_history/download',
  ]);
});

test('biz 2 asks once more and succeeds', async () => {
  const replies = [started, exists, exists, finished];
  const h = harness(async () => answer(replies.shift()));
  await h.request(h.response());
  assert.equal(h.logs.at(-1)[0], 200);
  assert.equal(replies.length, 0);
});

test('biz 3 and FAILED each recover once', async () => {
  for (const bad of [
    { code: 0, data: { biz_code: 3, biz_data: null } },
    failed,
  ]) {
    const replies = [started, bad, exists, finished];
    const h = harness(async () => answer(replies.shift()));
    await h.request(h.response());
    assert.equal(h.logs.at(-1)[0], 200, JSON.stringify(bad));
  }
});

test('a second recoverable answer fails with 502 instead of looping', async () => {
  const replies = [started, exists, exists, exists];
  const h = harness(async () => answer(replies.shift()));
  await h.request(h.response());
  assert.equal(h.logs.at(-1)[0], 502);
  assert.equal(h.logs.at(-1)[1].error.code, 'deepseek-export/upstream');
});

test('an upstream request that never answers times out and frees the slot', async () => {
  let aborted = false;
  const h = harness(async (url, options) => {
    await new Promise((resolvePromise, reject) => {
      options.signal.addEventListener('abort', () => {
        aborted = true;
        reject(Object.assign(new Error('aborted'), { name: 'TimeoutError' }));
      }, { once: true });
    });
    return answer(started);
  }, { timeout: 30 });
  const res = h.response();
  await h.request(res);
  assert.equal(aborted, true);
  assert.equal(h.logs.at(-1)[0], 504);
  // The slot is free: the next request starts a new upstream call.
  const next = harness(async (url) => answer(url.endsWith('/export') ? started : finished));
  await next.request(next.response());
  assert.equal(next.logs.at(-1)[0], 200);
});

test('a client disconnect aborts the slot and the next request is not busy', async () => {
  let aborted = false;
  let firstCall = true;
  const h = harness(async (url, options) => {
    if (firstCall && url.endsWith('/export')) {
      firstCall = false;
      await new Promise((resolvePromise, reject) => {
        options.signal.addEventListener('abort', () => {
          aborted = true;
          reject(Object.assign(new Error('aborted'), { name: 'AbortError' }));
        }, { once: true });
      });
    }
    return answer(started);
  });
  const res = h.response();
  const first = h.request(res);
  await new Promise((resolveTick) => setTimeout(resolveTick, 5));
  res.close();
  await first;
  assert.equal(aborted, true);
  // A closed response is not written to; the slot is free for a second call.
  await h.request(h.response());
  assert.notEqual(h.logs.at(-1)[0], 409);
});

test('a concurrent export answers 409 busy while the first is running', async () => {
  let release;
  let held = true;
  const h = harness(async (url) => {
    if (held && url.endsWith('/export')) {
      held = false;
      await new Promise((resolvePromise) => { release = () => resolvePromise(); });
    }
    return answer(url.endsWith('/export') ? started : finished);
  });
  const first = h.request(h.response());
  await new Promise((resolveTick) => setTimeout(resolveTick, 5));
  await h.request(h.response());
  assert.equal(h.logs.at(-1)[0], 409);
  assert.equal(h.logs.at(-1)[1].error.code, 'deepseek-export/busy');
  release();
  await first;
});
