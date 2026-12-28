import assert from 'node:assert/strict';
import { test } from 'node:test';
import { randomUUID } from 'node:crypto';
import { digest } from '../src/core.mjs';
import { fixture, refresh, scope } from './support.mjs';

const revoke = { action: 'revoked', sender: { id: 740 } };

test('unrelated authorization revocations cannot cancel another user’s login or scope verification', async t => {
  const f = fixture(t);
  const old = await f.login();
  f.github.user = 991;
  const other = await f.login();
  const gate = Promise.withResolvers();
  f.github.onRead = async () => { await gate.promise; };
  const signIn = f.login();
  const eventRequest = f.subscribe(other);
  f.hook(revoke, 'github_app_authorization').send();
  assert.throws(() => f.db.session(digest(old.session)), /reauthorization-required/);
  gate.resolve();
  const [next, stream] = await Promise.all([signIn, eventRequest]);
  assert.equal(next.userID, 991);
  assert.equal(stream.sid, digest(other.session));
  assert.equal(f.db.get('SELECT count(*) n FROM sessions').n, 2);
  assert.equal(f.db.get('SELECT count(*) n FROM channels').n, 1);
});

test('unsubscribe fences a racing first subscription and does not affect another channel', async t => {
  const f = fixture(t);
  const user = await f.login();
  const gate = Promise.withResolvers();
  f.github.onRead = async () => { await gate.promise; };
  const sid = digest(user.session);
  const stopped = randomUUID();
  const cancelled = f.subscribe(user, [scope()], stopped);
  const unaffected = f.subscribe(user);
  f.events.remove(sid, stopped);
  gate.resolve();
  await assert.rejects(cancelled, /scope-denied/);
  const live = await unaffected;
  assert.throws(() => f.events.open(sid, stopped), /scope-denied/);
  assert.ok(f.events.open(sid, live.channel));
});

test('real repeat revocation and signed replay with a changed delivery ID both require fresh verification', async t => {
  const f = fixture(t);
  const original = f.hook(revoke, 'github_app_authorization');
  original.send();
  const user = await f.login();
  const operation = refresh(user);
  const current = await f.auth.refresh(user.session, operation);
  const { sid, channel } = await f.subscribe(current);
  original.send();
  assert.ok(f.events.open(sid, channel));
  const before = f.github.requests.filter(p => p === '/user').length;
  f.hook(revoke, 'github_app_authorization').send();
  assert.throws(() => f.events.open(sid, channel), /scope-denied/);
  f.restart();
  assert.deepEqual(await f.auth.refresh(user.session, operation), current);
  assert.equal(f.github.requests.filter(p => p === '/user').length, before + 1);
  assert.equal(f.github.rotations, 1);
  await f.subscribe(current);
  f.github.issued.delete(current.accessToken);
  f.hook(revoke, 'github_app_authorization').send();
  await assert.rejects(f.auth.refresh(user.session, operation), /reauthorization-required/);
  assert.equal(f.github.rotations, 1);
  assert.equal(f.db.get('SELECT count(*) n FROM channels').n, 0);
  assert.equal(f.db.get('SELECT count(*) n FROM sessions').n, 0);
});

test('an ACK received during replay verification prevents the old sealed result returning', async t => {
  const f = fixture(t);
  f.hook(revoke, 'github_app_authorization').send();
  const user = await f.login();
  const operation = refresh(user);
  const next = await f.auth.refresh(user.session, operation);
  f.hook(revoke, 'github_app_authorization').send();
  const gate = Promise.withResolvers();
  f.github.onRead = async () => { await gate.promise; };
  const retry = f.auth.refresh(user.session, operation);
  f.auth.acknowledge(digest(user.session), { operationID: operation.operationID, generation: next.generation });
  gate.resolve();
  await assert.rejects(retry, /reauthorization-required/);
  assert.equal(f.db.get('SELECT response_box FROM rotations').response_box, null);
});

test('a failed SQLite commit after GitHub rotates forces login and never repeats the upstream grant', async t => {
  const f = fixture(t);
  const old = await f.login();
  const operation = refresh(old);
  f.db.connection.exec(`CREATE TRIGGER fail_rotation BEFORE UPDATE OF response_box ON rotations
    BEGIN SELECT RAISE(ABORT,'interrupted persistent storage'); END;`);
  await assert.rejects(f.auth.refresh(old.session, operation), /reauthorization-required/);
  f.restart();
  await assert.rejects(f.auth.refresh(old.session, operation), /reauthorization-required/);
  assert.equal(f.github.rotations, 1);
  assert.equal(f.db.get('SELECT count(*) n FROM sessions').n, 0);
});

test('session expiry purges channels, cached user access and outstanding encrypted recovery', async t => {
  const f = fixture(t, { REVIEWPLAN_SESSION_TTL: '3600' });
  const user = await f.login();
  const request = refresh(user);
  const next = await f.auth.refresh(user.session, request);
  await f.subscribe(next);
  f.now += 3601;
  await assert.rejects(f.auth.refresh(user.session, request), /reauthorization-required/);
  f.db.cleanup();
  for (const table of ['sessions', 'channels', 'subscriptions', 'rotations']) {
    assert.equal(f.db.get('SELECT count(*) n FROM ' + table).n, 0);
  }
});

test('signed revocation bursts with forged delivery IDs are bounded without suppressing official redelivery', t => {
  const f = fixture(t);
  const first = f.hook(revoke, 'github_app_authorization');
  first.send();
  for (let i = 1; i < 8; i += 1) f.hook(revoke, 'github_app_authorization').send();
  assert.throws(() => f.hook(revoke, 'github_app_authorization').send(),
    error => error.status === 429 && error.delay === 60);
  first.send();
  assert.equal(f.db.get('SELECT count(*) n FROM deliveries').n, 8);
  f.now += 61;
  f.hook(revoke, 'github_app_authorization').send();
  assert.equal(f.db.get('SELECT count(*) n FROM deliveries').n, 9);
});
