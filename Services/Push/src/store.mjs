import { seal } from "./vault.mjs";

export const sources = {
  campus: ["学校", "www.ahu.edu.cn", "15046"],
  academic: ["教务处", "jwc.ahu.edu.cn", "10314"],
  graduate: ["研究生院", "graschool.ahu.edu.cn", "9577"]
};
const topics = [...Object.keys(sources), "testflight"];
const minute = 60_000;
const day = 1440 * minute;

export async function digest(text) {
  const bytes = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return Array.from(new Uint8Array(bytes), b => b.toString(16).padStart(2, "0")).join("");
}

export function registration(body) {
  const { deviceToken, channels } = body ?? {};
  if (typeof deviceToken !== "string" || !/^(?:[a-f0-9]{2}){16,256}$/.test(deviceToken) ||
      !Array.isArray(channels) || !channels.length || channels.length > topics.length ||
      !channels.every(c => topics.includes(c))) return null;
  const campus = [...new Set(channels.filter(channel => Object.hasOwn(sources, channel)))].sort();
  return { token: deviceToken, channels: JSON.stringify(campus) };
}

export async function subscribe(db, id, item, now, secret) {
  if (!item) return db.prepare("DELETE FROM installs WHERE id=?").bind(id).run();
  const hash = await digest(item.token);
  const prior = await db.prepare("SELECT id,token_hash,channels,version_key,updated FROM installs WHERE id=? OR token_hash=?")
    .bind(id,hash).all();
  if (prior.results.some(r => r.id !== id)) return false;
  const previous = prior.results[0];
  if (previous && previous.token_hash === hash && previous.channels === item.channels &&
      previous.version_key == null && previous.updated > now - day) return true;
  const ciphertext = await seal(secret, id, item.token);
  await db.batch([
    db.prepare("INSERT INTO installs(id,token,token_hash,channels,version_key,updated) VALUES(?,?,?,?,?,?) " +
      "ON CONFLICT(id) DO UPDATE SET token=excluded.token, token_hash=excluded.token_hash, channels=excluded.channels, " +
      "version_key=excluded.version_key, updated=excluded.updated")
      .bind(id, ciphertext, hash, item.channels, null, now),
    db.prepare("DELETE FROM deliveries WHERE install=? AND state='pending' AND event IN " +
      "(SELECT id FROM events WHERE channel NOT IN (SELECT value FROM json_each(?)))")
      .bind(id, item.channels)
  ]);
  return true;
}

// Insert the event and its audience in one D1 transaction. Only a newly inserted event can fan out.
function record(db, id, channel, payload, expires) {
  const batch = crypto.randomUUID();
  return [
    db.prepare("INSERT OR IGNORE INTO events(id,channel,payload,expires,batch) VALUES(?,?,?,?,?)")
      .bind(id, channel, JSON.stringify(payload), expires, batch),
    db.prepare("INSERT OR IGNORE INTO deliveries(event, install, due) " +
      "SELECT ?,id,0 FROM installs WHERE EXISTS(SELECT 1 FROM events WHERE id=? AND batch=?) AND ? IN (SELECT value FROM json_each(channels))")
      .bind(id, id, batch, channel)
  ];
}

function noticeID(channel, url) {
  return digest(channel + "/" + url.replace(/\/pagem\.htm$/, "/page.htm"));
}

export async function publishNotices(db, channel, articles, now) {
  if (!articles.length) throw new Error("empty source");
  const baseline = await db.prepare("SELECT checked FROM feeds WHERE channel=?").bind(channel).first();
  const queries = [];
  const campusDate = value => new Date(value + 8 * 3600000).toISOString().slice(0, 10);
  const today = campusDate(now);
  const items = articles.slice(0, 20).filter(a => a.date <= today);
  if (!items.length) throw new Error("no published notices");
  const ids = await Promise.all(items.map(a => noticeID(channel, a.url)));
  const known = await db.prepare("SELECT id FROM events WHERE id IN (" + ids.map(() => "?").join(",") + ")")
    .bind(...ids).all();
  const seen = new Set(known.results.map(row => row.id));
  for (const [index, article] of items.entries()) {
    const id = ids[index];
    if (seen.has(id)) continue;
    seen.add(id);
    const payload = { aps: { alert: { title: sources[channel][0] + "通知", body: article.title },
      sound: "default", category: "ahu.campus-notice" }, channel, url: article.url };
    const statements = record(db, id, channel, payload, now + day);
    // Seed quietly on first use or after a prolonged outage. Never replay older archive items.
    if (!baseline || now - baseline.checked >= day || article.date < campusDate(baseline.checked)) statements.pop();
    queries.push(...statements);
  }
  queries.push(db.prepare("INSERT OR REPLACE INTO feeds(channel,checked) VALUES(?,?)").bind(channel, now));
  await db.batch(queries);
}

