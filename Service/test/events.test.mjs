import assert from 'node:assert/strict';
import { test } from 'node:test';
import { randomUUID } from 'node:crypto';
import { digest } from '../src/core.mjs';
import { fixture, push, refresh, response, scope } from './support.mjs';

function decode(frames) {
  return frames.split('\n\n').filter(Boolean).map(frame => {
    const lines = frame.split('\n');
    const id = lines.find(line => line.startsWith('id: '))?.slice(4);
    const data = JSON.parse(lines.find(line => line.startsWith('data: ')).slice(6));
    return { id, data };
  });
}

test('raw signature verification, size caps, malformed structures, target app ID and unknown actions', t => {
  const f = fixture(t, { REVIEWPLAN_WEBHOOK_BYTES: '1024' });
  const hook = f.hook();
  for (const bad of ['', 'sha256=00', 'sha256=' + '0'.repeat(64), undefined]) {
    assert.throws(() => f.hooks.receive({ ...hook.headers, 'x-hub-signature-256': bad }, hook.raw), /invalid-signature/);
  }
  assert.throws(() => f.hooks.receive(hook.headers, Buffer.concat([hook.raw, Buffer.from(' ')])), /invalid-signature/);
  assert.throws(() => f.hooks.receive(hook.headers, Buffer.alloc(1025)), /body-too-large/);
  assert.throws(() => f.hooks.receive({ ...hook.headers, 'x-github-hook-installation-target-id': '101' }, hook.raw),
    /registration-mismatch/);
  assert.throws(() => f.hook({ ...push(), installation: { id: 23, app_id: 15 } }).send(), /invalid-event/);
  assert.throws(() => f.hook({ ...push(), installation: undefined }).send(), /invalid-event/);
  assert.throws(() => f.hook({ ...push(), action: 'revoked', sender: { id: 740 } }, 'github_app_authorization').send(),
    /invalid-event/);
  assert.throws(() => f.hook({ ...push(), ref: 'refs/heads/../wrong' }).send(), /invalid-event/);
  f.hook({ ...push(), ref: 'refs/tags/v1' }).send();
  f.hook({ action: 'new_action', sender: { id: 2 }, installation: { id: 23, app_id: 189 } }, 'installation').send();
  f.hook({ zen: 'test' }, 'ping').send();
  f.hook({ event: 'unknown' }, 'another_event').send();
  assert.equal(f.db.get('SELECT count(*) n FROM deliveries').n, 0);
});

test('fresh authorization walks every installation and repository page, then checks the exact branch', async t => {
  const f = fixture(t);
  const bundle = await f.login();
  const others = Array.from({ length: 100 }, (_, i) => ({ id: i + 200 }));
  f.github.installations.unshift(...others);
  f.github.repositories.get(23).unshift(...others);
  f.github.allowed.add('refs/heads/学习/第一课');
  await f.subscribe(bundle, [scope(23, 71, '学习/第一课')]);
  assert.equal(f.github.requests.filter(p => p === '/user/installations').length, 2);
  assert.equal(f.github.requests.filter(p => p === '/user/installations/23/repositories').length, 2);
  assert.equal(decodeURIComponent(f.github.requests.at(-1)), '/repos/fixture/vault/git/ref/heads/学习/第一课');
  f.github.onRead = path => path === '/user/installations'
    ? response({ total_count: 2, installations: [f.github.installations.at(-1)] }) : null;
  await assert.rejects(f.subscribe(bundle), /scope-denied/);
});

test('installation access, UAT ownership, numeric user, repo, branch, generation and channel are independent', async t => {
  const f = fixture(t);
  const a = await f.login();
  f.github.user = 999;
  const b = await f.login();
  const { sid, channel } = await f.subscribe(a);
  assert.throws(() => f.events.open(digest(b.session), channel), /scope-denied/);
  await assert.rejects(f.subscribe({ ...a, accessToken: b.accessToken }), /scope-denied/);
  for (const subs of [[scope(8)], [scope(23, 91)], [scope(23, 71, 'no-access')], [scope(23, 71, '../bad')],
    [scope(), scope()], [{ ...scope(), userID: 1 }], [], Array(65).fill(scope())]) {
    await assert.rejects(f.subscribe(a, subs));
  }
  const stream = f.events.open(sid, channel);
  f.github.installations[0].suspended_at = '2026-02-02T00:00:00Z';
  await assert.rejects(f.subscribe(a), /scope-denied/);
  f.github.installations[0].suspended_at = null;
  f.github.installations[0].app_id = 12;
  await assert.rejects(f.subscribe(a), /scope-denied/);
  f.github.installations[0].app_id = 189;
  f.github.onRead = path => path === '/user' ? response({ id: 999, login: 'other' }) : null;
  await assert.rejects(f.subscribe(a), /scope-denied/);
  f.github.onRead = null;
  const changed = await f.auth.refresh(a.session, refresh(a));
  await assert.rejects(f.events.next(stream), /scope-denied/);
  await assert.rejects(f.subscribe(a), /scope-denied/);
  await f.subscribe(changed);
});

