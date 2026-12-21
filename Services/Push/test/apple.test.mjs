import { test } from "node:test";
import assert from "node:assert/strict";
import { generateKeyPairSync } from "node:crypto";
import { jwtVerify } from "jose";
import { sendAPNs } from "../src/apple.mjs";
import { articleURL } from "../src/index.mjs";
import { registration } from "../src/store.mjs";

const now = Date.now();
const { publicKey, privateKey } = generateKeyPairSync("ec", { namedCurve: "P-256" });
const pem = privateKey.export({ type: "pkcs8", format: "pem" });

test("Legacy update choices cannot register for version alerts", () => {
  const deviceToken = "a".repeat(64);
  assert.deepEqual(registration({deviceToken,channels:["testflight","academic"],version:"1",build:5}),
    {token:deviceToken,channels:'["academic"]'});
  assert.equal(registration({deviceToken,channels:["other"]}),null);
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
  const row={token:"a".repeat(64),event:"campus-event",expires:now+60000,payload:"{}"};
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
