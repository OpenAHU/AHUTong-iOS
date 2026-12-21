import { test, before, after, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { generateKeyPairSync, randomBytes } from "node:crypto";
import { Miniflare, convertV4MiniflareOptions } from "miniflare";
import { digest, dispatch, expireContent, maintain, pending, publishNotices, registration, subscribe } from "../src/store.mjs";
import { unseal } from "../src/vault.mjs";

const now=Date.now(), secret=randomBytes(32).toString("base64");
const install=id => "install-"+id;
const device=id => id.toString(16).padStart(64,"0");
const selection=id => registration({ deviceToken:device(id), channels:["academic"] });
const item = (id,time=now) => ({title:"Notice "+id, date:new Date(time+8*3600000).toISOString().slice(0,10),
  url:"https://jwc.ahu.edu.cn/2026/1221/c10314a"+id+"/page.htm"});
const host="https://push.example";
let mf,db;
let simulatedFetch;
before(async () => {
  const cfg=JSON.parse(await readFile("wrangler.jsonc","utf8"));
  const {privateKey}=generateKeyPairSync("ec",{namedCurve:"P-256"});
  mf=new Miniflare(convertV4MiniflareOptions({
    cf:false,
    modules:true, scriptPath:"build/index.js", compatibilityDate:cfg.compatibility_date,
    d1Databases:["DB"], ratelimits:Object.fromEntries(cfg.ratelimits.map(({name,...r})=>[name,r])),
    bindings:{ NOTICE_SOURCES:"campus,academic,graduate", PUSH_MODE:"sandbox", APNS_TEAM_ID:"team",APNS_KEY_ID:"key", SANDBOX_TOPIC:"test.alpha",
      APNS_PRIVATE_KEY:privateKey.export({type:"pkcs8",format:"pem"}),
      TOKEN_AES_KEY:secret, SANDBOX_TOKEN_HASH:await digest(device(1)) },
    outboundService: request => {
      if (!simulatedFetch) throw Error("Unexpected network access");
      return simulatedFetch(request);
    }
  }));
  db=await mf.getD1Database("DB");
  for (const name of ["0001_push.sql","0002_rate_buckets.sql","0003_receipt.sql","0004_notice_checks.sql"]) {
    const sql=await readFile("migrations/"+name,"utf8");
    for (const statement of sql.split(";").map(s=>s.trim()).filter(Boolean)) await db.prepare(statement).run();
  }
});
beforeEach(async () => {
  for (const table of ["deliveries","events","feeds","installs","locks","notice_checks"]) await db.prepare("DELETE FROM "+table).run();
});
after(async () => { await mf?.dispose(); });

test("Worker bundle refuses unsigned events, enforces sandbox allowlist and supports idempotent opt-out",async()=>{
  const url=host+"/v1/subscriptions";
  const request=(n,method="PUT")=>mf.dispatchFetch(url,{method,headers:{Authorization:"Bearer "+"a".repeat(96)},
    body:method==="DELETE"?undefined:JSON.stringify({deviceToken:device(n),channels:["academic"]})});
  assert.equal((await mf.dispatchFetch(host+"/v1/apple",{method:"POST",body:"{}"})).status,404);
  assert.equal((await mf.dispatchFetch(url,{method:"PUT",body:"{}"})).status,401);
  assert.equal((await request(2)).status,403);
  assert.equal((await request(1)).status,204);
  assert.equal((await request(1)).status,204);
  assert.equal((await db.prepare("SELECT COUNT(*) AS n FROM installs").first()).n,1);
  assert.equal((await request(1,"DELETE")).status,204);
  assert.equal((await request(1,"DELETE")).status,204);
  assert.equal((await db.prepare("SELECT COUNT(*) AS n FROM installs").first()).n,0);
});

test("Registration-only mode accepts preferences and deletion but cannot notify, collect or expose stale builds", async () => {
  const { default: service } = await import("../src/index.mjs");
  const env = {DB:db, PUSH_MODE:"register", TOKEN_AES_KEY:secret, APNS_TEAM_ID:"team", APNS_KEY_ID:"id",
    APNS_PRIVATE_KEY:"unused", NOTICE_SOURCES:"campus,graduate,academic",
    JOBS:{sendBatch:()=>assert.fail("unexpected queue operation")}};
  const request = method => service.fetch(new Request(host+"/v1/subscriptions", {
    method, headers:{Authorization:"Bearer "+"b".repeat(96)},
    body:method==="PUT" ? JSON.stringify({deviceToken:device(2),channels:["testflight","campus"],version:"1.0.0",build:4}) : undefined
  }),env);
  assert.equal((await request("PUT")).status,204);
  assert.equal((await db.prepare("SELECT channels FROM installs").first()).channels,'["campus"]');
  await db.prepare("INSERT INTO events(id,channel,payload,batch,expires) VALUES('test','campus','{}','test',?)")
    .bind(now+60000).run();
  await db.prepare("INSERT INTO deliveries(event,install,due) SELECT 'test',id,0 FROM installs").run();
  assert.equal((await service.fetch(new Request(host+"/v1/testflight.json"),env)).status,404);
  const rows = await pending(db,now,6);
  assert.equal(rows.length,1);
  await service.queue({messages:[{body:rows,ack(){}}]},env);
  for (let i=0; i<5; i++) await service.scheduled({scheduledTime:now+i*60000},env);
  assert.equal((await db.prepare("SELECT count(*) AS n FROM notice_checks").first()).n,0);
  assert.equal((await db.prepare("SELECT attempts FROM deliveries").first()).attempts,0);
  assert.equal((await request("DELETE")).status,204);
  assert.equal((await db.prepare("SELECT count(*) AS n FROM installs").first()).n,0);
  env.PUSH_MODE="off";
  assert.equal((await request("PUT")).status,503);
  assert.equal((await request("DELETE")).status,204);
});

test("Production refuses manual, mismatched and disabled sources at dispatch", async () => {
  const { productionEventAllowed } = await import("../src/index.mjs");
  const env={PUSH_MODE:"production",NOTICE_SOURCES:"campus"};
  const notice={event:"a".repeat(64),batch:"generated",channel:"campus",payload:JSON.stringify({
    aps:{category:"ahu.campus-notice"},channel:"campus",url:"https://www.ahu.edu.cn/2026/1221/c15046a99/page.htm"})};
  assert.ok(productionEventAllowed(env,notice));
  assert.ok(!productionEventAllowed(env,{...notice,batch:"alpha-manual"}));
  assert.ok(!productionEventAllowed(env,{...notice,event:"alpha-123"}));
  assert.ok(!productionEventAllowed({...env,NOTICE_SOURCES:"academic"},notice));
  assert.ok(!productionEventAllowed({...env,SANDBOX_TOPIC:"alpha"},notice));
  assert.ok(!productionEventAllowed(env,{...notice,channel:"testflight"}));
});

test("Production dispatch signs one campus notification only for still-subscribed devices", async t=>{
  const { default:service }=await import("../src/index.mjs");
  const {privateKey}=generateKeyPairSync("ec",{namedCurve:"P-256"});
  const env={DB:db, PUSH_MODE:"production", NOTICE_SOURCES:"academic", TOKEN_AES_KEY:secret,
    APNS_KEY_ID:"simulated", APNS_TEAM_ID:"fixture", APNS_PRIVATE_KEY:privateKey.export({type:"pkcs8",format:"pem"})};
  const sent=[];
  const original=globalThis.fetch;
  globalThis.fetch=async(url,init)=>{
    sent.push({url,topic:init.headers["apns-topic"],category:JSON.parse(init.body).aps.category});
    return new Response(null,{status:200});
  };
  t.after(()=>{globalThis.fetch=original;});
  const sync=(n,channels)=>service.fetch(new Request(host+"/v1/subscriptions",{
    method:channels ? "PUT" : "DELETE",
    headers:{Authorization:"Bearer "+String(n).repeat(96)},
    body:channels ? JSON.stringify({deviceToken:device(n),channels}) : undefined
  }),env);
  for(const n of [1,2,3]) assert.equal((await sync(n,["academic","testflight"])).status,204);
  await publishNotices(db,"academic",[item(1)],now);
  assert.equal((await pending(db,now,6)).length,0);
  await publishNotices(db,"academic",[item(2),item(2)],now+1);
  assert.equal((await sync(2,["campus"])).status,204);
  assert.equal((await sync(3,null)).status,204);
  const scheduledTime=Math.floor(now/300000)*300000+300000;
  for (let i=0;i<2;i++) await service.scheduled({scheduledTime},env);
  assert.deepEqual(sent,[{url:"https://api.push.apple.com/3/device/"+device(1),
    topic:"org.openahu.ahutong",category:"ahu.campus-notice"}]);
});

test("Only the paired alpha can retry its own pending manual test on sync",async()=>{
  const {default:service}=await import("../src/index.mjs");
  const env={DB:db,PUSH_MODE:"sandbox",SANDBOX_TOPIC:"test.alpha",SANDBOX_TOKEN_HASH:await digest(device(1)),
    APNS_TEAM_ID:"test",APNS_KEY_ID:"test",APNS_PRIVATE_KEY:"invalid",TOKEN_AES_KEY:secret};
  const sync=async n=>{
    const jobs=[];
    const request=new Request(host+"/v1/subscriptions",{method:"PUT",headers:{Authorization:"Bearer "+"x".repeat(96)},
      body:JSON.stringify({deviceToken:device(n),channels:["campus"]})});
    const response=await service.fetch(request,env,{waitUntil:job=>jobs.push(job)});
    await Promise.all(jobs);
    return response.status;
  };
  assert.equal(await sync(1),204);
  for (const batch of ["alpha-manual","normal"]) {
    await db.prepare("INSERT INTO events(id,channel,payload,batch,expires) VALUES(?,'campus','{}',?,?)")
      .bind(batch,batch,Date.now()+60000).run();
    await db.prepare("INSERT INTO deliveries(event,install,due) SELECT ?,id,0 FROM installs").bind(batch).run();
  }
  const attempts=async()=> (await db.prepare("SELECT attempts FROM deliveries ORDER BY event").all()).results.map(r=>r.attempts);
  assert.equal(await sync(2),403);
  assert.deepEqual(await attempts(),[0,0]);
  // The fixture has no valid APNs credentials. Signing fails before network access and backs off.
  assert.equal(await sync(1),204);
  assert.equal(await sync(1),204);
  assert.deepEqual(await attempts(),[1,0]);
  assert.equal((await db.prepare("SELECT last_result FROM deliveries WHERE event='alpha-manual'").first()).last_result,"sign");
});

test("Deployed bundle can sign and send through the Workers fetch implementation without following redirects", async t=>{
  const requests=[];
  simulatedFetch = request => {
    requests.push(request.url);
    return requests.length===1 ? Response.redirect("https://blocked.example/") : new Response(null,{status:200});
  };
  t.after(()=>{simulatedFetch=undefined;});
  await subscribe(db,"paired",selection(1),now,secret);
  const worker=await mf.getWorker();
  for (const id of ["redirect","success"]) {
    await db.prepare("INSERT INTO events(id,channel,payload,batch,expires) VALUES(?,'academic','{}','test',?)")
      .bind(id,now+60000).run();
    await db.prepare("INSERT INTO deliveries(event,install,due) VALUES(?,'paired',0)").bind(id).run();
    await worker.scheduled({scheduledTime:Math.floor(now/300000)*300000,cron:"* * * * *"});
  }
  const result=await db.prepare("SELECT state,last_result FROM deliveries ORDER BY event").all();
  assert.deepEqual(result.results,[{state:"rejected",last_result:"HTTP 302"},{state:"sent",last_result:"HTTP 200"}]);
  assert.deepEqual(requests,Array(2).fill("https://api.sandbox.push.apple.com/3/device/"+device(1)));
});

test("Real Worker parser separates public list failures from a verified baseline", async t=>{
  const worker=await mf.getWorker();
  const start=Date.parse("2026-12-21T02:00:00Z");
  simulatedFetch = request => {
    const host=new URL(request.url).hostname;
    if (host==="jwc.ahu.edu.cn") return new Response("public list unavailable",{status:412});
    if (host==="graschool.ahu.edu.cn") return new Response('<ul class="wp_article_list"><li class="list_item"><span class="Article_Title"><a href="https://www.ahu.edu.cn/2026/1221/c15046a99/page.htm">Repost</a></span><span class="Article_PublishDate">2026-12-21</span></li></ul>');
    return new Response('<ul class="news_list list2"><li class="news"><span class="news_title"><a href="/2026/1221/c15046a44/page.htm">Notice</a></span><span class="news_meta">2026-12-21</span></li></ul>');
  };
  t.after(()=>{simulatedFetch=undefined;});
  for(const slot of [1,2,3]) await worker.scheduled({scheduledTime:start+slot*60000,cron:"* * * * *"});
  const checks=await db.prepare("SELECT channel,result,articles FROM notice_checks ORDER BY channel").all();
  assert.deepEqual(checks.results,[{channel:"academic",result:"HTTP 412",articles:0},
    {channel:"campus",result:"ok",articles:1},{channel:"graduate",result:"ok",articles:1}]);
  assert.equal((await db.prepare("SELECT COUNT(*) AS n FROM feeds").first()).n,2);
  assert.equal((await pending(db,now,6)).length,0);
});

test("Probing a source records health without a baseline, event or device delivery",async t=>{
  const {default:service}=await import("../src/index.mjs");
  const start=Math.floor(now/300000)*300000;
  const env={DB:db,PUSH_MODE:"production",NOTICE_PROBES:"campus",APNS_TEAM_ID:"team",APNS_KEY_ID:"id",
    APNS_PRIVATE_KEY:"fixture",TOKEN_AES_KEY:secret};
  let attempts=0;
  const original=globalThis.fetch;
  globalThis.fetch=async()=>{attempts++;return new Response("unavailable",{status:502});};
  t.after(()=>{globalThis.fetch=original;});
  for(const slot of [1,6]) await service.scheduled({scheduledTime:start+slot*60000},env);
  assert.equal(attempts,1);
  assert.equal((await db.prepare("SELECT result FROM notice_checks").first()).result,"HTTP 502");
  for(const table of ["events","deliveries","feeds"]) {
    assert.equal((await db.prepare("SELECT count(*) AS n FROM "+table).first()).n,0);
  }
});

test("Tokens at rest are bound to one installation; rotation preserves preferences without writes on unchanged sync",async()=>{
  await subscribe(db,"a",selection(1),now,secret);
  const first=await db.prepare("SELECT * FROM installs").first();
  assert.ok(!first.token.includes(device(1)));
  assert.equal(await unseal(secret,"a",first.token),device(1));
  await assert.rejects(unseal(secret,"b",first.token));
  assert.equal(await subscribe(db,"b",selection(1),now+1,secret),false);
  await subscribe(db,"a",selection(1),now+10000,secret);
  assert.equal((await db.prepare("SELECT updated FROM installs").first()).updated,now);
  await subscribe(db,"a",selection(2),now+20000,secret);
  assert.equal(await unseal(secret,"a",(await db.prepare("SELECT token FROM installs").first()).token),device(2));
});

test("A queued subscription change or opt-out wins over duplicate batches and legacy updates",async()=>{
  for(const id of [1,2,3]) await subscribe(db,install(id),selection(id),now,secret);
  await publishNotices(db,"academic",[item(1)],now);
  await publishNotices(db,"academic",[item(2)],now+1);
  await db.prepare("INSERT INTO events(id,channel,payload,batch,expires) VALUES('stale','testflight','{}','test',?)")
    .bind(now+60000).run();
  await db.prepare("UPDATE installs SET channels=? WHERE id=?").bind('["academic","testflight"]',install(3)).run();
  await db.prepare("INSERT INTO deliveries(event,install,due) VALUES('stale',?,0)").bind(install(3)).run();
  const targets=await pending(db,now+20,10);
  assert.equal(targets.length,4);
  await subscribe(db,install(1),null,now+21);
  await subscribe(db,install(2),registration({deviceToken:device(2),channels:["campus"]}),now+22,secret);
  const sent=[];
  const send=async row=>{sent.push([row.install,row.channel]);return "sent";};
  await Promise.all([dispatch(db,now+30,send,targets),dispatch(db,now+30,send,targets)]);
  assert.deepEqual(sent,[[install(3),"academic"]]);
});

test("No history spam on initial sync; temporary errors retry, APNs 410 retires a device",async()=>{
  await subscribe(db,"a",selection(1),now,secret);
  const article=n=>({title:"notice "+n,date:new Date(now + 8 * 3600000).toISOString().slice(0,10),
    url:"https://jwc.ahu.edu.cn/2026/1123/c10314a"+n+"/page.htm"});
  await publishNotices(db,"academic",[article(1)],now);
  assert.equal((await pending(db,now,10)).length,0);
  await publishNotices(db,"academic",[article(2),article(1)],now+1);
  await publishNotices(db,"academic",[article(2)],now+2);
  assert.equal((await pending(db,now+2,10)).length,1);
  await dispatch(db,now+3,async()=>"retry");
  assert.equal((await pending(db,now+1000,10)).length,0);
  assert.equal((await pending(db,now+61000,10)).length,1);
  await dispatch(db,now+61000,async()=>"invalid");
  assert.equal(await db.prepare("SELECT id FROM installs").first(),null);
});

test("Broadcast budget for 1,000 campus subscriptions; unchanged checks have bounded cost", async () => {
  await db.prepare("WITH RECURSIVE series(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM series WHERE i<1000) " +
    "INSERT INTO installs(id,token,token_hash,channels,version_key,updated) " +
    "SELECT 'id-'||i, 'fixture', 'hash-'||i, ?,?,? FROM series")
    .bind('["academic"]',null,now).run();
  let reads=0,writes=0;
  const capture = result => {
    reads += result.meta.rows_read;
    writes += result.meta.rows_written;
    return result;
  };
  const meter = {
    prepare: statement => ({
      bind: (...args) => {
        const q=db.prepare(statement).bind(...args);
        return {
          q, run:async()=>capture(await q.run()), all:async()=>capture(await q.all()),
          first:async()=>capture(await q.all()).results[0] || null
        };
      }
    }),
    batch:async queries=>(await db.batch(queries.map(s=>s.q))).map(capture)
  };
  await publishNotices(db,"academic",[item(1)],now-1);
  await publishNotices(meter,"academic",[item(2)],now);
  const initial = {reads,writes};
  assert.equal((await pending(db,now+10,1500)).length,1000);
  reads=writes=0;
  await publishNotices(meter,"academic",[item(2)],now+1);
  const repeat={reads,writes};
  assert.ok(reads<100 && writes<10);
  reads=writes=0;
  let accepted=0;
  await dispatch(meter,now+3,async()=>{accepted++;return "sent";});
  assert.equal(accepted,6);
  console.log("D1 local usage", {initial,repeat,sixDeliveries:{reads,writes}});
  assert.equal((await pending(db,now+10,1500)).length,994);
});

test("Rate limit denial occurs before reading or writing subscriptions", async () => {
  const {default:service}=await import("../src/index.mjs");
  const limited={limit: async () => ({success:false})};
  const response=await service.fetch(new Request(host+"/v1/subscriptions",{method:"PUT",body:"{}"}),
    {SUBSCRIPTIONS_LIMIT:limited});
  assert.equal(response.status,429);
});

test("Queues carry identifiers only and ignore delayed duplicate batches",async()=>{
  const {default:service}=await import("../src/index.mjs");
  await subscribe(db,"a",selection(1),now,secret);
  const article=n=>({title:"notice",date:new Date(now + 8 * 3600000).toISOString().slice(0,10),
    url:"https://jwc.ahu.edu.cn/2026/1123/c10314a"+n+"/page.htm"});
  await publishNotices(db,"academic",[article(1)],now);
  await publishNotices(db,"academic",[article(2)],now+1);
  const messages=[];
  const env={
    PUSH_MODE:"sandbox",DB:db,TOKEN_AES_KEY:secret,APNS_PRIVATE_KEY:"test",APNS_KEY_ID:"test",APNS_TEAM_ID:"test",
    SANDBOX_TOKEN_HASH:"not-allowed", JOBS:{sendBatch:async batch=>messages.push(...batch)}
  };
  await service.scheduled({scheduledTime:now+5},env);
  assert.equal(messages.length,1);
  assert.deepEqual(Object.keys(messages[0].body[0]).sort(),["attempts","event","install"]);
  let acked=0;
  const batch={messages:messages.map(m=>({...m,ack(){acked++;}}))};
  await service.queue(batch,env);
  await service.queue(batch,env);
  assert.equal(acked,2);
  const row=await db.prepare("SELECT state,attempts FROM deliveries").first();
  assert.equal(row.state,"rejected");
  assert.equal(row.attempts,1);
});

test("Hourly expiration removes bodies and deliveries but preserves short deduplication history",async()=>{
  const old = now - 86400000;
  await subscribe(db,"device",selection(1),old,secret);
  await publishNotices(db,"academic",[item(1,old)],old-1);
  await publishNotices(db,"academic",[item(2,old)],old);
  assert.ok((await db.prepare("SELECT payload FROM events").first()).payload.includes("academic"));
  assert.equal((await pending(db,old+1,6)).length,1);
  await expireContent(db,now);
  assert.equal((await db.prepare("SELECT payload FROM events").first()).payload,"");
  assert.equal((await pending(db,now,6)).length,0);
  assert.equal((await db.prepare("SELECT COUNT(*) AS n FROM installs").first()).n,1);
  await maintain(db,now+91*86400000);
  for (const table of ["installs","events","deliveries"]) {
    assert.equal((await db.prepare("SELECT count(*) AS n FROM "+table).first()).n,0);
  }
});

test("Dashboard smoke test checks schema without exposing the subscription database",async()=>{
  const res=await mf.dispatchFetch(host+"/health");
  assert.equal(res.status,200);
  assert.deepEqual(await res.json(),{ok:true});
});

test("Dashboard D1 limiting resets at the next minute without storing source addresses",async()=>{
  const {permit}=await import("../src/index.mjs");
  const source="192.0.2.2";
  assert.equal(await permit({DB:db},source,now),true);
  const row=await db.prepare("SELECT * FROM rate_buckets").first();
  assert.ok(!row.id.includes(source));
  await db.prepare("UPDATE rate_buckets SET hits=120").run();
  assert.equal(await permit({DB:db},source,now),false);
  assert.equal(await permit({DB:db},source,now+60000),true);
  await expireContent(db,now+120000);
  assert.equal(await db.prepare("SELECT * FROM rate_buckets").first(),null);
});

test("Scheduled source recovery seeds once, then delivers only new opted-in articles once", async t => {
  const worker = await mf.getWorker();
  const start = Math.floor(now/300000)*300000;
  const tick = minute => worker.scheduled({scheduledTime:start+minute*60000,cron:"* * * * *"});
  const sent=[];
  let articles = [];
  const day = new Date(now + 8 * 3600000).toISOString().slice(0,10);
  simulatedFetch = async request => {
    const host = new URL(request.url).hostname;
    if (host === "api.sandbox.push.apple.com") {
      sent.push({body:await request.json(), collapse:request.headers.get("apns-collapse-id")});
      return new Response(null,{status:200});
    }
    assert.equal(host,"jwc.ahu.edu.cn");
    if (!articles.length) return new Response("Unavailable",{status:412});
    return new Response('<ul class="news_list list2">' + articles.map(n =>
      '<li class="news"><span class="news_title"><a href="/2026/1221/c10314a'+n+'/page.htm">Notice '+n+
      '</a></span><span class="news_meta">'+day+'</span></li>').join("")+'</ul>');
  };
  t.after(()=>{simulatedFetch=undefined;});
  await subscribe(db,"paired",selection(1),now,secret);
  await tick(2);
  assert.equal(await db.prepare("SELECT checked FROM feeds WHERE channel='academic'").first(), null);
  articles = [1];
  await tick(7);
  await tick(9);
  assert.equal(sent.length,0);
  articles = [];
  await tick(12);
  articles = [2,2,1];
  await tick(17);
  await tick(19);
  await tick(22);
  await tick(24);
  assert.equal(sent.length,1);
  assert.equal(sent[0].body.aps.alert.body,"Notice 2");
  assert.equal(sent[0].body.channel,"academic");
  assert.equal(sent[0].collapse,await digest("academic/"+sent[0].body.url));
  articles = [3,2,1];
  await tick(27);
  await subscribe(db,"paired",registration({deviceToken:device(1),channels:["campus"]}),now+1,secret);
  await tick(29);
  await subscribe(db,"paired",selection(1),now+2,secret);
  await tick(32);
  await tick(34);
  assert.equal(sent.length,1);
});

test("Source recovery cannot flood devices with old or not-yet-published notices", async()=>{
  const start=Date.parse("2026-12-20T03:00:00Z");
  const day=86400000;
  const article=(id,date)=>({title:"notice",date,url:"https://jwc.ahu.edu.cn/2026/1221/c10314a"+id+"/page.htm"});
  await subscribe(db,"device",selection(1),start,secret);
  await publishNotices(db,"academic",[article(1,"2026-12-20")],start);
  await publishNotices(db,"academic",[article(2,"2026-12-21"),article(3,"2026-12-22")],start+2*day);
  await publishNotices(db,"academic",[article(4,"2026-12-23"),article(5,"2026-12-20")],start+2*day+5000);
  assert.equal((await pending(db,start+3*day,10)).length,0);
  await publishNotices(db,"academic",[article(4,"2026-12-23")],start+3*day);
  assert.equal((await pending(db,start+3*day,10)).length,1);
});

test("A cross-post reaches each eligible installation once even when the two dispatches race", async()=>{
  const date = new Date(now + 8 * 3600000).toISOString().slice(0,10);
  const article = n => ({title:"notice",date,url:"https://www.ahu.edu.cn/2026/1221/c15046a"+n+"/page.htm"});
  for (const [id,channels] of [[1,["campus"]],[2,["graduate"]],[3,["graduate","campus"]],[4,["academic"]]]) {
    await subscribe(db,install(id),registration({deviceToken:device(id),channels}),now,secret);
  }
  for (const channel of ["graduate","campus"]) await publishNotices(db,channel,[article(1)],now);
  await Promise.all(["graduate","campus"].map(c=>publishNotices(db,c,[article(2)],now+1)));
  const batch = await pending(db,now+2,10);
  const sent = [];
  await Promise.all(batch.map(job=>dispatch(db,now+3,async row=>{sent.push(row.install);return "sent";},[job])));
  assert.deepEqual(sent.sort(),[install(1),install(2),install(3)]);
  assert.equal((await pending(db,now+300000,10)).length,0);
});

test("Mobile URL aliases and a lost APNs response do not cause a second attempt", async()=>{
  const date = new Date(now + 8 * 3600000).toISOString().slice(0,10);
  const article = suffix => ({title:"notice",date,url:"https://graschool.ahu.edu.cn/2026/1221/c9577a2/"+suffix+".htm"});
  await subscribe(db,"device",registration({deviceToken:device(1),channels:["graduate"]}),now,secret);
  await publishNotices(db,"graduate",[{...article("page"),url:article("page").url.replace("a2/","a1/")}],now);
  await publishNotices(db,"graduate",[article("pagem"),article("page")],now+1);
  let calls=0;
  const lost=async()=>{calls++;throw Error("response lost after acceptance");};
  await dispatch(db,now+2,lost);
  await dispatch(db,now+600000,lost);
  assert.equal(calls,1);
  assert.equal((await db.prepare("SELECT state FROM deliveries").first()).state,"uncertain");
});

test("An interrupted send remains claimed even after the old two-minute lease expires", async()=>{
  const date=new Date(now + 8 * 3600000).toISOString().slice(0,10);
  const article=n=>({date,title:"notice",url:"https://www.ahu.edu.cn/2026/1221/c15046a"+n+"/page.htm"});
  await subscribe(db,"client",registration({deviceToken:device(1),channels:["campus"]}),now,secret);
  await publishNotices(db,"campus",[article(1)],now);
  await publishNotices(db,"campus",[article(2)],now+1);
  const start=Promise.withResolvers();
  const finish=Promise.withResolvers();
  let calls=0;
  const first=dispatch(db,now+2,async()=>{
    calls++;
    start.resolve();
    await finish.promise;
    return "sent";
  });
  await start.promise;
  try {
    await dispatch(db,now+180000,async()=>{calls++;return "sent";});
    assert.equal(calls,1);
  } finally {
    finish.resolve();
    await first;
  }
  assert.equal((await db.prepare("SELECT state FROM deliveries").first()).state,"sent");
});
