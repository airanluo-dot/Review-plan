import assert from 'node:assert/strict';
import { test } from 'node:test';
import { randomUUID } from 'node:crypto';
import { readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { Database } from '../src/db.mjs';
import { configuration, digest, secret } from '../src/core.mjs';
import { fixture, refresh, response } from './support.mjs';

test('PKCE S256, callback allowlist, state and ticket are one-use and bound to a transaction', async t => {
  const f = fixture(t);
  for (const callback of ['other', 'https://other.invalid', 'reviewplan-auth://github/callback']) {
    assert.throws(() => f.auth.start({ callback, clientID: f.env.GITHUB_CLIENT_ID, challenge: secret() }));
  }
  assert.throws(() => f.auth.start({ callback: 'reviewplan-mac', clientID: 'another', challenge: secret() }));
  assert.throws(() => f.auth.start({ callback: 'reviewplan-mac', clientID: f.env.GITHUB_CLIENT_ID,
    challenge: secret(), redirect_uri: 'https://other.invalid' }));
  const first = f.start();
  const second = f.start();
  assert.notEqual(first.state, second.state);
  const url = new URL(first.authorizationURL);
  assert.equal(url.origin + url.pathname, 'https://github.com/login/oauth/authorize');
  assert.equal(url.searchParams.get('state'), first.state);
  assert.equal(url.searchParams.get('code_challenge_method'), 'S256');
  assert.equal(url.searchParams.get('code_challenge'), digest(first.verifier));
  assert.equal(url.searchParams.get('scope'), 'offline_access');
  assert.equal(url.searchParams.get('prompt'), 'select_account');
  assert.ok(!url.href.includes(first.verifier));
  assert.throws(() => f.callback({ state: secret() }), /invalid-transaction/);
  const code = secret();
  const request = f.callback(first, code);
  assert.throws(() => f.callback(first), /invalid-transaction/);
  assert.throws(() => f.callback(second, code), /invalid-transaction/);
  const another = f.callback(second);
  for (const field of ['transactionID', 'ticket', 'verifier']) {
    await assert.rejects(f.auth.redeem({ ...request, [field]: another[field] }), /invalid-ticket/);
  }
  assert.equal(f.github.exchanges, 0);
  const approved = await f.auth.redeem({ ...request, transactionID: request.transactionID.toUpperCase() });
  assert.equal(approved.userID, 740);
  assert.equal(approved.expiresAt, f.now + 500);
  assert.equal(approved.refreshExpiresAt, f.now + 123456);
  await assert.rejects(f.auth.redeem(request), /invalid-ticket/);
  assert.equal(f.github.exchanges, 1);
});

test('cancellation, expired state, duplicate state, declined authorization and expired ticket never issue credentials', async t => {
  const f = fixture(t);
  const flow = f.start();
  f.auth.cancel({ transactionID: flow.transactionID, verifier: flow.verifier });
  assert.throws(() => f.callback(flow), /invalid-transaction/);
  const expired = f.start();
  const captured = f.callback(f.start());
  f.now += 601;
  assert.throws(() => f.callback(expired), /invalid-transaction/);
  await assert.rejects(f.auth.redeem(captured), /invalid-ticket/);
  const denied = f.start();
  const query = new URLSearchParams({ state: denied.state, error: 'access_denied' });
  query.append('state', denied.state);
  assert.throws(() => f.auth.callback(query), /invalid-transaction/);
  query.set('state', denied.state);
  const callback = new URL(f.auth.callback(query));
  assert.equal(callback.href.split('?')[0], 'reviewplan-auth://github/callback');
  assert.deepEqual([...callback.searchParams.keys()], ['transactionID', 'ticket']);
  await assert.rejects(f.auth.redeem({ ...Object.fromEntries(callback.searchParams), verifier: denied.verifier }),
    /authorization-denied/);
  assert.equal(f.github.exchanges, 0);
  assert.equal(f.db.get('SELECT count(*) n FROM sessions').n, 0);
});

test('reject missing refresh data, OAuth errors, redirects and malformed user identities', async t => {
  const f = fixture(t);
  f.github.onGrant = grant => response({ ...grant, refresh_token: undefined });
  await assert.rejects(f.login(), /reauthorization-required/);
  f.github.onGrant = () => response({ error: 'bad_verification_code' });
  await assert.rejects(f.login(), /reauthorization-required/);
  f.github.onGrant = () => response({}, 302, { location: 'https://untrusted.invalid' });
  await assert.rejects(f.login(), /github-unavailable/);
  f.github.onGrant = null;
  f.github.onRead = () => response({ id: '740', login: 'fixture-user' });
  await assert.rejects(f.login(), /scope-denied/);
  assert.equal(f.db.get('SELECT count(*) n FROM sessions').n, 0);
});

test('refresh single-flight, crash after commit, idempotent recovery and post-persistence ack', async t => {
  const f = fixture(t);
  const bundle = await f.login();
  const operation = refresh(bundle);
  const gate = Promise.withResolvers();
  f.github.onGrant = async grant => { await gate.promise; return response(grant); };
  const first = f.auth.refresh(bundle.session, operation);
  await assert.rejects(f.auth.refresh(bundle.session, operation), /refresh-in-progress/);
  await assert.rejects(f.auth.refresh(bundle.session, refresh(bundle)), /refresh-in-progress/);
  gate.resolve();
  const rotated = await first;
  assert.equal(rotated.generation, 1);
  assert.notEqual(rotated.accessToken, bundle.accessToken);
  assert.notEqual(rotated.refreshToken, bundle.refreshToken);
  assert.equal(rotated.session, bundle.session);
  f.restart(); // The HTTP response was never delivered to the client.
  assert.deepEqual(await f.auth.refresh(bundle.session, operation), rotated);
  const wrong = { ...operation, refreshToken: secret() };
  await assert.rejects(f.auth.refresh(bundle.session, wrong), /reauthorization-required/);
  await assert.rejects(f.auth.refresh(bundle.session, refresh(bundle)), /reauthorization-required/);
  const ack = { operationID: operation.operationID, generation: 1 };
  assert.throws(() => f.auth.acknowledge(digest(bundle.session), { ...ack, generation: 0 }), /invalid-operation/);
  assert.throws(() => f.auth.acknowledge(digest(bundle.session), { ...ack, operationID: randomUUID() }), /invalid-operation/);
  f.auth.acknowledge(digest(bundle.session), ack);
  f.auth.acknowledge(digest(bundle.session), ack);
  await assert.rejects(f.auth.refresh(bundle.session, operation), /reauthorization-required/);
  assert.equal(f.github.rotations, 1);
  assert.equal(f.db.get('SELECT response_box FROM rotations').response_box, null);
});

test('independent SQLite connections cannot reserve two grants for a single generation', async t => {
  const f = fixture(t);
  const old = await f.login();
  const second = new Database(configuration(f.env), () => f.now);
  try {
    const other = new f.auth.constructor(second, f.auth.github);
    const operation = refresh(old);
    const first = f.auth.refresh(old.session, operation);
    await assert.rejects(other.refresh(old.session, refresh(old)), /refresh-in-progress/);
    const rotated = await first;
    assert.deepEqual(await other.refresh(old.session, operation), rotated);
    assert.equal(f.github.rotations, 1);
  } finally { second.close(); }
});

test('unknown provider outcome, changed identity, and crash with an outstanding reservation require login', async t => {
  const f = fixture(t);
  for (const stage of ['lost', 'changed']) {
    const old = await f.login();
    const op = refresh(old);
    if (stage === 'lost') f.github.onGrant = () => { throw new TypeError('network'); };
    else f.github.onRead = () => response({ id: 1, login: 'someone' });
    await assert.rejects(f.auth.refresh(old.session, op), /reauthorization-required/);
    f.github.onGrant = null;
    f.github.onRead = null;
    await assert.rejects(f.auth.refresh(old.session, op), /reauthorization-required/);
  }
  const old = await f.login();
  const op = refresh(old);
  f.db.run(`INSERT INTO rotations(sid,generation,operation,old_hash,phase,deadline)
    VALUES(?,0,?,?,'working',?)`, digest(old.session), op.operationID, digest(old.refreshToken), f.now + 45);
  f.restart();
  await assert.rejects(f.auth.refresh(old.session, op), /refresh-in-progress/);
  f.now += 46;
  f.restart();
  await assert.rejects(f.auth.refresh(old.session, op), /reauthorization-required/);
  assert.equal(f.github.rotations, 2);
});

test('encrypted recovery expires, wrong session cannot replay, and stale generations cannot overwrite later ones', async t => {
  const f = fixture(t, { REVIEWPLAN_RECOVERY_TTL: '60' });
  const old = await f.login(), other = await f.login();
  const op = refresh(old);
  const next = await f.auth.refresh(old.session, op);
  await assert.rejects(f.auth.refresh(other.session, op), /reauthorization-required/);
  const nextOp = refresh(next);
  await f.auth.refresh(next.session, nextOp);
  await assert.rejects(f.auth.refresh(old.session, op), /reauthorization-required/);
  f.now += 61;
  await assert.rejects(f.auth.refresh(next.session, nextOp), /reauthorization-required/);
  f.db.cleanup();
  assert.equal(f.db.get('SELECT count(*) n FROM rotations WHERE response_box IS NOT NULL').n, 0);
  assert.equal(f.github.rotations, 2);
});

test('revocation fences concurrent exchange and refresh continuations', async t => {
  const f = fixture(t);
  const bundle = await f.login();
  const gate = Promise.withResolvers();
  f.github.onGrant = async grant => { await gate.promise; return response(grant); };
  const pending = f.auth.refresh(bundle.session, refresh(bundle));
  const inflight = f.login();
  f.hook({ action: 'revoked', sender: { id: 740 } }, 'github_app_authorization').send();
  gate.resolve();
  await assert.rejects(pending, /reauthorization-required/);
  await assert.rejects(inflight, /reauthorization-required/);
  assert.equal(f.db.get('SELECT count(*) n FROM sessions').n, 0);
});

test('database and WAL omit raw code, ticket, session, tokens, secrets, webhook payload and filenames', async t => {
  const f = fixture(t);
  const code = secret();
  const flow = f.start();
  const pending = f.callback(flow, code);
  const old = await f.login();
  const next = await f.auth.refresh(old.session, refresh(old));
  await f.subscribe(next);
  f.hook().send();
  f.hooks.drain();
  const needles = [code, pending.ticket, flow.state, flow.verifier, old.session, old.accessToken, old.refreshToken,
    next.accessToken, next.refreshToken, f.env.GITHUB_CLIENT_SECRET, f.env.GITHUB_WEBHOOK_SECRET,
    f.env.REVIEWPLAN_STORAGE_KEY, 'DO_NOT_STORE', '机密文件.md'];
  for (const name of readdirSync(f.env.REVIEWPLAN_STATE_DIR)) {
    const bytes = readFileSync(join(f.env.REVIEWPLAN_STATE_DIR, name));
    for (const needle of needles) assert.equal(bytes.includes(Buffer.from(needle)), false);
  }
});
