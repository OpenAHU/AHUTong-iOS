import { seal } from "./vault.mjs";
import { versionKey } from "./apple.mjs";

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
  const { deviceToken, channels, version, build } = body ?? {};
  if (typeof deviceToken !== "string" || !/^(?:[a-f0-9]{2}){16,256}$/.test(deviceToken) ||
      !Array.isArray(channels) || !channels.length || channels.length > topics.length ||
      !channels.every(c => topics.includes(c))) return null;
  const testflight = channels.includes("testflight");
  const key = testflight ? versionKey(version, build) : null;
  if (testflight && !key) return null;
  return { token: deviceToken, channels: JSON.stringify([...new Set(channels)].sort()), key };
}

export async function subscribe(db, id, item, now, secret) {
  if (!item) return db.prepare("DELETE FROM installs WHERE id=?").bind(id).run();
  const hash = await digest(item.token);
  const prior = await db.prepare("SELECT id,token_hash,channels,version_key,updated FROM installs WHERE id=? OR token_hash=?")
    .bind(id,hash).all();
  if (prior.results.some(r => r.id !== id)) return false;
  const previous = prior.results[0];
  if (previous && previous.token_hash === hash && previous.channels === item.channels &&
      previous.version_key === item.key && previous.updated > now - day) return true;
  const ciphertext = await seal(secret, id, item.token);
  await db.batch([
    db.prepare("INSERT INTO installs(id,token,token_hash,channels,version_key,updated) VALUES(?,?,?,?,?,?) " +
      "ON CONFLICT(id) DO UPDATE SET token=excluded.token, token_hash=excluded.token_hash, channels=excluded.channels, " +
      "version_key=excluded.version_key, updated=excluded.updated")
      .bind(id, ciphertext, hash, item.channels, item.key, now),
    db.prepare("DELETE FROM deliveries WHERE install=? AND state='pending' AND event IN " +
      "(SELECT id FROM events WHERE channel NOT IN (SELECT value FROM json_each(?)) OR version_key<=?)")
      .bind(id, item.channels, item.key)
  ]);
  return true;
}

export async function getManifest(db, now) {
  const row = await db.prepare("SELECT manifest,checked,expires FROM feeds WHERE channel=?").bind("testflight").first();
  if (!row?.manifest || row.expires <= now) return null;
  if (row.checked <= now - 15 * minute) return undefined;
  return JSON.parse(row.manifest);
}

// Insert the event and its audience in one D1 transaction. Only a newly inserted event can fan out.
function record(db, id, channel, payload, expires, key = null) {
  const batch = crypto.randomUUID();
  return [
    db.prepare("INSERT OR IGNORE INTO events(id,channel,payload,expires,version_key,batch) VALUES(?,?,?,?,?,?)")
      .bind(id, channel, JSON.stringify(payload), expires, key, batch),
    db.prepare("INSERT OR IGNORE INTO deliveries(event, install, due) " +
      "SELECT ?,id,0 FROM installs WHERE EXISTS(SELECT 1 FROM events WHERE id=? AND batch=?) AND ? IN (SELECT value FROM json_each(channels)) " +
      "AND (? IS NULL OR version_key<?)").bind(id, id, batch, channel, key, key)
  ];
}

export async function publishRelease(db, release, now) {
  const manifest = release ? JSON.stringify(release.manifest) : null;
  const previous = await db.prepare("SELECT manifest FROM feeds WHERE channel=?").bind("testflight").first();
  if (previous && previous.manifest === manifest) {
    await db.prepare("UPDATE feeds SET checked=?,expires=? WHERE channel='testflight'").bind(now, release?.expiration ?? null).run();
    return;
  }
  const queries = [
    db.prepare("INSERT INTO feeds(channel,checked,manifest,expires) VALUES('testflight',?,?,?) " +
      "ON CONFLICT(channel) DO UPDATE SET checked=excluded.checked,manifest=excluded.manifest,expires=excluded.expires")
      .bind(now, manifest, release?.expiration ?? null),
    db.prepare("DELETE FROM deliveries WHERE state='pending' AND event IN " +
      "(SELECT id FROM events WHERE channel='testflight' AND version_key IS NOT ?)")
      .bind(release?.key ?? null)
  ];
  if (release) {
    const { version, build } = release.manifest;
    queries.push(...record(db, "tf-" + release.key, "testflight", {
      aps: { alert: { title: "安大通更新", body: version + "（" + build + "）已开放测试，点按前往 TestFlight。" },
             sound: "default", category: "ahu.testflight" }, version, build
    }, Math.min(release.expiration, now + day), release.key));
  }
  await db.batch(queries);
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
    const row = await db.prepare("SELECT d.event,d.install,e.payload,e.expires,e.batch,i.token,i.updated,e.channel,e.version_key FROM deliveries d " +
      "JOIN events e ON e.id=d.event JOIN installs i ON i.id=d.install " +
      "WHERE d.event=? AND d.install=? AND e.expires>? AND e.channel IN (SELECT value FROM json_each(i.channels)) " +
      "AND (e.version_key IS NULL OR i.version_key<e.version_key)").bind(event, install, now).first();
    let state = "expired";
    if (row) {
      if (row.channel === "testflight") {
        const manifest = await getManifest(db, now);
        if (manifest === undefined) {
          // No APNs attempt. Wait for Apple to confirm availability again, without spending the retry budget.
          await db.prepare("UPDATE deliveries SET attempts=?,due=? WHERE event=? AND install=? AND attempts=? AND state='pending'")
            .bind(attempts, now + 5 * minute, event, install, attempts + 1).run();
          continue;
        }
        if (!manifest || versionKey(manifest.version, manifest.build) !== row.version_key) {
          await db.prepare("DELETE FROM deliveries WHERE event=? AND install=? AND state='pending'")
            .bind(event, install).run();
          continue;
        }
      }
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
    db.prepare("UPDATE feeds SET manifest=NULL WHERE expires<=? AND manifest IS NOT NULL").bind(now),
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
