import assert from "node:assert/strict";
import test from "node:test";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import {
  convertConversation,
  createDeepSeekImport,
  imageMediaTypeOf,
  imageNameOf,
  imagePlan,
  normalizeSessionTitle,
  parseExportTime,
  parseKnownFragment,
  parseSessionFile,
  selectBranch,
} from "../bridge/dsh-go-bridge/lib/deepseek-import.js";

let nextId = 0;
const createId = () => `id-${++nextId}`;

function message(id, parentId, role, fragments, { status = "FINISHED", insertedAt = `2026-11-01T00:00:0${id}.000Z` } = {}) {
  return { id, parent_id: parentId, role, status, inserted_at: insertedAt, fragments };
}

function fileEntry(id, exportPath = `chat_sessions/c_${id}`, { isImage = true, name = "图.png", size = 12 } = {}) {
  return {
    id,
    file_name: name,
    file_size: size,
    is_image: isImage,
    export_path: exportPath,
  };
}

function conversation(messages, { title = "小满", current = null } = {}) {
  return { id: "c", title, current_message_id: current, inserted_at: "2026-11-01T00:00:00Z", messages };
}

const text = (type, content) => ({ type, content });

test("branch selection follows current_message_id, then the greatest id", () => {
  const file = conversation([
    message(1, null, "USER", [text("REQUEST", "一")]),
    message(2, 1, "ASSISTANT", [text("RESPONSE", "二")]),
    message(3, 1, "USER", [text("REQUEST", "三")]),
    message(4, 3, "ASSISTANT", [text("RESPONSE", "四")]),
  ], { current: 2 });
  assert.deepEqual(selectBranch(parseSessionFile(file)).map((m) => m.id), [1, 2]);
  assert.deepEqual(selectBranch(parseSessionFile({ ...file, current_message_id: null })).map((m) => m.id), [1, 3, 4]);
  assert.throws(
    () => selectBranch(parseSessionFile(conversation([message(1, null, "USER", []), message(1, null, "USER", [])]))),
    /duplicate message id/,
  );
  assert.throws(
    () => selectBranch(parseSessionFile(conversation([message(1, 9, "USER", [])]))),
    /parent 9 does not exist/,
  );
});

test("conversion keeps reasoning, search and fetch cards, and the current branch", () => {
  nextId = 0;
  const file = parseSessionFile(conversation([
    message(1, null, "USER", [text("REQUEST", "你以后叫小满")]),
    message(2, 1, "ASSISTANT", [
      text("THINK", "想一想"),
      text("RESPONSE", "好，我是小满"),
    ]),
    message(3, 2, "USER", [text("REQUEST", "查一下")]),
    message(4, 3, "ASSISTANT", [
      { type: "TOOL_SEARCH", queries: ["天气"], status: "FINISHED", results: [{ url: "https://a.example", title: "天气" }] },
      { type: "TOOL_OPEN", status: "FINISHED", url: "https://b.example", title: "页面" },
      text("RESPONSE", "查到了"),
    ]),
  ]));
  const converted = convertConversation(file, { createId, maxTitleBytes: 80 });
  assert.equal(converted.title, "小满");
  assert.equal(converted.createdAt, Date.parse("2026-11-01T00:00:01.000Z"));

  const types = converted.events.map((e) => e.type);
  assert.deepEqual(types.slice(0, 8), [
    "turn/start", "step/start", "system/message", "user/message",
    "assistant/message", "step/end", "turn/end", "session/title",
  ]);
  assert.deepEqual(types.slice(8, 12), ["turn/start", "step/start", "user/message", "assistant/message"]);
  assert.equal(converted.events.filter((e) => e.type === "turn/end").length, 2);
  assert.deepEqual(converted.events.map((e) => e.seq), converted.events.map((_, i) => i));

  const assistant = converted.events.find((e) => e.type === "assistant/message");
  assert.equal(assistant.data.message.content[0].type, "reasoning");
  assert.equal(assistant.data.message.content[0].text, "想一想");
  assert.equal(assistant.data.stream.length, 0);

  const call = converted.events.find((e) => e.type === "tool/call" && e.data.name === "web_search");
  assert.equal(call.data.arguments, JSON.stringify({ queries: ["天气"] }));
  const result = converted.events.find((e) => e.type === "tool/result");
  assert.equal(result.sourceEventSeqs[0], call.seq);
  assert.match(result.data.message.content[0].text, /Sources:/);
  assert.match(result.data.message.content[0].text, /https:\/\/a\.example/);

  const fetchCall = converted.events.find((e) => e.type === "tool/call" && e.data.name === "web_fetch");
  assert.equal(fetchCall.data.arguments, JSON.stringify({ url: "https://b.example" }));
  const fetchResult = converted.events.filter((e) => e.type === "tool/result")[1];
  assert.match(fetchResult.data.message.content[0].text, /Fetched https:\/\/b\.example \(HTTP 200\)/);
  assert.equal(fetchResult.data.meta.truncated, false);

  const title = converted.events.find((e) => e.type === "session/title");
  assert.equal(title.data.title, "小满");
});

