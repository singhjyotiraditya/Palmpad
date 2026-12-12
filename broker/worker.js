// Palmpad's name service, a Cloudflare Worker.
//
// It gives each Mac a random name under DOMAIN (for example k7x2m9qa4d.palmpad.dedyn.io) that
// points at the Mac's address on its own network, and lets that Mac, and only that Mac, put up the
// record Let's Encrypt checks before it gives the Mac a certificate. The certificate's key is made
// on the Mac and never comes here.
//
// The deSEC token stays here, never in the app. Each Mac signs its requests with its own key,
// which it sends once when it registers. Names only ever point at private addresses (10/8,
// 172.16/12, 192.168/16), so they cannot be used to host public websites.
//
// Settings: DOMAIN (a var), DESEC_TOKEN (a secret), NAMES (a KV namespace). See README.md.

const SKEW = 300;               // seconds a signed request stays valid
const REGISTER_PER_IP = 5;      // new names per IP address per day
const CHANGES_PER_NAME = 30;    // DNS changes per name per day (deSEC allows 300 a day for the domain)
const NAME = /^[a-z0-9]{10}$/;
const ALPHABET = 'abcdefghijkmnpqrstuvwxyz23456789';  // 32 characters: no l, o, 0 or 1

export default {
  async fetch(request, env) {
    try {
      return await handle(request, env);
    } catch (error) {
      if (error instanceof Refusal) return error.response;
      console.error(error && error.stack || error);
      return reply({ error: 'Something went wrong' }, 500);
    }
  },
};

async function handle(request, env) {
  const url = new URL(request.url);
  if (request.method === 'GET' && url.pathname === '/v1/health') return reply({ ok: true, domain: env.DOMAIN });
  if (request.method !== 'POST') throw new Refusal(404, 'Not found');

  const body = new Uint8Array(await request.arrayBuffer());
  if (body.length > 2048) throw new Refusal(413, 'Too large');
  let fields;
  try { fields = JSON.parse(new TextDecoder().decode(body)); } catch { throw new Refusal(400, 'Not JSON'); }
  if (!fields || typeof fields !== 'object') throw new Refusal(400, 'Not an object');
  if (!(Math.abs(Date.now() / 1000 - fields.ts) <= SKEW)) throw new Refusal(401, 'The request is too old, or the Mac clock is off');
  const signature = decode(request.headers.get('x-palmpad-signature') || '');

  switch (url.pathname) {
    case '/v1/register':
      return register(request, env, fields, body, signature);
    case '/v1/address': {
      const name = await owner(env, fields, body, signature);
      if (!isPrivate(fields.ip)) throw new Refusal(400, 'Only addresses on your own network are allowed');
      await change(env, [{ subname: name, type: 'A', records: [fields.ip] }]);
      return reply({ ok: true });
    }
    case '/v1/challenge': {
      const name = await owner(env, fields, body, signature);
      if (!/^[A-Za-z0-9_-]{43}$/.test(fields.value || '')) throw new Refusal(400, 'Bad value');
      await change(env, [{ subname: `_acme-challenge.${name}`, type: 'TXT', records: [`"${fields.value}"`] }]);
      return reply({ ok: true });
    }
    case '/v1/challenge/clear': {
      const name = await owner(env, fields, body, signature);
      await change(env, [{ subname: `_acme-challenge.${name}`, type: 'TXT', records: [] }]);
      return reply({ ok: true });
    }
    default:
      throw new Refusal(404, 'Not found');
  }
}

/// A new Mac sends its public key, signing with it to show it holds the private one.
/// The same key always gets the same name back.
async function register(request, env, fields, body, signature) {
  const key = decode(fields.key || '');
  if (key.length !== 65 || key[0] !== 4) throw new Refusal(400, 'Bad key');
  if (!(await verify(key, signature, body))) throw new Refusal(401, 'Bad signature');
  const id = hex(await crypto.subtle.digest('SHA-256', key)).slice(0, 40);
  const existing = await env.NAMES.get(`key:${id}`);
  if (existing) return reply(named(env, existing));

  await limit(env, `register:${request.headers.get('cf-connecting-ip') || 'unknown'}`, REGISTER_PER_IP);
  let name;
  do { name = randomName(); } while (await env.NAMES.get(`name:${name}`));
  await env.NAMES.put(`name:${name}`, JSON.stringify({ key: fields.key, created: new Date().toISOString() }));
  await env.NAMES.put(`key:${id}`, name);
  return reply(named(env, name), 201);
}

