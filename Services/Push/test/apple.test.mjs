import { test } from "node:test";
import assert from "node:assert/strict";
import { createHmac, generateKeyPairSync } from "node:crypto";
import { jwtVerify } from "jose";
import { readRelease, selectRelease, versionKey, validWebhook, sendAPNs } from "../src/apple.mjs";
import { articleURL } from "../src/index.mjs";
import { registration } from "../src/store.mjs";

const now = Date.now();
const { publicKey, privateKey } = generateKeyPairSync("ec", { namedCurve: "P-256" });
const pem = privateKey.export({ type: "pkcs8", format: "pem" });
const group = {
  data: { id: "abcd-0123", type:"betaGroups", attributes: {
    isInternalGroup: false, publicLinkEnabled: true, publicLink: "https://testflight.apple.com/join/abcd1234"
  }, relationships:{app:{data:{id:"42"}}} },
  included:[{type:"apps",id:"42",attributes:{bundleId:"org.openahu.ahutong"}}]
};
function builds(state = "IN_BETA_TESTING") {
  return {
    data: [{type:"builds",id:"55",attributes:{processingState:"VALID",expired:false,
      expirationDate:new Date(now+86400000).toISOString(),version:"5"},
      relationships:{preReleaseVersion:{data:{id:"p"}},buildBetaDetail:{data:{id:"d"}}}}],
    included:[
      {type:"preReleaseVersions",id:"p",attributes:{platform:"IOS",version:"1.0.0"}},
      {type:"buildBetaDetails",id:"d",attributes:{externalBuildState:state}}
    ]
  };
}

test("Only available external builds can produce a public manifest", () => {
  for (const state of ["PROCESSING","WAITING_FOR_BETA_REVIEW","IN_BETA_REVIEW","BETA_APPROVED","READY_FOR_BETA_TESTING","EXPIRED"]) {
    assert.equal(selectRelease(group, builds(state), now), null);
  }
  const bad = structuredClone(group);
  bad.data.attributes.publicLinkEnabled = false;
  assert.equal(selectRelease(bad, builds(), now), null);
  bad.data.attributes.publicLinkEnabled = true;
  bad.data.attributes.publicLink = "https://testflight.apple.com.example.org/join/abcd1234";
  assert.equal(selectRelease(bad, builds(), now), null);
  bad.included[0].attributes.bundleId = "com.example.other";
  assert.throws(() => selectRelease(bad, builds(), now));
  assert.equal(selectRelease(group, builds(), now+86400001), null);
  const test = builds();
  test.data[0].attributes.expired = true;
  assert.equal(selectRelease(group, test, now), null);
  assert.deepEqual(selectRelease(group, builds(), now).manifest, {version:"1.0.0",build:5,joinCode:"abcd1234"});
});

test("ASC reads the configured public group and filters by app, platform and membership", async () => {
  const urls = [];
  const env = { ASC_PRIVATE_KEY:pem, ASC_KEY_ID:"test", ASC_ISSUER_ID:"test-issuer", ASC_GROUP_ID:group.data.id };
  const release = await readRelease(env, now, async (url, options) => {
    urls.push(new URL(url));
    const {payload} = await jwtVerify(options.headers.Authorization.slice(7), publicKey, {audience:"appstoreconnect-v1"});
    assert.equal(payload.iss, env.ASC_ISSUER_ID);
    return Response.json(urls.length === 1 ? group : builds());
  });
  assert.equal(release.manifest.build,5);
  assert.equal(urls.length,2);
  assert.equal(urls[1].searchParams.get("filter[betaGroups]"),group.data.id);
  assert.equal(urls[1].searchParams.get("filter[app]"),"42");
  assert.equal(urls[1].searchParams.get("filter[preReleaseVersion.platform]"),"IOS");
});

test("Webhook signing uses the exact bytes Apple posted", async () => {
  const bytes = Buffer.from('{"data": {"id":"demo"}}');
  const header = "hmacsha256=" + createHmac("sha256","test-only").update(bytes).digest("hex");
  assert.equal(await validWebhook(bytes,header,"test-only"),true);
  assert.equal(await validWebhook(Buffer.from("{}"),header,"test-only"),false);
  assert.equal(await validWebhook(bytes,null,"test-only"),false);
});

test("Version ordering matches Swift including release resets", () => {
  assert.ok(versionKey("1.10",1)>versionKey("1.9.9",999));
  assert.equal(versionKey("1",1), versionKey("1.0.0",1));
  assert.ok(versionKey("1",10)>versionKey("1",9));
  for (const v of ["","1..0","1.-1","a", "1234567890"]) assert.equal(versionKey(v,1),null);
  assert.equal(registration({deviceToken:"a".repeat(64),channels:["testflight"]}),null);
  assert.equal(registration({deviceToken:"a".repeat(64),channels:["other"]}),null);
});

test("School articles use known hosts and section paths only", () => {
  const path="/2026/0908/c10314a42/page.htm";
  assert.equal(articleURL("academic",path),"https://jwc.ahu.edu.cn"+path);
  for (const href of ["https://other.example"+path, "//jwc.ahu.edu.cn.example"+path, path+"?link=a", "javascript:void(0)"]) {
    assert.equal(articleURL("academic",href),null);
  }
  assert.equal(articleURL("graduate",path),null);
});

test("APNs uses the correct environment, topic, authorization, collapse ID and failure policy", async () => {
  const row={token:"a".repeat(64),event:"testflight-key",expires:now+60000,payload:"{}"};
  const env={PUSH_MODE:"production",APNS_TEAM_ID:"team",APNS_KEY_ID:"key",APNS_PRIVATE_KEY:pem};
  for (const [status, expected] of [[200,"sent"],[410,"invalid"],[403,"retry"],[429,"retry"],[503,"retry"],[307,"rejected"],[400,"rejected"]]) {
    const result = await sendAPNs(env,row,now,async(url,o) => {
      assert.ok(url.startsWith("https://api.push.apple.com/3/device/"));
      assert.equal(o.headers["apns-topic"],"org.openahu.ahutong");
      assert.equal(o.redirect,"manual");
      assert.equal(o.headers["apns-collapse-id"],row.event);
      const {payload} = await jwtVerify(o.headers.authorization.slice(7), publicKey);
      assert.equal(payload.iss, "team");
      return Response.json({reason:"test"},{status});
    });
    assert.equal(result,expected);
  }
  const stages=[];
  for (const reason of ["InvalidProviderToken",row.token]) {
    await sendAPNs(env,row,now,async()=>Response.json({reason},{status:403}),value=>stages.push(value));
  }
  assert.deepEqual(stages,["sign","transport","HTTP 403 InvalidProviderToken","sign","transport","HTTP 403"]);
  await assert.rejects(sendAPNs({...env,PUSH_MODE:"off"},row,now));
  const testEnv = {...env, PUSH_MODE:"sandbox", SANDBOX_TOPIC:"org.openahu.ahutong"};
  await assert.rejects(sendAPNs(testEnv,row,now,async()=>Response.json({})), /invalid topic/);
  await sendAPNs({...testEnv,SANDBOX_TOPIC:"example.ios.alpha"},row,now,async(url,options)=>{
    assert.equal(new URL(url).hostname,"api.sandbox.push.apple.com");
    assert.equal(options.headers["apns-topic"],"example.ios.alpha");
    assert.equal(options.redirect,"manual");
    return Response.json({});
  });
});