test("content-filtered questions are skipped; unfinished replies end their turn with an error", () => {
  nextId = 0;
  const filtered = parseSessionFile(conversation([
    message(1, null, "USER", [text("REQUEST", "敏感问题")]),
    message(2, 1, "ASSISTANT", [text("TEMPLATE_RESPONSE", "换个话题")], { status: "CONTENT_FILTER" }),
    message(3, null, "USER", [text("REQUEST", "在吗")]),
    message(4, 3, "ASSISTANT", [], { status: "FAILED" }),
  ]));
  const converted = convertConversation(filtered, { createId, maxTitleBytes: 80 });
  const turns = converted.events.filter((e) => e.type === "turn/start");
  assert.equal(turns.length, 1);
  const end = converted.events.find((e) => e.type === "turn/end");
  assert.equal(end.type, "turn/end");
  assert.equal(end.data.reason.kind, "error");
  assert.equal(end.data.reason.error.code, "DEEPSEEK_EXPORT_FAILED");
  assert.equal(converted.events.some((e) => e.type === "assistant/message"), false);
});

test("a server template outranks the status and is never model history", () => {
  nextId = 0;
  const converted = convertConversation(parseSessionFile(conversation([
    message(1, null, "USER", [text("REQUEST", "问")]),
    message(2, 1, "ASSISTANT", [text("TEMPLATE_RESPONSE", "去问别人")]),
  ])), { createId, maxTitleBytes: 80 });
  const end = converted.events.find((e) => e.type === "turn/end");
  assert.equal(end.data.reason.error.code, "DEEPSEEK_EXPORT_TEMPLATE_RESPONSE");
  assert.equal(end.data.reason.error.message, "去问别人");
});

test("a conversation with no importable turn is refused", () => {
  assert.throws(
    () => convertConversation(parseSessionFile(conversation([
      message(1, null, "USER", [text("REQUEST", "问")]),
      message(2, 1, "ASSISTANT", [text("TEMPLATE_RESPONSE", "换个话题")], { status: "CONTENT_FILTER" }),
    ])), { createId, maxTitleBytes: 80 }),
    /every question of the conversation was withdrawn/,
  );
});

test("titles collapse whitespace, strip controls, and cut at 80 UTF-8 bytes", () => {
  assert.equal(normalizeSessionTitle("  小\n满  ", 80), "小 满");
  assert.equal(normalizeSessionTitle("a\u001b[31mb", 80), "ab");
  const title = normalizeSessionTitle("小".repeat(80), 80);
  assert.equal(Buffer.byteLength(title, "utf8"), 78);
  assert.equal(Buffer.byteLength(normalizeSessionTitle("😀".repeat(30), 80), "utf8"), 80);
});

test("timestamps are RFC 3339 and reject impossible values", () => {
  assert.equal(parseExportTime("2026-11-15T00:00:00.000000000Z"), Date.parse("2026-11-15T00:00:00Z"));
  assert.equal(parseExportTime("not a time"), undefined);
  assert.equal(parseExportTime(12), undefined);
});

