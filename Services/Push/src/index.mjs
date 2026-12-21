import { unseal } from "./vault.mjs";
import { readRelease, sendAPNs, validWebhook, versionKey } from "./apple.mjs";
import { dispatch, digest, expireContent, getManifest, maintain, pending, publishNotices, publishRelease, registration, sources, subscribe } from "./store.mjs";

function publicManifest(value) {
  if (value === undefined) return reply(503);
  return Response.json(value, { status: value ? 200 : 404, headers: { "Cache-Control": "no-store" } });
}

async function bytes(request, limit) {
  if (Number(request.headers.get("content-length")) > limit || !request.body) return null;
  const reader = request.body.getReader();
  const buf = new Uint8Array(limit);
  let offset = 0;
  for (;;) {
    const {value, done} = await reader.read();
    if (done) return buf.subarray(0, offset);
    if (offset + value.length > limit) { await reader.cancel(); return null; }
    buf.set(value, offset);
    offset += value.length;
  }
}

export function articleURL(source, path) {
  if (!Object.hasOwn(sources, source) || !path) return null;
  if (source === "graduate" && path.startsWith("https://www.ahu.edu.cn/")) return articleURL("campus", path);
  const [,host,category] = sources[source];
  try {
    const url = new URL(path, "https://" + host);
    const match = /^\/\d{4}\/\d{4}\/c(\d+)a\d+\/page(m?)\.htm$/.exec(url.pathname);
    if (url.origin !== "https://" + host || url.username || url.password || url.search || url.hash || !match ||
        (source !== "campus" && match[1] !== category) || (match[2] && source !== "graduate")) return null;
    return url.href;
  } catch { return null; }
}

async function readNotices(source, progress) {
  const [,host,category] = sources[source];
  const response = await fetch("https://" + host + "/" + category + "/list.htm", {
    redirect: "manual", signal: AbortSignal.timeout(10000), headers: { Accept: "text/html" }
  });
  progress.result = "HTTP " + response.status;
  if (response.status !== 200) throw new Error("source unavailable");
  progress.result = "format";
  const graduate = source === "graduate";
  const selector = graduate ? "ul.wp_article_list > li.list_item" : "ul.news_list.list2 > li.news";
  const items = [];
  let current;
  const parser = new HTMLRewriter()
    .on(selector, {element() { current = { text: "", date: "" }; items.push(current); }})
    .on(selector + (graduate ? " span.Article_Title a[href]" : " span.news_title a[href]"), {
      element(a) {
        current.url = articleURL(source, a.getAttribute("href"));
        current.title = a.getAttribute("title")?.trim();
      },
      text(t) { current.text += t.text; }
    })
    .on(selector + (graduate ? " span.Article_PublishDate" : " span.news_meta"), {
      text(t) { current.date += t.text; }
    });
  if (!(await bytes(parser.transform(response), 2_000_000))) throw new Error("large source");
  return items.map(a => ({ url:a.url, title:(a.title || a.text.trim()).slice(0,180), date:a.date.trim() }))
    .filter(a => a.url && a.title && /^\d{4}-\d{2}-\d{2}$/.test(a.date));
}

async function syncNotices(db, name, now) {
  const status = {result:"network", count:0};
  try {
    const articles = await readNotices(name, status);
    status.count = articles.length;
    if (!articles.length) return;
    status.result = "store";
    await publishNotices(db, name, articles, now);
    status.result = "ok";
  } finally {
    // Overwrite the last check only. An unavailable list never establishes a feed baseline.
    await db.prepare("INSERT OR REPLACE INTO notice_checks(channel,checked,result,articles) VALUES(?,?,?,?)")
      .bind(name, now, status.result, status.count).run();
  }
}

async function exclusive(db, id, now, run) {
  const until = now + 90_000;
  const lock = await db.prepare("INSERT INTO locks(id,until_ms) VALUES(?,?) ON CONFLICT(id) " +
    "DO UPDATE SET until_ms=excluded.until_ms WHERE until_ms<=?").bind(id, until, now).run();
  if (!lock.meta.changes) return;
  try { await run(); }
  finally { await db.prepare("DELETE FROM locks WHERE id=? AND until_ms=?").bind(id, until).run(); }
}

