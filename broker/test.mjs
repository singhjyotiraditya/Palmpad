// Tests for the name service, with a pretend KV store and a pretend deSEC. Nothing leaves this Mac.
// Run with: node --test broker/test.mjs
import { test } from 'node:test';
import assert from 'node:assert/strict';
import worker, { isPrivate } from './worker.js';

const zone = new Map();            // "subname TYPE" -> records
const desecCalls = [];
let desecBusy = false;
globalThis.fetch = async (url, options = {}) => {
  desecCalls.push({ url: String(url), options });
  assert.equal(options.headers.Authorization, 'Token secret-token');
  if (desecBusy) return new Response('{}', { status: 429, headers: { 'Retry-After': '42' } });
  if (!options.method) return Response.json({ name: 'palmpad.dedyn.io', minimum_ttl: 60 });
  assert.equal(options.method, 'PATCH');
  assert.equal(String(url), 'https://desec.io/api/v1/domains/palmpad.dedyn.io/rrsets/');
  for (const set of JSON.parse(options.body)) {
    assert.equal(set.ttl, 60);
    if (set.records.length) zone.set(`${set.subname} ${set.type}`, set.records); else zone.delete(`${set.subname} ${set.type}`);
  }
  return Response.json([]);
};

const store = new Map();
const env = {
  DOMAIN: 'palmpad.dedyn.io',
  DESEC_TOKEN: 'secret-token',
  NAMES: {
    async get(key, type) { const value = store.get(key); return value == null ? null : type === 'json' ? JSON.parse(value) : value; },
    async put(key, value) { store.set(key, value); },
  },
};

const b64u = bytes => Buffer.from(bytes).toString('base64url');
async function newMac() {
  const pair = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']);
  const ip = `203.0.113.${Math.floor(Math.random() * 250) + 1}`;
  return { pair, ip, key: b64u(await crypto.subtle.exportKey('raw', pair.publicKey)) };
}
async function call(mac, path, fields, { ip = mac.ip, ts = Math.floor(Date.now() / 1000), signer = mac } = {}) {
  const body = JSON.stringify({ ...fields, ts });
  const signature = await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, signer.pair.privateKey, new TextEncoder().encode(body));
  const response = await worker.fetch(new Request(`https://names.test${path}`, {
    method: 'POST', body, headers: { 'X-Palmpad-Signature': b64u(signature), 'CF-Connecting-IP': ip },
  }), env);
  return { status: response.status, retry: response.headers.get('retry-after'), json: await response.json() };
}

test('a Mac registers, and the same key gets the same name back', async () => {
  const mac = await newMac();
  const first = await call(mac, '/v1/register', { key: mac.key });
  assert.equal(first.status, 201);
  assert.match(first.json.name, /^[a-z0-9]{10}$/);
  assert.equal(first.json.host, `${first.json.name}.palmpad.dedyn.io`);
  const again = await call(mac, '/v1/register', { key: mac.key });
  assert.equal(again.status, 200);
  assert.equal(again.json.name, first.json.name);
});

test('registering needs a signature from the key being registered', async () => {
  const mac = await newMac(), other = await newMac();
  assert.equal((await call(mac, '/v1/register', { key: mac.key }, { signer: other })).status, 401);
  assert.equal((await call(mac, '/v1/register', { key: 'abc' })).status, 400);
});

test('old requests are refused', async () => {
  const mac = await newMac();
  const old = await call(mac, '/v1/register', { key: mac.key }, { ts: Math.floor(Date.now() / 1000) - 600 });
  assert.equal(old.status, 401);
  const missing = await call(mac, '/v1/register', { key: mac.key }, { ts: 'now' });
  assert.equal(missing.status, 401);
});