test("mapped fragments are validated and unknown ones are ignored", () => {
  assert.equal(parseKnownFragment({ type: "FUTURE_THING", anything: true }), undefined);
  assert.equal(parseKnownFragment({ type: "RESPONSE", content: "好" }).content, "好");
  assert.throws(() => parseKnownFragment({ type: "RESPONSE" }), /invalid content/);
  assert.throws(() => parseKnownFragment({ type: "THINK", content: "想", elapsed_secs: -1 }), /invalid elapsed_secs/);
  assert.deepEqual(parseKnownFragment({ type: "FILE", files: [{ id: "f", file_name: "a", is_image: false, export_path: null }] }), {
    type: "FILE",
    files: [{ id: "f", fileName: "a", fileSize: 0, isImage: false, exportPath: null }],
  });
});

test("image plan follows the selected branch and names entries without their id prefix", () => {
  const sessionFile = parseSessionFile(conversation([
    message(1, null, "USER", [{ type: "FILE", files: [fileEntry("11111111-1111-1111-1111-111111111111_图.png")] }]),
    message(2, 1, "ASSISTANT", [text("RESPONSE", "好")]),
    message(3, 1, "USER", [{ type: "FILE", files: [fileEntry("22222222-2222-2222-2222-222222222222_旧.png", "chat_sessions/c_old.png")] }]),
  ], { current: 2 }));
  const plan = imagePlan(sessionFile);
  assert.deepEqual([...plan.keys()], ["chat_sessions/c_11111111-1111-1111-1111-111111111111_图.png"]);
  assert.equal(plan.get("chat_sessions/c_11111111-1111-1111-1111-111111111111_图.png").fileId,
    "11111111-1111-1111-1111-111111111111_图.png");
  assert.equal(imageNameOf("chat_sessions/c_files/11111111-1111-1111-1111-111111111111_图.png"), "图.png");
  assert.equal(imageMediaTypeOf("chat_sessions/c_files/x.JPG"), "image/jpeg");
  assert.equal(imageMediaTypeOf("chat_sessions/c_files/x.txt"), undefined);
});

test("the local route validates, writes through persistence, attaches, and remembers", async () => {
  const home = mkdtempSync(join(tmpdir(), "dsh-import-"));
  process.env.DSH_HOME = home;
  const path = "/dsh-go/v1/deepseek-import/local";
  const body = {
    v: 1,
    workspaceId: "w1",
    conversation: conversation([
      message(1, null, "USER", [text("REQUEST", "你以后叫小满")]),
      message(2, 1, "ASSISTANT", [text("RESPONSE", "好，我是小满")]),
    ]),
  };
  let preparedMeta;
  let preparedSeed;
  let createdHeader;
  let appended;
  let attached;
  let sessionId;
  const services = {
    sessions: {
      prepare(id, options) {
        sessionId = id;
        preparedMeta = options.meta;
        preparedSeed = options.seed;
        return {
          header: { version: 4, id, createdAt: options.meta.createdAt, cwd: options.meta.cwd, isSeeded: false },
          snapshotEvents: () => [
            ...options.seed,
            { type: "session/end-seed", data: {}, seq: options.seed.length, time: options.seed.at(-1).time },
          ],
        };
      },
    },
    sessionPersistence: {
      async create(header) {
        createdHeader = header;
        return {
          async append(events) {
            appended = events;
          },
          async flush() {},
          async close() {},
        };
      },
      async stat(id) {
        return id === sessionId ? {} : undefined;
      },
    },
    workspaceRegistry: {
      get(id) {
        return id === "w1" ? { path: "/root/workspace", async attachSession(id) { attached = id; } } : undefined;
      },
    },
    attachments: {
      async saveImage() {
        throw new Error("no images in this request");
      },
    },
  };
  const route = createDeepSeekImport(
    { get: (name) => services[name], logger: { warn() {} } },
    {
      readBody: async () => Buffer.from(JSON.stringify(body)),
      send: (res, status, payload) => {
        res.status = status;
        res.body = payload;
      },
    },
  );

  const response = {};
  assert.equal(
    await route.handle({ method: "POST", headers: { "content-type": "application/json" } }, response, path, new URL(`http://x${path}`)),
    true,
  );
  assert.equal(response.status, 200);
  const firstSessionId = response.body.sessionId;
  assert.equal(response.body.sessionId, sessionId);
  assert.equal(response.body.title, "小满");
  assert.equal(response.body.workspaceId, "w1");
  assert.equal(preparedMeta.cwd, "/root/workspace");
  assert.equal(createdHeader.id, sessionId);
  assert.equal(attached, sessionId);
  assert.equal(preparedSeed[0].type, "turn/start");
  assert.equal(appended.at(-1).type, "session/end-seed");

  const listed = {};
  await route.handle(
    { method: "GET", headers: {} },
    listed,
    path,
    new URL(`http://x${path}?ids=c`),
  );
  assert.equal(listed.status, 200);
  assert.deepEqual(listed.body.imported.c, { sessionId, workspaceId: "w1", title: "小满" });

  const missing = {};
  await route.handle(
    { method: "POST", headers: { "content-type": "application/json" } },
    missing,
    path,
    new URL(`http://x${path}`),
  );
  assert.equal(missing.status, 200, "the same body imports again, as the app allows");
  assert.notEqual(missing.body.sessionId, firstSessionId);
  rmSync(home, { recursive: true, force: true });
  delete process.env.DSH_HOME;
});