export async function refreshTestFlight(env, now, request = fetch) {
  if (env.PUSH_MODE === "sandbox") {
    // Alpha never needs App Store Connect credentials. It mirrors the already verified public feed.
    if (!env.TF_MANIFEST) return;
    const url = new URL(env.TF_MANIFEST);
    if (url.protocol !== "https:" || url.username || url.password || url.search || url.hash ||
        ["openahu.org","www.openahu.org"].includes(url.hostname.replace(/\.$/, "")) || url.pathname !== "/v1/testflight.json") {
      throw new Error("invalid feed");
    }
    const response = await request(url, {redirect: "manual", signal: AbortSignal.timeout(6000)});
    if (response.status === 404) return publishRelease(env.DB, null, now);
    if (!response.ok) throw new Error("feed unavailable");
    const raw = await bytes(response,2048);
    if (!raw) throw new Error("invalid feed");
    const {version,build,joinCode} = JSON.parse(new TextDecoder().decode(raw));
    const key = versionKey(version,build);
    if (!key || !/^[a-zA-Z0-9]{8}$/.test(joinCode)) throw new Error("invalid release");
    return publishRelease(env.DB, {key,manifest:{version,build,joinCode},expiration:now+86400000}, now);
  }
  if (!env.ASC_GROUP_ID) return;
  await exclusive(env.DB, "testflight", now, async () => {
    const release = await readRelease(env, now, request);
    await publishRelease(env.DB, release, now);
  });
}

function collecting(env) {
  return env.PUSH_MODE === "production" || env.PUSH_MODE === "sandbox";
}

function sending(env) {
  return collecting(env) &&
    !!(env.TOKEN_AES_KEY && env.APNS_KEY_ID && env.APNS_TEAM_ID && env.APNS_PRIVATE_KEY);
}

// Use the same minute window in D1 when a native rate-limit binding is absent.
export async function permit(env, name, source, now) {
  const binding = env[name];
  if (binding) return (await binding.limit({key:source})).success;
  const window = Math.floor(now / 60000);
  const bucket = await digest([name,window,source].join("/"));
  const max = name === "WEBHOOK_LIMIT" ? 60 : 120;
  const hit = await env.DB.prepare("INSERT INTO rate_buckets(id,hits,expires) VALUES(?,1,?) " +
    "ON CONFLICT(id) DO UPDATE SET hits=hits+1 WHERE hits<? RETURNING hits")
    .bind(bucket, (window+1)*60000, max).first();
  return !!hit;
}

const reply = status => new Response(null, { status, headers: { "Cache-Control":"no-store" } });
async function route(request, env, ctx) {
  const path = new URL(request.url).pathname;
  const now = Date.now();
  const source = request.headers.get("cf-connecting-ip") || "local";
  if (path === "/health" && request.method === "GET") {
    const schema = await env.DB.prepare("SELECT count(*) AS n FROM sqlite_master WHERE type='table' AND name IN ('installs','feeds','events','deliveries','locks','rate_buckets')").first();
    if (schema.n !== 6) return reply(503);
    return Response.json({ok:true}, {headers:{"Cache-Control":"no-store"}});
  }
  if (request.method === "GET" && ["/v1/testflight.json","/ahutong/testflight.json"].includes(path)) {
    if (!collecting(env) || (env.PUSH_MODE === "production" && !env.ASC_GROUP_ID)) return reply(404);
    return publicManifest(await getManifest(env.DB, now));
  }
  if (path === "/v1/apple" && request.method === "POST") {
    if (!env.ASC_WEBHOOK_SECRET) return reply(503);
    if (!await permit(env, "WEBHOOK_LIMIT", source, now)) return reply(429);
    if (!collecting(env)) return reply(503);
    const data = await bytes(request, 65536);
    if (!data || !await validWebhook(data, request.headers.get("X-Apple-Signature"), env.ASC_WEBHOOK_SECRET)) return reply(401);
    let event;
    try { event = JSON.parse(new TextDecoder().decode(data)).data; } catch { return reply(400); }
    if (event?.type === "buildBetaDetailExternalBuildStateUpdated") {
      if (!env.ASC_GROUP_ID || env.PUSH_MODE === "sandbox") return reply(503);
      if (!/^[0-9a-f-]{16,64}$/i.test(event.id || "")) return reply(400);
      const seen = await env.DB.prepare("SELECT 1 FROM locks WHERE id=? AND until_ms>?")
        .bind("event-" + event.id, now).first();
      if (seen) return reply(204);
      await refreshTestFlight(env, now);
      await env.DB.prepare("INSERT OR REPLACE INTO locks(id,until_ms) VALUES(?,?)")
        .bind("event-" + event.id, now + 86400000).run();
    }
    return reply(204);
  }
  if (path !== "/v1/subscriptions" || !["PUT", "DELETE"].includes(request.method)) return reply(404);
  if (!await permit(env, "SUBSCRIPTIONS_LIMIT", source, now)) return reply(429);
  const credential = request.headers.get("Authorization");
  if (!/^Bearer [A-Za-z0-9+/]{96}$/.test(credential || "")) return reply(401);
  const id = await digest(credential);
  if (request.method === "DELETE") {
    await subscribe(env.DB, id, null, now);
    return reply(204);
  }
  const registrationOnly = env.PUSH_MODE === "register" && env.TOKEN_AES_KEY && !env.SANDBOX_TOPIC;
  if (!registrationOnly && !sending(env)) return reply(503);
  const data = await bytes(request, 2048);
  if (!data) return reply(413);
  let item;
  try { item = registration(JSON.parse(new TextDecoder().decode(data))); } catch { return reply(400); }
  if (!item) return reply(400);
  if (env.PUSH_MODE === "sandbox" && await digest(item.token) !== env.SANDBOX_TOKEN_HASH) return reply(403);
  if (!await subscribe(env.DB, id, item, now, env.TOKEN_AES_KEY)) return reply(409);
  // A paired alpha can collect its own manual test while a new Cron trigger propagates.
  if (env.PUSH_MODE === "sandbox") ctx.waitUntil(flushManualTest(env, id, now));
  return reply(204);
}

