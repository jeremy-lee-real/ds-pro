// Host-only DeepSeek chat-history export proxy.
//
// The account grant never enters a client payload. The App asks this route to
// start/await the account's export and receives only the signed download URL,
// which it fetches itself. The API is DeepSeek's Harness API
// (`/api/v0/chat_history/*`), the one the official DSH 0.3 importer uses.

const ROOT = "/dsh-go/v1/deepseek-export";
const HARNESS_ORIGIN = "https://harness.deepseek.com";
const EXPORT_PATH = "/api/v0/chat_history/export";
const DOWNLOAD_PATH = "/api/v0/chat_history/download";
const POLL_MS = 3000;
const WAIT_MS = 30 * 60 * 1000;
// One upstream request may not hang the export slot forever; the App's own
// request timeout is above this, so a stuck response becomes a 504 here.
const REQUEST_TIMEOUT_MS = 30_000;

function requestSignal(controller, timeoutMs) {
  return AbortSignal.any([controller.signal, AbortSignal.timeout(timeoutMs)]);
}

class ExportError extends Error {
  constructor(status, code, message) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

const signedOut = () => new ExportError(401, "deepseek-export/sign-in-required", "Sign in to DeepSeek first");
const busy = () => new ExportError(409, "deepseek-export/busy", "another export is already running");
const upstream = (message) => new ExportError(502, "deepseek-export/upstream", message);
const timeout = () => new ExportError(504, "deepseek-export/timeout", "DeepSeek did not finish the export in time");

function clientHeaders(session, version) {
  return {
    ...(session.requestHeaders ?? {}),
    "x-dsh-auth-token": session.token,
    "x-client-platform": "web",
    "x-client-bundle-id": "",
    "x-client-version": version,
    "x-client-locale": "zh_CN",
    "x-client-timezone-offset": String(-new Date().getTimezoneOffset() * 60),
  };
}

function answer(payload) {
  if (payload === null || typeof payload !== "object") throw upstream("DeepSeek returned an invalid answer");
  if (payload.code !== 0 || payload.data === null || typeof payload.data !== "object") {
    if (payload.code === 40003) throw signedOut();
    throw upstream(`DeepSeek answered code ${String(payload.code)}`);
  }
  const bizCode = payload.data.biz_code;
  if (typeof bizCode !== "number") throw upstream("DeepSeek returned an invalid business code");
  return { bizCode, bizData: payload.data.biz_data };
}

async function readAnswer(response) {
  if (response.status === 401) {
    await response.body?.cancel();
    throw signedOut();
  }
  if (!response.ok || response.body === null) {
    await response.body?.cancel();
    throw upstream(`DeepSeek answered HTTP ${response.status}`);
  }
  const raw = await response.text();
  if (raw.length > 65536) throw upstream("DeepSeek answered an oversized body");
  return answer(JSON.parse(raw));
}

function fetchable(value, allowLoopbackHttp) {
  let url;
  try {
    url = new URL(value);
  } catch {
    return false;
  }
  if (url.username || url.password) return false;
  const loopback = ["localhost", "127.0.0.1", "[::1]"].includes(url.hostname);
  return url.protocol === "https:" || (allowLoopbackHttp && loopback && url.protocol === "http:");
}

async function waitForExport(account, headers, controller, request, requestTimeoutMs) {
  // Ask DeepSeek to start (or reuse) the export. 0 = created, 2 = an export
  // already exists; both are usable. 1 = the account never used chat.
  const requestExport = async () => {
    const started = await readAnswer(await request(`${HARNESS_ORIGIN}${EXPORT_PATH}`, {
      method: "GET", headers, signal: requestSignal(controller, requestTimeoutMs), redirect: "error",
    }));
    if (started.bizCode === 1) throw new ExportError(404, "deepseek-export/no-chat-account", "This DeepSeek account has no chat history");
    if (started.bizCode !== 0 && started.bizCode !== 2) {
      throw upstream(`DeepSeek answered an unexpected export code ${String(started.bizCode)}`);
    }
  };
  await requestExport();
  const deadline = Date.now() + WAIT_MS;
  let retried = false;
  let last;
  while (Date.now() < deadline) {
    const reply = await readAnswer(await request(`${HARNESS_ORIGIN}${DOWNLOAD_PATH}`, {
      method: "GET", headers, signal: requestSignal(controller, requestTimeoutMs), redirect: "error",
    }));
    if (reply.bizCode === 1) throw new ExportError(404, "deepseek-export/no-chat-account", "This DeepSeek account has no chat history");
    // 2 = no export task, 3 = the export expired. The official importer asks
    // once more before giving up; these are server states that can recover.
    if (reply.bizCode === 2 || reply.bizCode === 3) {
      if (!retried) {
        retried = true;
        await requestExport();
        continue;
      }
      throw upstream(reply.bizCode === 2 ? "DeepSeek has no export task for this account" : "DeepSeek says the export expired");
    }
    if (reply.bizCode !== 0) throw upstream(`DeepSeek answered an unexpected download code ${String(reply.bizCode)}`);
    const task = reply.bizData;
    if (task === null || typeof task !== "object") throw upstream("DeepSeek returned an invalid export task");
    if (task.status === "FINISHED") {
      if (typeof task.history_download_url !== "string" ||
          !fetchable(task.history_download_url, account?.allowLoopbackHttp === true)) {
        throw upstream("DeepSeek returned an unusable download URL");
      }
      const exportedAt = typeof task.exported_at === "number" ? task.exported_at * 1000 : null;
      return { url: task.history_download_url, exportedAt };
    }
    if (task.status === "FAILED") {
      if (!retried) {
        retried = true;
        await requestExport();
        continue;
      }
      throw upstream("DeepSeek could not write the export");
    }
    last = task.status;
    await new Promise((resolve) => setTimeout(resolve, POLL_MS));
  }
  throw last === undefined ? timeout() : new ExportError(504, "deepseek-export/timeout", `DeepSeek export stuck at ${String(last)}`);
}

/**
 * One export at a time, matching the official importer's single import slot.
 * @param ctx - bridge context with the account service.
 * @param options - version string the Platform sees as the client version;
 *   optional fetch and request timeout are seams for the route tests.
 */
export function createAccountExport(ctx, { send, version, fetch: fetchImpl, requestTimeoutMs = REQUEST_TIMEOUT_MS }) {
  const request = fetchImpl ?? fetch;
  let active;
  return {
    async handle(req, res, path) {
      if (path !== ROOT) return false;
      if (req.method !== "POST") {
        req.resume();
        send(res, 405, { error: { code: "method-not-allowed", message: "method not allowed" } });
        return true;
      }
      req.resume();
      if (active !== undefined) {
        send(res, 409, { error: { code: "deepseek-export/busy", message: "another export is already running" } });
        return true;
      }
      const controller = new AbortController();
      // The App closing the page or killing the request must free the slot, not
      // leave a 30-minute "busy" behind.
      res.on("close", () => {
        if (!res.writableFinished) controller.abort();
      });
      const reply = (status, body) => {
        if (res.writableEnded || res.destroyed) return;
        send(res, status, body);
      };
      const settled = (async () => {
        const account = ctx.get("deepseekAccount");
        if (typeof account?.getPlatformSession !== "function") {
          throw new ExportError(503, "deepseek-export/unavailable", "This engine has no DeepSeek account service");
        }
        const session = await account.getPlatformSession();
        if (session === null || session === undefined) throw signedOut();
        return waitForExport(account, clientHeaders(session, version), controller, request, requestTimeoutMs);
      })();
      active = { controller, settled };
      try {
        const value = await settled;
        reply(200, { v: 1, ...value });
      } catch (error) {
        if (error instanceof ExportError) {
          reply(error.status, { error: { code: error.code, message: error.message } });
        } else if (controller.signal.aborted) {
          reply(499, { error: { code: "deepseek-export/cancelled", message: "export cancelled" } });
        } else if (error?.name === "TimeoutError") {
          reply(504, { error: { code: "deepseek-export/timeout", message: "DeepSeek did not answer in time" } });
        } else {
          ctx.logger?.warn?.(error);
          reply(502, { error: { code: "deepseek-export/upstream", message: "DeepSeek request failed" } });
        }
      } finally {
        active = undefined;
      }
      return true;
    },
    dispose() {
      active?.controller.abort();
      active = undefined;
    },
  };
}