function servicesFor(body, { attachFails = false } = {}) {
  let preparedSeed;
  let sessionId;
  const services = {
    sessions: {
      prepare(id, options) {
        sessionId = id;
        preparedSeed = options.seed;
        return {
          header: { version: 4, id, createdAt: options.meta.createdAt, cwd: options.meta.cwd, isSeeded: false },
          snapshotEvents: () => [...options.seed, { type: "session/end-seed", data: {}, seq: options.seed.length, time: options.seed.at(-1).time }],
        };
      },
    },
    sessionPersistence: {
      async create() {
        return { async append() {}, async flush() {}, async close() {} };
      },
    },
    workspaceRegistry: {
      get: () => ({
        path: "/root/workspace",
        async attachSession() { if (attachFails) throw new Error("workspace gone"); },
      }),
    },
    attachments: {
      saved: null,
      async saveImage({ data }) { this.saved = data.byteLength; return { attachmentId: "sha256:img", name: "图.png", bytes: data.byteLength }; },
    },
  };
  return { services, getSessionId: () => sessionId, getSeed: () => preparedSeed };
}

function routeFor(services, body) {
  return createDeepSeekImport(
    { get: (name) => services[name], logger: { warn() {} } },
    {
      readBody: async () => Buffer.from(JSON.stringify(body)),
      send: (res, status, payload) => { res.status = status; res.body = payload; },
    },
  );
}

const importPath = "/dsh-go/v1/deepseek-import/local";
const postReq = { method: "POST", headers: { "content-type": "application/json" } };

test("a conversation id must be a clean id, so __proto__ cannot vanish into the map", () => {
  for (const id of ["x".repeat(257), "a\u0001b"]) {
    assert.throws(
      () => parseSessionFile({ ...conversation([message(1, null, "USER", [text("REQUEST", "hi")])]), id }),
      /invalid id/,
      id,
    );
  }
  // __proto__ is a legal id; the map and the GET payload are prototype-free
  // objects, so it must survive a full round trip instead of disappearing.
  const body = {
    v: 1,
    workspaceId: "w1",
    conversation: { ...conversation([
      message(1, null, "USER", [text("REQUEST", "hi")]),
      message(2, 1, "ASSISTANT", [text("RESPONSE", "hello")]),
    ]), id: "__proto__" },
  };
  return (async () => {
    const home = mkdtempSync(join(tmpdir(), "dsh-import-proto-"));
    process.env.DSH_HOME = home;
    const { services } = servicesFor(body);
    const response = {};
    await routeFor(services, body).handle(postReq, response, importPath, new URL(`http://x${importPath}`));
    assert.equal(response.status, 200);
    const listed = {};
    await routeFor(services, body).handle({ method: "GET", headers: {} }, listed, importPath, new URL(`http://x${importPath}?ids=__proto__`));
    assert.equal(listed.status, 200);
    assert.equal(listed.body.imported.__proto__.sessionId, response.body.sessionId);
    rmSync(home, { recursive: true, force: true });
    delete process.env.DSH_HOME;
  })();
});