async function flushManualTest(env, id, now) {
  const row = await env.DB.prepare("SELECT d.event,d.install,d.attempts FROM deliveries d JOIN events e ON e.id=d.event " +
    "WHERE d.install=? AND d.state='pending' AND d.due<=? AND e.batch='alpha-manual' AND e.expires>? " +
    "ORDER BY d.due LIMIT 1").bind(id, now, now).first();
  if (row) await deliver(env, now, [row]);
}

// Recheck at send time: queued work may predate a disabled source or a change in environment.
export function productionEventAllowed(env, row) {
  if (env.PUSH_MODE !== "production" || env.SANDBOX_TOPIC || row.batch === "alpha-manual") return false;
  try {
    const data = JSON.parse(row.payload);
    if (row.channel === "testflight") {
      return !!(env.ASC_GROUP_ID && env.ASC_ISSUER_ID && env.ASC_KEY_ID && env.ASC_PRIVATE_KEY &&
        row.version_key && row.event === "tf-" + row.version_key && data.aps?.category === "ahu.testflight" &&
        versionKey(data.version, data.build) === row.version_key);
    }
    return /^[a-f0-9]{64}$/.test(row.event) && (env.NOTICE_SOURCES || "").split(",").includes(row.channel) &&
      data.channel === row.channel && data.aps?.category === "ahu.campus-notice" &&
      typeof data.url === "string" && articleURL(row.channel, data.url) === data.url;
  } catch { return false; }
}

async function deliver(env, now, targets) {
  if (!sending(env)) return;
  await dispatch(env.DB, now, async row => {
    if (env.PUSH_MODE === "production" && !productionEventAllowed(env, row)) return "rejected";
    let result = "decrypt";
    try {
      const token = await unseal(env.TOKEN_AES_KEY, row.install, row.token);
      result = "topic";
      if (env.PUSH_MODE === "sandbox" && await digest(token) !== env.SANDBOX_TOKEN_HASH) return "rejected";
      return await sendAPNs(env, {...row, token}, now, fetch, value => { result = value; });
    } catch {
      // A transport failure may have happened after Apple accepted the alert. Never replay that request.
      return result === "transport" ? "uncertain" : "retry";
    } finally {
      // Diagnostics must never retry a successful send or expose a token, URL or exception text.
      if (env.PUSH_MODE === "sandbox") {
        await env.DB.prepare("UPDATE deliveries SET last_result=? WHERE event=? AND install=?")
          .bind(result, row.event, row.install).run().catch(() => {});
      }
    }
  }, targets);
}

export default {
  async fetch(request, env, ctx) {
    try { return await route(request, env, ctx); }
    catch { return reply(503); }
  },
  async scheduled(event, env) {
    const now = event.scheduledTime;
    const minute = Math.floor(now / 60_000);
    // Stagger upstream sources to keep each invocation within the free plan's CPU and subrequest limits.
    const slot = minute % 5;
    try {
      if (slot === 0 && collecting(env)) await refreshTestFlight(env, now);
      const name = Object.keys(sources)[slot - 1];
      if (name && (env.NOTICE_SOURCES || "").split(",").includes(name) && sending(env)) {
        await exclusive(env.DB, name, now, () => syncNotices(env.DB, name, now));
      }
    } catch { console.warn("A notice source is unavailable", slot); }
    if (minute % 60 === 0) await expireContent(env.DB, now);
    if (minute % 1440 === 0) await maintain(env.DB, now);
    if (!sending(env)) return;
    if (!env.JOBS) {
      // A long campus page can consume most of the free-plan D1 queries for this tick.
      if (slot >= 1 && slot <= 3 && (env.NOTICE_SOURCES || "").includes(Object.keys(sources)[slot - 1])) return;
      return deliver(env, now);
    }
    const rows = await pending(env.DB, now, 600);
    const messages = [];
    for (let i = 0; i < rows.length; i += 6) messages.push({body:rows.slice(i, i + 6)});
    if (messages.length) await env.JOBS.sendBatch(messages);
  },
  async queue(batch, env) {
    for (const message of batch.messages) {
      await deliver(env, Date.now(), message.body);
      message.ack();
    }
  }
};
