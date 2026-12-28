import { test } from 'node:test';
import { once } from 'node:events';
import { lstatSync, chmodSync, readFileSync, readdirSync, writeFileSync,
  mkdirSync, linkSync, symlinkSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { randomUUID } from 'node:crypto';
import assert from 'node:assert/strict';
import { configuration, digest } from '../src/core.mjs';
import { Database } from '../src/db.mjs';
import { certificate, environment, fixture, push, refresh, scope, workspace } from './support.mjs';

test('private state modes on disk; changing access while serving disables readiness and refuses new transactions',
  async t => {
    const f = fixture(t);
    const { call } = await f.listen();
    const directory = f.env.REVIEWPLAN_STATE_DIR;
    assert.equal(lstatSync(directory).mode & 0o777, 0o700);
    for (const name of ['reviewplan.sqlite', 'reviewplan.sqlite-shm', 'reviewplan.sqlite-wal']) {
      const file = join(directory, name);
      assert.equal(lstatSync(file).mode & 0o777, 0o600);
      chmodSync(file, 0o644);
      assert.equal((await call('GET', '/readyz')).status, 503);
      const data = { clientID: f.env.GITHUB_CLIENT_ID, challenge: digest('fixture'), callback: 'reviewplan-mac' };
      assert.equal((await call('POST', '/v1/auth/start', { data })).status, 503);
      assert.equal((await call('GET', '/healthz')).status, 200);
      assert.equal(f.db.get('SELECT count(*) n FROM transactions').n, 0);
      chmodSync(file, 0o600);
    }
    assert.equal((await call('GET', '/readyz')).status, 200);
  });

test('startup refuses open directories, hard links, dangling sidecars and orphaned WAL without modifying targets', t => {
  const dir = workspace();
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const sentinel = join(dir, 'outside');
  writeFileSync(sentinel, 'unrelated synthetic data', { mode: 0o600 });
  for (const kind of ['directory', 'database', 'hard-link', 'dangling-journal', 'symlink-wal', 'orphan-shm']) {
    const config = configuration({ ...environment(dir), REVIEWPLAN_STATE_DIR: join(dir, kind) });
    mkdirSync(config.state, { mode: 0o700 });
    const database = join(config.state, 'reviewplan.sqlite');
    if (kind === 'directory') chmodSync(config.state, 0o755);
    if (kind === 'database') {
      writeFileSync(database, '');
      chmodSync(database, 0o644);
    }
    if (kind === 'hard-link') linkSync(sentinel, database);
    if (kind === 'dangling-journal') symlinkSync(join(dir, 'missing'), database + '-journal');
    if (kind === 'symlink-wal') symlinkSync(sentinel, database + '-wal');
    if (kind === 'orphan-shm') writeFileSync(database + '-shm', 'orphan', { mode: 0o600 });
    const files = readdirSync(config.state);
    assert.throws(() => new Database(config), /storage-permissions/);
    assert.deepEqual(readdirSync(config.state), files);
    assert.equal(readFileSync(sentinel, 'utf8'), 'unrelated synthetic data');
    if (kind === 'hard-link') rmSync(database);
  }
});

test('CLI preflight rejects wrong TLS hostname, expired leaf, bad key pair and ambiguous secret sources', t => {
  const dir = workspace();
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const env = environment(dir);
  certificate(env);
  const other = join(dir, 'other');
  mkdirSync(other, { mode: 0o700 });
  const alternate = environment(other);
  certificate(alternate);
  const entry = new URL('../src/server.mjs', import.meta.url);
  const giant = join(dir, 'oversized-secret');
  writeFileSync(giant, Buffer.alloc(4097));
  const cases = [
    [{ REVIEWPLAN_PUBLIC_URL: 'https://different.example.invalid' }, 'configuration-tls-host'],
    [{ REVIEWPLAN_TLS_KEY_FILE: alternate.REVIEWPLAN_TLS_KEY_FILE }, 'configuration-tls'],
    [{ REVIEWPLAN_TLS_CERT_FILE: '' }, 'configuration-tls'],
    [{ GITHUB_CLIENT_SECRET_FILE: join(dir, 'secret') }, 'configuration-GITHUB_CLIENT_SECRET'],
    [{ GITHUB_CLIENT_SECRET: '', GITHUB_CLIENT_SECRET_FILE: giant }, 'configuration-GITHUB_CLIENT_SECRET'],
    [{ GITHUB_CLIENT_SECRET: '', GITHUB_CLIENT_SECRET_FILE: other }, 'configuration-GITHUB_CLIENT_SECRET'],
    [{ REVIEWPLAN_RECOVERY_TTL: '-1' }, 'configuration-REVIEWPLAN_RECOVERY_TTL'],
    [{}, 'configuration-tls-validity'],
  ];
  for (const [change, reason] of cases) {
    const args = reason !== 'configuration-tls-validity' ? [fileURLToPath(entry), '--check'] : [
      '--input-type=module', '--eval',
      `Date.now=()=>${Date.now() + 2 * 86400_000}; process.argv.push('--check'); await import(${JSON.stringify(entry.href)})`,
    ];
    const result = spawnSync(process.execPath, args, { env: { ...env, ...change }, encoding: 'utf8', timeout: 3000 });
    assert.equal(result.status, 1);
    assert.deepEqual(JSON.parse(result.stdout), { status: 'unavailable', reason });
    for (const needle of [dir, env.GITHUB_CLIENT_SECRET, env.REVIEWPLAN_STORAGE_KEY]) {
      assert.ok(!(result.stdout + result.stderr).includes(needle));
    }
  }
});

test('1024 hints leave 128 per channel, record gaps over a restart, and purge routing data after delivery', async t => {
  const f = fixture(t, { REVIEWPLAN_REPLAY_TTL: '30', REVIEWPLAN_DELIVERY_TTL: '3600' });
  const { sid, channel } = await f.subscribe(await f.login());
  for (let i = 1; i <= 1024; i += 1) {
    f.hook({ ...push(), after: i.toString(16).padStart(40, '0') }).send();
  }
  while (f.hooks.drain()) { /* process bounded groups */ }
  f.restart();
  assert.equal(f.db.get('SELECT count(*) n FROM deliveries').n, 1024);
  assert.equal(f.db.get('SELECT count(*) n FROM deliveries WHERE ref IS NOT NULL OR repo IS NOT NULL').n, 0);
  assert.equal(f.db.get('SELECT count(*) n FROM notifications').n, 128);
  assert.equal(f.db.get('SELECT dropped_seq FROM channels').dropped_seq, 896);
  const stream = f.events.open(sid, channel);
  assert.match(await f.events.next(stream), /resync-required/);
  assert.equal(await f.events.next(stream), '');
  f.hook(push('e')).send();
  f.hooks.drain();
  assert.match(await f.events.next(stream), /"kind":"changed"/);
  f.hook(push('f')).send();
  f.hooks.drain();
  f.now += 31;
  f.db.cleanup();
  assert.equal(f.db.get('SELECT count(*) n FROM notifications').n, 0);
  assert.match(await f.events.next(stream), /resync-required/);
  assert.equal(await f.events.next(stream), '');
  f.now += 3600;
  f.db.cleanup();
  assert.equal(f.db.get('SELECT count(*) n FROM deliveries').n, 0);
});

test('repository selection shrink revokes affected channels only; an ambiguous reduction fences the installation',
  async t => {
    const f = fixture(t);
    const account = await f.login();
    f.github.repositories.get(23).push({ id: 72, full_name: 'fixture/other', permissions: { pull: true } });
    f.github.onRead = path => path === '/repos/fixture/other/git/ref/heads/main'
      ? new Response(JSON.stringify({ ref: 'refs/heads/main', object: { type: 'commit' } }),
        { headers: { 'Content-Type': 'application/json' } }) : null;
    const gone = await f.subscribe(account, [scope()]);
    const kept = await f.subscribe(account, [scope(23, 72)]);
    const mixed = await f.subscribe(account, [scope(), scope(23, 72)]);
    const reduce = { action: 'removed', sender: { id: 740 }, installation: { id: 23, app_id: 189 },
      repositories_added: [], repositories_removed: [{ id: 71 }], repository_selection: 'selected' };
    f.github.repositories.set(23, f.github.repositories.get(23).filter(item => item.id === 72));
    f.hook(reduce, 'installation_repositories').send();
    f.restart();
    for (const item of [gone, mixed]) assert.throws(() => f.events.open(item.sid, item.channel), /scope-denied/);
    const stream = f.events.open(kept.sid, kept.channel);
    f.hook({ ...push(), repository: { id: 72 } }).send();
    f.hooks.drain();
    assert.match(await f.events.next(stream), /"repositoryID":72/);
    await assert.rejects(f.subscribe(account), /scope-denied/);
    f.hook({ ...reduce, repositories_removed: [] }, 'installation_repositories').send();
    assert.throws(() => f.events.open(kept.sid, kept.channel), /scope-denied/);
    assert.equal(f.db.get('SELECT count(*) n FROM channels').n, 0);
    assert.equal(f.db.get('SELECT count(*) n FROM sessions').n, 1);
  });

test('SSE renewal replaces its old socket and expires the renewed channel independently of device login',
  { timeout: 10_000 }, async t => {
    const f = fixture(t, { REVIEWPLAN_SUBSCRIPTION_TTL: '60' });
    const { call } = await f.listen();
    const user = await f.login();
    const { channel } = await f.subscribe(user);
    const options = { session: user.session, channel, stream: true };
    const old = await call('GET', '/v1/events', options);
    old.resume();
    const ended = once(old, 'end');
    const collision = await call('GET', '/v1/events', options);
    assert.equal(collision.status, 409);
    f.now += 30;
    await f.subscribe(user, [scope()], channel);
    const active = await call('GET', '/v1/events', options);
    active.resume();
    await ended;
    f.now += 31;
    assert.equal(active.readableEnded, false);
    const expires = once(active, 'end');
    f.now += 30;
    await expires;
    f.db.cleanup();
    assert.equal(f.db.get('SELECT count(*) n FROM channels').n, 0);
    assert.equal(f.db.get('SELECT count(*) n FROM sessions').n, 1);
  });

test('expired work purges authorization claims, recovery ciphertext, obsolete token fingerprints and session metadata',
  async t => {
    const f = fixture(t, { REVIEWPLAN_SESSION_TTL: '3600', REVIEWPLAN_RECOVERY_TTL: '60',
      REVIEWPLAN_TRANSACTION_TTL: '60', REVIEWPLAN_SUBSCRIPTION_TTL: '60' });
    const one = await f.login(), two = await f.login();
    const first = refresh(one), second = refresh(two);
    await f.auth.refresh(one.session, first);
    const unacked = await f.auth.refresh(two.session, second);
    f.auth.acknowledge(digest(one.session), { operationID: first.operationID, generation: 1 });
    assert.equal(f.db.get('SELECT old_hash FROM rotations WHERE sid=?', digest(one.session)).old_hash, '');
    const firstAccess = f.callback(f.start());
    await f.subscribe(unacked, [scope()], randomUUID());
    f.now += 61;
    f.db.cleanup();
    await assert.rejects(f.auth.redeem(firstAccess), /invalid-ticket/);
    for (const table of ['transactions', 'channels', 'subscriptions']) {
      assert.equal(f.db.get('SELECT count(*) n FROM ' + table).n, 0);
    }
    assert.equal(f.db.get("SELECT count(*) n FROM rotations WHERE response_box IS NOT NULL OR old_hash!=''").n, 0);
    f.now += 3601;
    f.restart();
    for (const table of ['sessions', 'rotations', 'used_codes', 'invalidations']) {
      assert.equal(f.db.get('SELECT count(*) n FROM ' + table).n, 0);
    }
  });