test("attach failure still returns the stored session id", async () => {
  const body = {
    v: 1,
    workspaceId: "w1",
    conversation: conversation([
      message(1, null, "USER", [text("REQUEST", "hi")]),
      message(2, 1, "ASSISTANT", [text("RESPONSE", "hello")]),
    ]),
  };
  const { services } = servicesFor(body, { attachFails: true });
  const response = {};
  await routeFor(services, body).handle(postReq, response, importPath, new URL(`http://x${importPath}`));
  assert.equal(response.status, 500);
  assert.equal(response.body.error.code, "attach-failed");
  assert.equal(typeof response.body.sessionId, "string");
});

test("a map write failure answers 500 map-failed with the session id instead of a silent 200", async () => {
  const home = join(tmpdir(), `dsh-import-home-${process.pid}-${Date.now()}`);
  // A regular file where the cache directory should be: mkdirSync fails.
  const { writeFileSync } = await import("node:fs");
  writeFileSync(home, "not a directory");
  process.env.DSH_HOME = home;
  const body = {
    v: 1,
    workspaceId: "w1",
    conversation: conversation([
      message(1, null, "USER", [text("REQUEST", "hi")]),
      message(2, 1, "ASSISTANT", [text("RESPONSE", "hello")]),
    ]),
  };
  const { services } = servicesFor(body);
  const response = {};
  await routeFor(services, body).handle(postReq, response, importPath, new URL(`http://x${importPath}`));
  assert.equal(response.status, 500);
  assert.equal(response.body.error.code, "map-failed");
  assert.equal(typeof response.body.sessionId, "string");
  rmSync(home, { force: true });
  delete process.env.DSH_HOME;
});

test("an exactly-8-MiB image is accepted and a missing one is named in the transcript", async () => {
  const imageId = "11111111-1111-1111-1111-111111111111_图.png";
  const file = fileEntry(imageId, "chat_sessions/c_files/图.png", { size: 8 * 1024 * 1024 });
  const body = {
    v: 1,
    workspaceId: "w1",
    conversation: conversation([
      message(1, null, "USER", [{ type: "FILE", files: [file] }, text("REQUEST", "看图")]),
      message(2, 1, "ASSISTANT", [text("RESPONSE", "看到了")]),
    ]),
  };
  const { services, getSeed } = servicesFor(body);
  const payload = Buffer.alloc(8 * 1024 * 1024, 7).toString("base64");
  const withImage = { ...body, images: [{ path: "chat_sessions/c_files/图.png", name: "图.png", mediaType: "image/png", data: payload }] };
  const response = {};
  await routeFor(services, withImage).handle(postReq, response, importPath, new URL(`http://x${importPath}`));
  assert.equal(response.status, 200);
  assert.equal(services.attachments.saved, 8 * 1024 * 1024);
  assert.equal(response.body.imagesDropped, 0);

  const missing = {};
  const { services: services2, getSeed: getSeed2 } = servicesFor(body);
  await routeFor(services2, body).handle(postReq, missing, importPath, new URL(`http://x${importPath}`));
  assert.equal(missing.status, 200);
  assert.equal(missing.body.imagesDropped, 1);
  const user = getSeed2().find((event) => event.type === "user/message").data;
  assert.ok(user.content.some((part) => part.type === "text" && part.text.includes("[Image not imported: 图.png]")));
});