test('durable verified delivery survives restart, coalesces repeated and reordered heads and only reaches matching channels', async t => {
  const f = fixture(t);
  const owner = await f.login();
  const a = await f.subscribe(owner);
  f.github.user = 999;
  const b = await f.subscribe(await f.login(), [scope(23, 71, 'second')]);
  const first = f.hook(push('f'));
  first.send();
  first.send();
  f.hook(push('f')).send();
  f.hook(push('a')).send();
  f.hook({ ...push(), installation: { id: 87 } }).send();
  f.hook({ ...push(), repository: { id: 91 } }).send();
  assert.equal(f.db.get('SELECT count(*) n FROM deliveries').n, 4);
  assert.throws(() => f.hook(push('b'), 'push', first.headers['x-github-delivery']).send(), /delivery-mismatch/);
  f.restart();
  assert.equal(f.hooks.drain(), 4);
  first.send();
  assert.equal(f.hooks.drain(), 0);
  const streamA = f.events.open(a.sid, a.channel);
  const streamB = f.events.open(b.sid, b.channel);
  const frames = await f.events.next(streamA);
  const messages = decode(frames);
  assert.equal(messages.length, 1);
  assert.deepEqual(messages[0].data, { kind: 'changed', repositoryID: 71, ref: 'refs/heads/main' });
  assert.ok(messages[0].id);
  assert.equal(await f.events.next(streamA), '');
  assert.equal(await f.events.next(streamB), '');
  assert.equal(f.github.requests.filter(p => p === '/user/installations').length, 3);
  assert.equal(await f.events.next(f.events.open(a.sid, a.channel, messages[0].id)), '');
  f.hook(push('b')).send();
  f.hooks.drain();
  const more = decode(await f.events.next(f.events.open(a.sid, a.channel, messages[0].id.toUpperCase())));
  assert.notEqual(more[0].id, messages[0].id);
  assert.deepEqual(more[0].data, messages[0].data);
});

test('job failure rolls back fan-out, persists retry and accepts redelivery without duplicate notifications', async t => {
  const f = fixture(t);
  const { sid, channel } = await f.subscribe(await f.login());
  const delivery = f.hook();
  delivery.send();
  f.db.connection.exec(`CREATE TRIGGER test_failure BEFORE INSERT ON notifications
      BEGIN SELECT RAISE(ABORT,'simulated disk failure'); END;`);
  f.hooks.drain();
  assert.equal(f.db.get('SELECT phase FROM deliveries').phase, 'retry');
  assert.equal(f.db.get('SELECT count(*) n FROM notifications').n, 0);
  assert.equal(f.hooks.drain(), 0);
  f.restart();
  f.db.connection.exec('DROP TRIGGER test_failure');
  delivery.send();
  assert.equal(f.hooks.drain(), 1);
  delivery.send();
  assert.equal(f.hooks.drain(), 0);
  assert.equal(decode(await f.events.next(f.events.open(sid, channel))).length, 1);
  assert.equal(f.db.get('SELECT count(*) n FROM notifications').n, 1);
});

test('replay cursor expiry, unknown channel cursor and overflow request a fresh GitHub read', async t => {
  const f = fixture(t, { REVIEWPLAN_REPLAY_TTL: '30' });
  const { sid, channel } = await f.subscribe(await f.login());
  f.hook().send();
  f.hooks.drain();
  const [first] = decode(await f.events.next(f.events.open(sid, channel)));
  f.now += 31;
  f.db.cleanup();
  for (const id of [randomUUID(), first.id]) {
    const [gap] = decode(await f.events.next(f.events.open(sid, channel, id)));
    assert.deepEqual(gap, { id: undefined, data: { kind: 'resync-required' } });
  }
  for (let i = 0; i < 129; i += 1) {
    f.hook({ ...push(), after: i.toString(16).padStart(40, '0') }).send();
  }
  while (f.hooks.drain()) { /* process the bounded worker batches */ }
  const [overflow] = decode(await f.events.next(f.events.open(sid, channel)));
  assert.equal(overflow.data.kind, 'resync-required');
});

test('fresh pre-send UAT checks fail closed on rate limiting, server outage, and membership loss', async t => {
  const f = fixture(t);
  const { sid, channel } = await f.subscribe(await f.login());
  const stream = f.events.open(sid, channel);
  f.hook().send();
  f.hooks.drain();
  f.github.onRead = () => response({}, 429, { 'Retry-After': '37' });
  await assert.rejects(f.events.next(stream), error => error.status === 429 && error.delay === 37);
  f.github.onRead = () => response({}, 502);
  await assert.rejects(f.events.next(stream), /github-unavailable/);
  f.github.onRead = null;
  assert.equal(stream.position, 0);
  assert.equal(decode(await f.events.next(stream)).length, 1);
  f.github.repositories.set(23, []);
  await assert.rejects(f.events.next(f.events.open(sid, channel)), /scope-denied/);
  assert.equal(f.db.get('SELECT count(*) n FROM channels').n, 0);
});

