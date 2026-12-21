import { importPKCS8, SignJWT } from "jose";

const topic = "org.openahu.ahutong";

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
