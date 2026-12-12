# Palmpad's name service

A small Cloudflare Worker that lets the air mouse work with no setup on the iPhone.

iPhones only share motion with secure (HTTPS) pages, and a secure page needs a certificate the
iPhone trusts. Let's Encrypt gives those out for free, but only for real domain names. So each Mac
gets a random name like `k7x2m9qa4d.palmpad.examleet.com` that points at its address on its own
network, and gets its own Let's Encrypt certificate for that name.

This worker sits between the Macs and deSEC, the free DNS service that holds the names. It keeps
the deSEC login, so the login never ships inside the app, and it lets each Mac change only its own
name:

- **Register.** A new Mac sends its public key and gets a random name back.
- **Address.** The Mac points its name at its address. Only private addresses (10.x, 172.16–31.x,
  192.168.x) are accepted, so the names can't be used for public websites.
- **Challenge.** The Mac puts up, and then takes down, the TXT record Let's Encrypt checks before it
  issues a certificate.

Every request is signed with the Mac's own key. The certificate's private key is made on the Mac
and never leaves it. When anything fails, Palmpad keeps using its own certificate and the profile
setup, as before.

## What the service sees

Each Mac's random name, its private address (like 192.168.1.20) and the public IP address its
requests come from. Nothing you do with Palmpad goes through it: the phone still talks straight to
the Mac.

Every Let's Encrypt certificate is listed in public certificate logs, so anyone can see the random
names and roughly how many Macs use Palmpad. Making the Let's Encrypt account accepts the
[Let's Encrypt Subscriber Agreement](https://letsencrypt.org/repository/), as every ACME client does.

## Limits

- **Let's Encrypt:** 50 new certificates a week for the whole domain. Renewals don't count.
  When the limit is reached, a new Mac uses the profile setup and tries again later.
- **deSEC:** 300 record changes a day for the domain. A new Mac uses about 3 and a renewal about 2.
  The worker also limits each name to 30 changes a day, and each IP address to 5 new names a day.
- **Cloudflare (free plan):** 100,000 requests a day and 1,000 storage writes a day. A new Mac
  needs 2 writes, plus one for each change it makes that day.

## Setting it up

You need a deSEC account, a Cloudflare account and Node.js.

1. **deSEC.** Sign up at [desec.io](https://desec.io). Read the terms of use first; if unsure
   whether one account may serve an app's users, ask their support. Then:
   - Add a managed zone, such as `palmpad.examleet.com`. In the parent zone, delegate it to
     `ns1.desec.io` and `ns2.desec.org`. Check that a public resolver returns its SOA record.
   - Create a token with a default deny policy and write access to `A` and `TXT` records in
     this zone. See [deSEC's token policies](https://desec.readthedocs.io/en/latest/auth/tokens.html#token-scoping-policies).
2. **Cloudflare.** Sign up at [cloudflare.com](https://cloudflare.com), then in this folder:

   ```bash
   npx wrangler login
   ```

   ```bash
   npx wrangler kv namespace create NAMES
   ```

   Put the namespace ID and the deSEC zone name (`DOMAIN`) into `wrangler.toml`.

   ```bash
   npx wrangler secret put DESEC_TOKEN
   ```

   ```bash
   npx wrangler deploy
   ```

   It prints the worker's address, like `https://palmpad-names.<you>.workers.dev`.
3. **Check it.** `curl https://palmpad-names.<you>.workers.dev/v1/health` should answer
   `{"ok":true,...}`.
4. **Try it with Let's Encrypt's test server first.** Its certificates aren't trusted by iPhones,
   so the page won't move to them; this only checks that a Mac gets a name and a certificate.

   ```bash
   defaults write local.phoneremote nameService https://palmpad-names.<you>.workers.dev
   ```

   ```bash
   defaults write local.phoneremote acmeDirectory https://acme-staging-v02.api.letsencrypt.org/directory
   ```

   Quit and open Palmpad, wait a minute, then read
   `~/Library/Application Support/Palmpad/Name/state.json`. It should show a `host` and a
   `renewAfter`, and no `problem`. To switch to the real Let's Encrypt, run
   `defaults delete local.phoneremote acmeDirectory`, delete `certificate.pem` and
   `certificate.key` from that folder, and open Palmpad again.
5. **Turn it on for everyone.** Put the worker's address in `PublicName.service` in
   `Sources/PublicName.swift`, then build and release as usual.

## Tests

```bash
node --test broker/test.mjs
```

The tests use a pretend KV store and a pretend deSEC, so nothing leaves the Mac.
