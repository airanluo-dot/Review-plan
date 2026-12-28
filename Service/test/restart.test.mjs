import { test } from 'node:test';
import { DatabaseSync } from 'node:sqlite';
import { createServer } from 'node:net';
import { request as https } from 'node:https';
import { randomUUID, createHmac } from 'node:crypto';
import { spawn } from 'node:child_process';
import { readFileSync, readdirSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { once } from 'node:events';
import { setTimeout as delay } from 'node:timers/promises';
import assert from 'node:assert/strict';
import { digest, secret } from '../src/core.mjs';
import { OfflineGitHub, certificate, client, environment, push, refresh, response, scope, workspace } from './support.mjs';

const preload = new URL('../fixtures/isolated-provider.mjs', import.meta.url).href;
const server = fileURLToPath(new URL('../src/server.mjs', import.meta.url));
const reconnect = '/v1/auth/refresh';
const subscriptions = '/v1/events/subscriptions';

async function eventually(predicate, description) {
  for (let attempt = 0; attempt < 100; attempt += 1) {
    if (await predicate()) return;
    await delay(30);
  }
  assert.fail(description);
}

function harness(t) {
  const dir = workspace();
  const env = environment(dir);
  const github = new OfflineGitHub(env);
  const { cert } = certificate(env);
  const active = new Set();
  const output = [];
  const sensitive = [env.GITHUB_CLIENT_SECRET, env.GITHUB_WEBHOOK_SECRET, env.REVIEWPLAN_STORAGE_KEY,
    'DO_NOT_STORE', '机密文件.md'];
  const database = join(env.REVIEWPLAN_STATE_DIR, 'reviewplan.sqlite');

  // Keep the synthetic upstream alive in the parent, including whether a
  // refresh token was already consumed before the child was killed.
  async function serve(child, message) {
    const { id, url, form, ...options } = message;
    try {
      const result = await github.request(url, { ...options, body: form && new URLSearchParams(form) });
      const data = await result.text();
      if (child.connected) child.send({ id, status: result.status, headers: Object.fromEntries(result.headers), data });
    } catch {
      if (child.connected) child.send({ id, failure: true });
    }
  }

  async function start(seconds = 0) {
    const reserved = createServer();
    reserved.listen(0, '127.0.0.1');
    await once(reserved, 'listening');
    const port = reserved.address().port;
    await new Promise(resolve => reserved.close(resolve));
    const child = spawn(process.execPath, ['--import', preload, server], {
      cwd: dir, stdio: ['ignore', 'pipe', 'pipe', 'ipc'],
      env: { ...env, REVIEWPLAN_LISTEN_PORT: String(port), REVIEWPLAN_FIXTURE_SECONDS: String(seconds) },
    });
    active.add(child);
    const exited = once(child, 'exit');
    child.on('message', message => serve(child, message));
    let log = '';
    child.stdout.on('data', chunk => { log += chunk.toString(); output.push(chunk); });
    child.stderr.on('data', chunk => output.push(chunk));
    await eventually(() => log.includes('"listening"'), 'Test broker did not bind the loopback socket');
    const call = client(cert, port);
    assert.equal((await call('GET', '/readyz')).status, 200);
    return {
      call, port,
      async stop(signal = 'SIGKILL') {
        child.kill(signal);
        const [code, reason] = await exited;
        active.delete(child);
        if (signal === 'SIGKILL') assert.equal(reason, signal);
        else assert.equal(code, 0);
      },
    };
  }

  function inspect(sql, write = false) {
    const inspection = new DatabaseSync(database, { readOnly: !write });
    try {
      inspection.exec('PRAGMA busy_timeout=1000');
      return write ? inspection.exec(sql) : inspection.prepare(sql).get();
    } finally { inspection.close(); }
  }

  async function transaction(service) {
    const verifier = secret();
    const start = await service.call('POST', '/v1/auth/start', {
      data: { clientID: env.GITHUB_CLIENT_ID, callback: 'reviewplan-mac', challenge: digest(verifier) },
    });
    assert.equal(start.status, 200);
    sensitive.push(start.data.state, verifier);
    return { ...start.data, verifier };
  }

  async function ticket(service, flow) {
    const code = secret();
    const query = new URLSearchParams({ code, state: flow.state });
    const redirect = await service.call('GET', '/v1/auth/github/callback?' + query);
    assert.equal(redirect.status, 303);
    const url = new URL(redirect.headers.location);
    assert.equal(url.protocol, 'reviewplan-auth:');
    const oneUse = url.searchParams.get('ticket');
    sensitive.push(code, oneUse);
    return { transactionID: flow.transactionID, verifier: flow.verifier, ticket: oneUse };
  }

  async function redeem(service, data) {
    const result = await service.call('POST', '/v1/auth/redeem', { data });
    assert.equal(result.status, 200);
    sensitive.push(result.data.session, result.data.refreshToken, result.data.accessToken);
    return result.data;
  }

  function signed(payload, type = 'push') {
    const data = Buffer.from(JSON.stringify(payload));
    return {
      data, headers: {
        'x-hub-signature-256': 'sha256=' + createHmac('sha256', env.GITHUB_WEBHOOK_SECRET).update(data).digest('hex'),
        'x-github-hook-installation-target-id': env.GITHUB_APP_ID,
        'x-github-hook-installation-target-type': 'integration',
        'x-github-delivery': randomUUID(), 'x-github-event': type,
      },
    };
  }

  async function login(service) {
    return redeem(service, await ticket(service, await transaction(service)));
  }

  t.after(async () => {
    try {
      for (const child of active) {
        if (child.exitCode === null && child.signalCode === null) {
          const exit = once(child, 'exit');
          child.kill('SIGKILL');
          await exit;
        }
      }
      sensitive.push(...github.issued.keys(), ...github.refresh.keys());
      const bytes = [Buffer.concat(output)];
      for (const file of readdirSync(env.REVIEWPLAN_STATE_DIR)) {
        bytes.push(readFileSync(join(env.REVIEWPLAN_STATE_DIR, file)));
      }
      for (const needle of sensitive) {
        assert.ok(needle && !bytes.some(raw => raw.includes(Buffer.from(needle))), 'Sensitive data in server output or database');
      }
      assert.equal(github.failures.length, 0);
    } finally { rmSync(dir, { recursive: true, force: true }); }
  });
  return { start, inspect, github, transaction, ticket, redeem, login, signed, cert };
}

test('actual HTTPS process restarts preserve state and one-use tickets but never duplicate redemption',
  { timeout: 15_000 }, async t => {
    const f = harness(t);
    const first = await f.start();
    const flow = await f.transaction(first);
    await first.stop();
    const next = await f.start();
    const intent = await f.ticket(next, flow);
    await next.stop();
    const active = await f.start();
    assert.equal((await active.call('GET', '/v1/auth/github/callback?' +
      new URLSearchParams({ state: flow.state, code: secret() }))).status, 400);
    const bundle = await f.redeem(active, intent);
    assert.equal(bundle.userID, 740);
    await active.stop();
    const resumed = await f.start();
    assert.equal((await resumed.call('POST', '/v1/auth/redeem', { data: intent })).status, 400);
    assert.equal(f.github.exchanges, 1);
    assert.equal((await resumed.call('DELETE', '/v1/auth/session', { session: bundle.session })).status, 204);
    await resumed.stop('SIGTERM');
    assert.equal(f.inspect('SELECT count(*) n FROM sessions').n, 0);
  });

test('two broker processes serialize refresh, recover a committed reply lost on the wire, and durably acknowledge it',
  { timeout: 15_000 }, async t => {
    const f = harness(t);
    const a = await f.start(), b = await f.start();
    const user = await f.login(a);
    const operation = refresh(user);
    const received = Promise.withResolvers(), release = Promise.withResolvers();
    f.github.onGrant = async grant => { received.resolve(); await release.promise; return response(grant); };
    // Cut the client socket after the provider consumes the old pair, before
    // the new reply reaches the broker. The server can still persist its result.
    const original = https({
      method: 'POST', path: reconnect, host: '127.0.0.1', port: a.port, ca: f.cert, agent: false,
      headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + user.session },
    });
    original.on('error', () => {});
    original.end(JSON.stringify(operation));
    await received.promise;
    const repeat = await b.call('POST', reconnect, { session: user.session, data: operation });
    assert.equal(repeat.status, 409);
    const different = await b.call('POST', reconnect, { session: user.session, data: refresh(user) });
    assert.equal(different.status, 409);
    original.destroy();
    release.resolve();
    await eventually(() => f.inspect('SELECT phase FROM rotations')?.phase === 'ready', 'Rotated pair was not durable');
    await a.stop();
    await b.stop();
    const c = await f.start();
    const recovered = await c.call('POST', reconnect, { session: user.session, data: operation });
    assert.equal(recovered.status, 200);
    assert.equal(recovered.data.generation, 1);
    assert.ok(f.github.issued.has(recovered.data.accessToken) && f.github.refresh.has(recovered.data.refreshToken));
    assert.equal(f.github.rotations, 1);
    assert.equal((await c.call('POST', reconnect + '/ack', {
      session: user.session, data: { operationID: operation.operationID, generation: 1 },
    })).status, 204);
    await c.stop();
    const d = await f.start();
    assert.equal((await d.call('POST', reconnect, { session: user.session, data: operation })).status, 401);
    assert.equal(f.inspect('SELECT response_box FROM rotations').response_box, null);
    assert.equal(f.github.rotations, 1);
  });

