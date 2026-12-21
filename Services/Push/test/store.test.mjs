import { test, before, after, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { generateKeyPairSync, randomBytes } from "node:crypto";
import { Miniflare, convertV4MiniflareOptions } from "miniflare";
import { versionKey } from "../src/apple.mjs";
import { digest, dispatch, expireContent, maintain, pending, publishRelease, publishNotices, registration, subscribe } from "../src/store.mjs";
import { unseal } from "../src/vault.mjs";

const now=Date.now(), secret=randomBytes(32).toString("base64");
const install=id => "install-"+id;
const device=id => id.toString(16).padStart(64,"0");
const selection=(id,build) => registration({
  deviceToken:device(id), channels:build ? ["academic","testflight"] : ["academic"], version:"1.0.0",build
});
const build5={key:versionKey("1.0.0",5),manifest:{version:"1.0.0",build:5,joinCode:"abcd1234"},expiration:now+86400000};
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
    bindings:{ NOTICE_SOURCES:"campus,academic,graduate", ASC_WEBHOOK_SECRET:"test-fixture", PUSH_MODE:"sandbox", APNS_TEAM_ID:"team",APNS_KEY_ID:"key", SANDBOX_TOPIC:"test.alpha",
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
  for (const table of ["deliveries","events","feeds","installs","locks"]) await db.prepare("DELETE FROM "+table).run();
});
after(async () => { await mf?.dispose(); });