test('a name points only at a private address', async () => {
  const mac = await newMac();
  const { name } = (await call(mac, '/v1/register', { key: mac.key })).json;
  for (const ip of ['8.8.8.8', '172.32.0.1', '192.169.1.1', '10.0.0.256', '010.0.0.1', '::1', '']) {
    assert.equal((await call(mac, '/v1/address', { name, ip })).status, 400, ip);
  }
  assert.equal((await call(mac, '/v1/address', { name, ip: '192.168.1.20' })).status, 200);
  assert.deepEqual(zone.get(`${name} A`), ['192.168.1.20']);
});

test('only the Mac that registered a name can change it', async () => {
  const mac = await newMac(), thief = await newMac();
  const { name } = (await call(mac, '/v1/register', { key: mac.key })).json;
  await call(thief, '/v1/register', { key: thief.key });
  assert.equal((await call(thief, '/v1/address', { name, ip: '10.0.0.9' })).status, 401);
  assert.equal((await call(thief, '/v1/challenge', { name, value: 'x'.repeat(43) })).status, 401);
  assert.equal((await call(mac, '/v1/address', { name: 'nosuchname', ip: '10.0.0.9' })).status, 401);
  assert.equal(zone.get(`${name} A`), undefined);
});

test('the Let\'s Encrypt record goes up and comes down', async () => {
  const mac = await newMac();
  const { name } = (await call(mac, '/v1/register', { key: mac.key })).json;
  assert.equal((await call(mac, '/v1/challenge', { name, value: 'too short' })).status, 400);
  assert.equal((await call(mac, '/v1/challenge', { name, value: '"; injected'.padEnd(43, 'x') })).status, 400);
  const value = 'A'.repeat(20) + '-_' + 'b'.repeat(21);
  assert.equal((await call(mac, '/v1/challenge', { name, value })).status, 200);
  assert.deepEqual(zone.get(`_acme-challenge.${name} TXT`), [`"${value}"`]);
  assert.equal((await call(mac, '/v1/challenge/clear', { name })).status, 200);
  assert.equal(zone.get(`_acme-challenge.${name} TXT`), undefined);
});

test('one IP address can make only a few names a day', async () => {
  const results = [];
  for (let i = 0; i < 7; i++) { const mac = await newMac(); results.push((await call(mac, '/v1/register', { key: mac.key }, { ip: '198.51.100.7' })).status); }
  assert.deepEqual(results, [201, 201, 201, 201, 201, 429, 429]);
});

test('one name can make only so many changes a day', async () => {
  const mac = await newMac();
  const { name } = (await call(mac, '/v1/register', { key: mac.key })).json;
  const statuses = [];
  for (let i = 0; i < 32; i++) statuses.push((await call(mac, '/v1/address', { name, ip: `10.0.0.${i + 1}` })).status);
  assert.equal(statuses.filter(s => s === 200).length, 30);
  assert.deepEqual(statuses.slice(30), [429, 429]);
});

test('a busy deSEC asks the Mac to come back later', async () => {
  const mac = await newMac();
  const { name } = (await call(mac, '/v1/register', { key: mac.key })).json;
  desecBusy = true;
  const busy = await call(mac, '/v1/address', { name, ip: '10.1.2.3' });
  desecBusy = false;
  assert.equal(busy.status, 503);
  assert.equal(busy.retry, '42');
});

test('other requests', async () => {
  assert.equal((await worker.fetch(new Request('https://names.test/v1/health'), env)).status, 200);
  assert.equal((await worker.fetch(new Request('https://names.test/'), env)).status, 404);
  assert.equal((await worker.fetch(new Request('https://names.test/v1/address', { method: 'POST', body: 'nope' }), env)).status, 400);
  assert.equal((await worker.fetch(new Request('https://names.test/v1/address', { method: 'POST', body: 'x'.repeat(3000) }), env)).status, 413);
  assert.ok(isPrivate('172.16.0.1') && isPrivate('172.31.255.255') && isPrivate('10.255.0.1') && !isPrivate('100.64.0.1'));
});

test('the deSEC token is never in a reply', async () => {
  const mac = await newMac();
  const reply = await call(mac, '/v1/register', { key: mac.key });
  assert.ok(!JSON.stringify(reply.json).includes('secret-token'));
});