test('SIGKILL inside the unobservable refresh window never consumes an old token a second time',
  { timeout: 15_000 }, async t => {
    const f = harness(t);
    const first = await f.start();
    const user = await f.login(first);
    const data = refresh(user);
    const received = Promise.withResolvers(), release = Promise.withResolvers();
    f.github.onGrant = async grant => { received.resolve(); await release.promise; return response(grant); };
    const pending = first.call('POST', reconnect, { session: user.session, data }).catch(() => null);
    await received.promise;
    assert.equal(f.inspect('SELECT phase FROM rotations').phase, 'working');
    await first.stop();
    release.resolve();
    assert.equal(await pending, null);
    const early = await f.start();
    assert.equal((await early.call('POST', reconnect, { session: user.session, data })).status, 409);
    await early.stop();
    const late = await f.start(46);
    assert.equal((await late.call('POST', reconnect, { session: user.session, data })).status, 401);
    assert.equal(f.inspect('SELECT count(*) n FROM sessions').n, 0);
    assert.equal(f.github.rotations, 1);
  });

test('signed delivery survives worker failure and SIGKILL, dedup survives restart, and revocation stops stalled SSE',
  { timeout: 20_000 }, async t => {
    const f = harness(t);
    const a = await f.start();
    const { session, accessToken } = await f.login(a);
    const channel = randomUUID();
    const route = { session, channel, data: { accessToken, subscriptions: [scope()] } };
    assert.equal((await a.call('POST', subscriptions, route)).status, 204);
    f.inspect(`CREATE TRIGGER stop_worker BEFORE INSERT ON notifications
       BEGIN SELECT RAISE(ABORT,'simulated write failure'); END;`, true);
    const delivery = f.signed(push('b'));
    const endpoint = '/v1/github/webhooks';
    assert.equal((await a.call('POST', endpoint, delivery)).status, 202);
    await eventually(() => f.inspect('SELECT phase FROM deliveries')?.phase === 'retry', 'Worker failure was not retained');
    await a.stop();
    f.inspect('DROP TRIGGER stop_worker', true);
    const b = await f.start();
    assert.equal((await b.call('POST', endpoint, delivery)).status, 202);
    await eventually(() => f.inspect('SELECT phase FROM deliveries')?.phase === 'done', 'Redelivery was not processed');
    await b.stop();
    const c = await f.start();
    assert.equal((await c.call('POST', endpoint, delivery)).status, 202);
    assert.equal(f.inspect('SELECT count(*) n FROM notifications').n, 1);
    const stream = await c.call('GET', '/v1/events', { session, channel, stream: true });
    let seen = '';
    stream.on('data', bytes => { seen += bytes.toString(); });
    await eventually(() => seen.includes('"kind":"changed"'), 'The authorized hint was lost');
    const stalled = Promise.withResolvers(), resume = Promise.withResolvers();
    f.github.onRead = async () => { stalled.resolve(); await resume.promise; };
    assert.equal((await c.call('POST', endpoint, f.signed(push('c')))).status, 202);
    await stalled.promise;
    const stop = f.signed({ action: 'revoked', sender: { id: 740 } }, 'github_app_authorization');
    assert.equal((await c.call('POST', endpoint, stop)).status, 202);
    await eventually(() => stream.readableEnded, 'Revocation did not terminate a stalled stream');
    resume.resolve();
    assert.equal(seen.match(/data: /g)?.length, 1);
    assert.equal(f.inspect('SELECT count(*) n FROM channels').n, 0);
    assert.equal(f.inspect('SELECT count(*) n FROM notifications').n, 0);
    await c.stop();
    const after = await f.start();
    assert.equal((await after.call('POST', subscriptions, route)).status, 401);
  });