/// The name a request is for, once its signature matches the key that registered that name.
async function owner(env, fields, body, signature) {
  if (!NAME.test(fields.name || '')) throw new Refusal(400, 'Bad name');
  const record = await env.NAMES.get(`name:${fields.name}`, 'json');
  if (!record || !(await verify(decode(record.key), signature, body))) throw new Refusal(401, 'Bad signature');
  await limit(env, `changes:${fields.name}`, CHANGES_PER_NAME);
  return fields.name;
}

/// Changes records through deSEC's API, all in one request.
let minimumTTL = 0;
async function change(env, rrsets) {
  const base = `https://desec.io/api/v1/domains/${env.DOMAIN}/`;
  const headers = { Authorization: `Token ${env.DESEC_TOKEN}`, 'Content-Type': 'application/json' };
  if (!minimumTTL) {
    const domain = await fetch(base, { headers });
    if (!domain.ok) await refused(domain);
    minimumTTL = (await domain.json()).minimum_ttl || 3600;
  }
  const response = await fetch(`${base}rrsets/`, {
    method: 'PATCH',
    headers,
    body: JSON.stringify(rrsets.map(set => ({ ttl: minimumTTL, ...set }))),
  });
  if (!response.ok) await refused(response);
}

async function refused(response) {
  if (response.status === 429) {
    throw new Refusal(503, 'The DNS service is busy, try again later', Number(response.headers.get('retry-after')) || 60);
  }
  console.error('deSEC', response.status, await response.text());
  throw new Refusal(502, 'The DNS service refused the change');
}

/// A rough daily count. KV is only eventually consistent, so this is a brake, not an exact limit.
async function limit(env, what, max) {
  const key = `count:${what}:${new Date().toISOString().slice(0, 10)}`;
  const count = Number(await env.NAMES.get(key)) || 0;
  if (count >= max) throw new Refusal(429, 'Too many requests today', 3600);
  await env.NAMES.put(key, String(count + 1), { expirationTtl: 2 * 86400 });
}

export function isPrivate(ip) {
  const parts = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(ip || '');
  if (!parts || parts.slice(1).some(part => part.length > 1 && part[0] === '0')) return false;
  const [a, b, c, d] = parts.slice(1).map(Number);
  if ([a, b, c, d].some(part => part > 255)) return false;
  return a === 10 || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168);
}

async function verify(rawKey, signature, body) {
  if (signature.length !== 64) return false;
  try {
    const key = await crypto.subtle.importKey('raw', rawKey, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['verify']);
    return await crypto.subtle.verify({ name: 'ECDSA', hash: 'SHA-256' }, key, signature, body);
  } catch {
    return false;
  }
}

function named(env, name) {
  return { name, host: `${name}.${env.DOMAIN}` };
}

function randomName() {
  return [...crypto.getRandomValues(new Uint8Array(10))].map(byte => ALPHABET[byte % 32]).join('');
}

function decode(text) {
  try {
    const base64 = text.replace(/-/g, '+').replace(/_/g, '/').padEnd(Math.ceil(text.length / 4) * 4, '=');
    return Uint8Array.from(atob(base64), char => char.charCodeAt(0));
  } catch {
    return new Uint8Array();
  }
}

function hex(buffer) {
  return [...new Uint8Array(buffer)].map(byte => byte.toString(16).padStart(2, '0')).join('');
}

class Refusal extends Error {
  constructor(status, message, retryAfter) {
    super(message);
    this.response = reply({ error: message }, status, retryAfter);
  }
}

function reply(data, status = 200, retryAfter) {
  const headers = { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' };
  if (retryAfter) headers['Retry-After'] = String(retryAfter);
  return new Response(JSON.stringify(data), { status, headers });
}
