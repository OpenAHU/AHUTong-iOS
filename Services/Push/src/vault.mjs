// Only ciphertext is persisted. The bearer credential is hashed independently of the device token.
const encode = value => new TextEncoder().encode(value);
const decode = value => Uint8Array.from(atob(value), c => c.charCodeAt(0));
const base64 = value => btoa(String.fromCharCode(...new Uint8Array(value)));

async function key(secret) {
  const raw = decode(secret);
  if (raw.length !== 32) throw new Error("invalid token encryption key");
  return crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["encrypt","decrypt"]);
}

export async function seal(secret, id, token) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const encrypted = await crypto.subtle.encrypt(
    { name: "AES-GCM", iv, additionalData: encode(id) }, await key(secret), encode(token)
  );
  return base64(iv) + "." + base64(encrypted);
}

export async function unseal(secret, id, value) {
  const [iv, encrypted] = value.split(".");
  const data = await crypto.subtle.decrypt(
    { name: "AES-GCM", iv: decode(iv), additionalData: encode(id) }, await key(secret), decode(encrypted)
  );
  return new TextDecoder().decode(data);
}
