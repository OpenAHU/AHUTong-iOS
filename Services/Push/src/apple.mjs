import { importPKCS8, SignJWT } from "jose";

const ascOrigin = "https://api.appstoreconnect.apple.com";
const topic = "org.openahu.ahutong";
const encoder = new TextEncoder();

export function versionKey(version, build) {
  if (typeof version !== "string" || !/^\d{1,9}(\.\d{1,9}){0,2}$/.test(version) ||
      !Number.isSafeInteger(build) || build < 1 || build > 999999999) return null;
  const parts = version.split(".");
  while (parts.length < 3) parts.push("0");
  return [...parts, String(build)].map(s => s.padStart(9, "0")).join(".");
}

export async function validWebhook(bytes, signature, secret) {
  if (!secret || !/^hmacsha256=[a-f0-9]{64}$/i.test(signature || "")) return false;
  const key = await crypto.subtle.importKey("raw", encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" }, false, ["verify"]);
  const digest = Uint8Array.from(signature.split("=")[1].match(/../g), hex => parseInt(hex, 16));
  return crypto.subtle.verify("HMAC", key, digest, bytes);
}

// Never accept an invitation, state or version from the webhook body.
export function selectRelease(group, builds, now) {
  const app = group.included?.find(x => x.type === "apps" && x.id === group.data.relationships?.app?.data?.id);
  if (app?.attributes?.bundleId !== topic || group.data.type !== "betaGroups") throw new Error("wrong app");
  const attrs = group.data.attributes;
  const joinCode = /^https:\/\/testflight\.apple\.com\/join\/([A-Za-z0-9]{8})\/?$/.exec(attrs.publicLink)?.[1];
  if (attrs.isInternalGroup !== false || attrs.publicLinkEnabled !== true || !joinCode) return null;
  const included = new Map((builds.included || []).map(i => [i.type + "/" + i.id, i.attributes]));
  let latest = null;
  for (const build of builds.data) {
    const a = build.attributes;
    const related = name => build.relationships?.[name]?.data?.id;
    const pre = included.get("preReleaseVersions/" + related("preReleaseVersion"));
    const detail = included.get("buildBetaDetails/" + related("buildBetaDetail"));
    const expiration = Date.parse(a.expirationDate);
    if (build.type !== "builds" || pre?.platform !== "IOS" || a.processingState !== "VALID" ||
        a.expired !== false || !(expiration > now) || detail?.externalBuildState !== "IN_BETA_TESTING" ||
        !/^\d{1,9}$/.test(a.version)) continue;
    const key = versionKey(pre.version, Number(a.version));
    if (key && (!latest || key > latest.key)) {
      latest = { key, expiration, manifest: { version: pre.version, build: Number(a.version), joinCode } };
    }
  }
  return latest;
}

export async function readRelease(env, now, request = fetch) {
  if (!/^[\da-f-]{8,64}$/i.test(env.ASC_GROUP_ID || "")) throw new Error("missing group");
  const iat = Math.floor(now / 1000);
  const key = await importPKCS8(env.ASC_PRIVATE_KEY, "ES256");
  const token = await new SignJWT({}).setProtectedHeader({ alg: "ES256", kid: env.ASC_KEY_ID, typ: "JWT" })
    .setIssuer(env.ASC_ISSUER_ID).setAudience("appstoreconnect-v1").setIssuedAt(iat).setExpirationTime(iat + 300).sign(key);
  const get = async path => {
    const result = await request(ascOrigin + path, {
      headers: { Authorization: "Bearer " + token }, redirect: "manual", signal: AbortSignal.timeout(10000)
    });
    if (!result.ok) throw new Error("ASC " + result.status);
    return result.json();
  };
  const group = await get("/v1/betaGroups/" + env.ASC_GROUP_ID + "?include=app");
  if (group.data?.id !== env.ASC_GROUP_ID) throw new Error("unexpected group");
  const appID = group.data.relationships?.app?.data?.id;
  if (!appID) throw new Error("missing app");
  const params = new URLSearchParams({
    "filter[app]": appID, "filter[betaGroups]": env.ASC_GROUP_ID, "filter[expired]": "false",
    "filter[processingState]": "VALID", "filter[preReleaseVersion.platform]": "IOS",
    include: "preReleaseVersion,buildBetaDetail", sort: "-uploadedDate", limit: "200"
  });
  const builds = await get("/v1/builds?" + params);
  return selectRelease(group, builds, now);
}

let bearer;
async function providerToken(env, now) {
  const iat = Math.floor(now / 1000);
  if (bearer && bearer.keyID === env.APNS_KEY_ID && bearer.team === env.APNS_TEAM_ID &&
      iat >= bearer.iat && iat - bearer.iat < 2700) return bearer.token;
  const key = await importPKCS8(env.APNS_PRIVATE_KEY, "ES256");
  const token = await new SignJWT({}).setProtectedHeader({ alg: "ES256", kid: env.APNS_KEY_ID })
    .setIssuer(env.APNS_TEAM_ID).setIssuedAt(iat).sign(key);
  bearer = { keyID: env.APNS_KEY_ID, team: env.APNS_TEAM_ID, token, iat };
  return token;
}

const allowedReasons = new Set(["BadDeviceToken","DeviceTokenNotForTopic","ExpiredProviderToken","InvalidProviderToken",
  "MissingProviderToken","Forbidden","TopicDisallowed","BadTopic","BadPriority","InvalidPushType","TooManyProviderTokenUpdates",
  "TooManyRequests","Unregistered","PayloadTooLarge","ServiceUnavailable","InternalServerError","BadCertificateEnvironment"]);

export async function sendAPNs(env, row, now, request = fetch, report = () => {}) {
  if (env.PUSH_MODE !== "production" && env.PUSH_MODE !== "sandbox") throw new Error("push disabled");
  if (!/^[a-f0-9]{32,512}$/.test(row.token)) throw new Error("invalid device");
  const production = env.PUSH_MODE === "production";
  const host = production ? "api.push.apple.com" : "api.sandbox.push.apple.com";
  const app = production ? topic : env.SANDBOX_TOPIC;
  if (!app || !/^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$/.test(app) || (!production && app === topic)) throw new Error("invalid topic");
  report("sign");
  const provider = await providerToken(env, now);
  report("transport");
  const response = await request("https://" + host + "/3/device/" + row.token, {
    method: "POST", signal: AbortSignal.timeout(8000), redirect: "manual",
    headers: {
      authorization: "bearer " + provider, "apns-topic": app,
      "apns-push-type": "alert", "apns-priority": "10", "apns-collapse-id": row.event,
      "apns-expiration": String(Math.floor(row.expires / 1000)), "content-type": "application/json"
    },
    body: row.payload
  });
  const reason = response.ok ? null : (await response.json().catch(() => ({}))).reason;
  report("HTTP " + response.status + (allowedReasons.has(reason) ? " " + reason : ""));
  if (response.status === 200) return "sent";
  if (response.status === 410 || (response.status === 400 && reason === "BadDeviceToken")) return "invalid";
  if (response.status === 403 || response.status === 429 || response.status >= 500) return "retry";
  return "rejected";
}