test('installation suspension, removal (including all → selected) and user revocation fence in-flight delivery', async t => {
  const f = fixture(t);
  const bundle = await f.login();
  const installation = { id: 23, app_id: 189 };
  const sender = { id: 740 };
  const changes = [
    ['installation', { action: 'suspend', sender, installation }],
    ['installation', { action: 'deleted', sender, installation }],
    ['installation_repositories', { action: 'removed', sender, installation, repositories_added: [],
      repositories_removed: [{ id: 71 }], repository_selection: 'selected' }],
    ['installation_repositories', { action: 'removed', sender, installation, repositories_added: [],
      repositories_removed: [], repository_selection: 'selected' }],
    ['repository', { action: 'deleted', sender, installation, repository: { id: 71 } }],
    ['github_app_authorization', { action: 'revoked', sender }],
  ];
  for (const [index, [event, payload]] of changes.entries()) {
    const { sid, channel } = await f.subscribe(bundle);
    const stream = f.events.open(sid, channel);
    f.hook(push(String(index + 1))).send();
    f.hooks.drain();
    const gate = Promise.withResolvers();
    f.github.onRead = async () => { await gate.promise; return null; };
    const pending = f.events.next(stream);
    const subscribing = f.subscribe(bundle);
    f.hook(payload, event).send();
    gate.resolve();
    await assert.rejects(pending);
    await assert.rejects(subscribing);
    f.github.onRead = null;
    assert.equal(f.db.get('SELECT count(*) n FROM channels').n, 0);
    assert.equal(f.db.get('SELECT count(*) n FROM notifications').n, 0);
  }
  assert.equal(f.db.get('SELECT count(*) n FROM sessions').n, 0);
});

test('short UAT cache TTL, explicit unsubscribe and logout independently purge all routing state', async t => {
  const f = fixture(t, { REVIEWPLAN_SUBSCRIPTION_TTL: '60' });
  const bundle = await f.login();
  const { sid, channel } = await f.subscribe(bundle);
  f.now += 61;
  assert.throws(() => f.events.open(sid, channel), /scope-denied/);
  f.db.cleanup();
  assert.equal(f.db.get('SELECT count(*) n FROM channels').n, 0);
  await f.subscribe(bundle, [scope()], channel);
  f.events.remove(sid, channel);
  assert.throws(() => f.events.open(sid, channel), /scope-denied/);
  await f.subscribe(bundle);
  f.db.revoke(sid);
  assert.equal(f.db.get('SELECT count(*) n FROM channels').n, 0);
  assert.equal(f.db.get('SELECT count(*) n FROM subscriptions').n, 0);
});

test('event service disablement never prevents login or refresh, and old subscriptions are erased', async t => {
  const f = fixture(t);
  const user = await f.login();
  await f.subscribe(user);
  f.env.REVIEWPLAN_EVENTS_ENABLED = 'false';
  f.restart();
  assert.equal(f.db.get('SELECT count(*) n FROM channels').n, 0);
  await assert.rejects(f.subscribe(user), /events-disabled/);
  const renewed = await f.auth.refresh(user.session, refresh(user));
  assert.equal(renewed.userID, user.userID);
  assert.equal((await f.login()).userID, user.userID);
  f.hook().send();
  assert.equal(f.hooks.drain(), 0);
  f.hook({ action: 'revoked', sender: { id: user.userID } }, 'github_app_authorization').send();
  assert.equal(f.db.get('SELECT count(*) n FROM sessions').n, 0);
});

test('even a stale or foreign replay cursor must pass a fresh recipient authorization check', async t => {
  const f = fixture(t);
  const { sid, channel } = await f.subscribe(await f.login());
  const stream = f.events.open(sid, channel, randomUUID());
  f.github.repositories.set(23, []);
  await assert.rejects(f.events.next(stream), /scope-denied/);
  assert.equal(f.db.get('SELECT count(*) n FROM channels').n, 0);
});

test('a durable job surviving a worker outage remains deliverable past the online replay window', async t => {
  const f = fixture(t, { REVIEWPLAN_REPLAY_TTL: '30' });
  const { sid, channel } = await f.subscribe(await f.login());
  const hook = f.hook();
  hook.send();
  f.now += 31;
  f.restart();
  hook.send();
  assert.equal(f.hooks.drain(), 1);
  const frames = await f.events.next(f.events.open(sid, channel));
  assert.equal(decode(frames)[0].data.kind, 'changed');
});