test("Worker bundle refuses unsigned events, enforces sandbox allowlist and supports idempotent opt-out",async()=>{
  const url=host+"/v1/subscriptions";
  const request=(n,method="PUT")=>mf.dispatchFetch(url,{method,headers:{Authorization:"Bearer "+"a".repeat(96)},
    body:method==="DELETE"?undefined:JSON.stringify({deviceToken:device(n),channels:["academic"]})});
  assert.equal((await mf.dispatchFetch(host+"/v1/apple",{method:"POST",body:"{}"})).status,401);
  assert.equal((await mf.dispatchFetch(url,{method:"PUT",body:"{}"})).status,401);
  assert.equal((await request(2)).status,403);
  assert.equal((await request(1)).status,204);
  assert.equal((await request(1)).status,204);
  assert.equal((await db.prepare("SELECT COUNT(*) AS n FROM installs").first()).n,1);
  assert.equal((await request(1,"DELETE")).status,204);
  assert.equal((await request(1,"DELETE")).status,204);
  assert.equal((await db.prepare("SELECT COUNT(*) AS n FROM installs").first()).n,0);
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
  const start=Math.floor(now/300000)*300000;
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

test("Tokens at rest are bound to one installation; rotation preserves preferences without writes on unchanged sync",async()=>{
  await subscribe(db,"a",selection(1,4),now,secret);
  const first=await db.prepare("SELECT * FROM installs").first();
  assert.ok(!first.token.includes(device(1)));
  assert.equal(await unseal(secret,"a",first.token),device(1));
  await assert.rejects(unseal(secret,"b",first.token));
  assert.equal(await subscribe(db,"b",selection(1,4),now+1,secret),false);
  await subscribe(db,"a",selection(1,4),now+10000,secret);
  assert.equal((await db.prepare("SELECT updated FROM installs").first()).updated,now);
  await subscribe(db,"a",selection(2,4),now+20000,secret);
  assert.equal(await unseal(secret,"a",(await db.prepare("SELECT token FROM installs").first()).token),device(2));
});

test("Single version source, one delivery per older opt-in, fresh check after queue and revoked build",async()=>{
  for (const id of [1,2,3,4,5,6]) await subscribe(db,install(id),selection(id,id===4?null:id),now,secret);
  await publishRelease(db,build5,now);
  await publishRelease(db,build5,now+10);
  const url=host+"/v1/testflight.json";
  assert.deepEqual(await (await mf.dispatchFetch(url)).json(),build5.manifest);
  const targets=await pending(db,now+20,10);
  assert.equal(targets.length,3);
  await subscribe(db,install(1),null,now+21);
  await subscribe(db,install(2),selection(2,5),now+22,secret);
  let sent=0;
  const send=async row=>{assert.equal(row.install,install(3));sent++;return "sent";};
  await Promise.all([dispatch(db,now+30,send,targets),dispatch(db,now+30,send,targets)]);
  assert.equal(sent,1);
  await publishRelease(db,build5,now+40);
  assert.equal((await pending(db,now+50,10)).length,0);
  await publishRelease(db,null,now+60);
  assert.equal((await mf.dispatchFetch(url)).status,404);
});

test("No history spam on initial sync; temporary errors retry, APNs 410 retires a device",async()=>{
  await subscribe(db,"a",selection(1),now,secret);
  const article=n=>({title:"notice "+n,date:new Date(now).toISOString().slice(0,10),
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

test("Broadcast budget for 1,000 older installs; unchanged checks have bounded cost", async () => {
  await db.prepare("WITH RECURSIVE series(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM series WHERE i<1000) " +
    "INSERT INTO installs(id,token,token_hash,channels,version_key,updated) " +
    "SELECT 'id-'||i, 'fixture', 'hash-'||i, ?,?,? FROM series")
    .bind('["academic","testflight"]',versionKey("1.0.0",4),now).run();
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
  await publishRelease(meter,build5,now);
  const initial = {reads,writes};
  assert.equal((await pending(db,now+10,1500)).length,1000);
  reads=writes=0;
  await publishRelease(meter,build5,now+1);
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
  const hook=await service.fetch(new Request(host+"/v1/apple",{method:"POST",body:"{}"}),
    {ASC_WEBHOOK_SECRET:"test-fixture",WEBHOOK_LIMIT:limited});
  assert.equal(hook.status,429);
});

test("An old availability snapshot cannot redirect a user or authorize a delayed send",async()=>{
  const earlier=now-16*60000;
  await subscribe(db,"a",selection(1,4),earlier,secret);
  await publishRelease(db,build5,earlier);
  const response=await mf.dispatchFetch(host+"/ahutong/testflight.json");
  assert.equal(response.status,404);
  let sent=0;
  await dispatch(db,now,async()=>{sent++;return "sent";});
  assert.equal(sent,0);
  await publishRelease(db, null, now+1);
  assert.equal((await pending(db,now+86400000,10)).length,0);
});

test("Queues carry identifiers only and ignore delayed duplicate batches",async()=>{
  const {default:service}=await import("../src/index.mjs");
  await subscribe(db,"a",selection(1),now,secret);
  const article=n=>({title:"notice",date:new Date(now).toISOString().slice(0,10),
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
  await subscribe(db,"device",selection(1,4),old,secret);
  await publishRelease(db,build5,old);
  assert.ok((await db.prepare("SELECT payload FROM events").first()).payload.includes("testflight"));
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
  assert.equal(await permit({DB:db},"WEBHOOK_LIMIT",source,now),true);
  const row=await db.prepare("SELECT * FROM rate_buckets").first();
  assert.ok(!row.id.includes(source));
  await db.prepare("UPDATE rate_buckets SET hits=60").run();
  assert.equal(await permit({DB:db},"WEBHOOK_LIMIT",source,now),false);
  assert.equal(await permit({DB:db},"WEBHOOK_LIMIT",source,now+60000),true);
  await expireContent(db,now+120000);
  assert.equal(await db.prepare("SELECT * FROM rate_buckets").first(),null);
});

test("Alpha follows the public TestFlight release without copying the production API key",async()=>{
  const {refreshTestFlight}=await import("../src/index.mjs");
  const env={DB:db,PUSH_MODE:"sandbox",TF_MANIFEST:"https://push.example/v1/testflight.json"};
  await subscribe(db,"alpha",selection(2,4),now,secret);
  await refreshTestFlight(env,now,async()=>Response.json(build5.manifest));
  assert.equal((await pending(db,now+1,5)).length,1);
  await refreshTestFlight(env,now+2,async()=>new Response(null,{status:404}));
  assert.equal((await pending(db,now+3,5)).length,0);
});