export async function pending(db, now, limit) {
  return (await db.prepare("SELECT event,install,attempts FROM deliveries WHERE state='pending' AND due<=? " +
    "ORDER BY due LIMIT ?").bind(now, limit).all()).results;
}

async function repostID(row) {
  if (row.channel !== "campus" && row.channel !== "graduate") return null;
  const url = JSON.parse(row.payload).url;
  if (!url?.startsWith("https://www.ahu.edu.cn/")) return null;
  return noticeID(row.channel === "campus" ? "graduate" : "campus", url);
}

export async function dispatch(db, now, send, targets = null) {
  const rows = targets ?? await pending(db, now, 6);
  for (const { event, install, attempts } of rows) {
    const lease = await db.prepare("UPDATE deliveries SET due=?, attempts=attempts+1 " +
      "WHERE event=? AND install=? AND state='pending' AND due<=? AND attempts=?")
      .bind(now + 2 * minute, event, install, now, attempts).run();
    if (!lease.meta.changes) continue;
    const row = await db.prepare("SELECT d.event,d.install,e.payload,e.expires,e.batch,i.token,i.updated,e.channel FROM deliveries d " +
      "JOIN events e ON e.id=d.event JOIN installs i ON i.id=d.install " +
      "WHERE d.event=? AND d.install=? AND e.expires>? AND e.channel IN (SELECT value FROM json_each(i.channels)) " +
      "AND e.channel IN ('campus','academic','graduate') AND e.version_key IS NULL").bind(event, install, now).first();
    let state = "expired";
    if (row) {
      // A school article can also appear in the graduate feed. Keep each audience, claim once per installation.
      const other = await repostID(row);
      const claim = await db.prepare("UPDATE deliveries SET state='sending' WHERE event=? AND install=? AND attempts=? " +
        "AND state='pending' AND NOT EXISTS (SELECT 1 FROM deliveries WHERE event=? AND install=? " +
        "AND state IN ('sending','sent','uncertain'))")
        .bind(event, install, attempts + 1, other, install).run();
      if (claim.meta.changes) {
        try { state = await send(row); } catch { state = "uncertain"; }
      } else {
        state = "duplicate";
      }
      if (state === "invalid") {
        await db.prepare("DELETE FROM installs WHERE id=? AND token=? AND updated=?").bind(install, row.token, row.updated).run();
      }
    }
    if (state === "retry") state = attempts < 6 ? "pending" : "failed";
    await db.prepare("UPDATE deliveries SET state=?,due=? WHERE event=? AND install=? AND attempts=?")
      .bind(state, now + Math.min(2 ** attempts, 60) * minute, event, install, attempts + 1).run();
  }
}

// Retain just the event fingerprint after one delivery window. Never redeliver archive entries.
export async function expireContent(db, now) {
  await db.batch([
    db.prepare("DELETE FROM deliveries WHERE event IN (SELECT id FROM events WHERE expires<=? AND payload!='')").bind(now),
    db.prepare("UPDATE events SET payload='' WHERE expires<=? AND payload!=''").bind(now),
    db.prepare("DELETE FROM rate_buckets WHERE expires<=?").bind(now)
  ]);
}

export async function maintain(db, now) {
  await db.batch([
    db.prepare("DELETE FROM installs WHERE updated<?").bind(now - 90 * day),
    db.prepare("DELETE FROM events WHERE expires<?").bind(now - 90 * day),
    db.prepare("DELETE FROM locks WHERE until_ms<?").bind(now)
  ]);
}
