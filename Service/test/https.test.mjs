import assert from 'node:assert/strict';
import { test } from 'node:test';
import { randomBytes, randomUUID } from 'node:crypto';
import { readFileSync, rmSync, writeFileSync } from 'node:fs';
import { once } from 'node:events';
import { createServer } from 'node:net';
import { spawn, spawnSync } from 'node:child_process';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { configuration, digest, secret } from '../src/core.mjs';
import { Database } from '../src/db.mjs';
import { certificate, client, environment, fixture, push, refresh, scope, workspace } from './support.mjs';

const spec = JSON.parse(readFileSync(new URL('../openapi.json', import.meta.url), 'utf8'));
const server = fileURLToPath(new URL('../src/server.mjs', import.meta.url));

// The contract uses this bounded subset of 2020-12. Validate real HTTPS
// exchanges both ways, including URL redirects, headers and SSE data records.
function check(value, schema) {
  if (schema.$ref) return check(value, schema.$ref.slice(2).split('/').reduce((v, key) => v[key], spec));
  if (schema.oneOf) {
    const allowed = schema.oneOf.filter(option => {
      try { check(value, option); return true; } catch { return false; }
    });
    assert.equal(allowed.length, 1);
    return;
  }
  if (schema.type === 'integer') {
    assert.ok(Number.isSafeInteger(value) && value >= schema.minimum && value <= schema.maximum);
  } else if (schema.type === 'array') {
    assert.ok(Array.isArray(value) && value.length >= schema.minItems && value.length <= schema.maxItems);
    for (const each of value) check(each, schema.items);
    assert.equal(new Set(value.map(each => JSON.stringify(each))).size, value.length);
  } else {
    assert.equal(typeof value, schema.type);
    if (schema.required) for (const field of schema.required) check(value[field], schema.properties[field]);
    if (schema.additionalProperties === false) assert.deepEqual(Object.keys(value).sort(), [...schema.required].sort());
    if (schema.pattern) assert.ok(new RegExp(schema.pattern).test(value));
    if (schema.minLength) assert.ok(value.length >= schema.minLength && value.length <= schema.maxLength);
    if (schema.format === 'uuid') assert.match(value, /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i);
    if (schema.format === 'uri') assert.ok(URL.canParse(value));
    if (schema.const) assert.equal(value, schema.const);
    if (schema.enum) assert.ok(schema.enum.includes(value));
  }
}

test('HTTPS full broker contract including PKCE, SSE, verified pushes, rotation, logout, no-store and redaction',
  { timeout: 20_000 }, async t => {
    const f = fixture(t);
    const { call, logs } = await f.listen();
    const covered = new Set();
    async function request(method, path, options = {}, status = 200) {
      const operation = spec.paths[path.split('?')[0]][method.toLowerCase()];
      covered.add(operation.operationId);
      if (operation.requestBody) {
        check(Buffer.isBuffer(options.data) ? JSON.parse(options.data) : options.data,
          operation.requestBody.content['application/json'].schema);
      }
      const response = await call(method, path, options);
      if (options.stream) return response;
      assert.equal(response.status, status);
      const selected = operation.responses[String(status)] ?? operation.responses.default;
      const contract = selected.$ref ? spec.components.responses[selected.$ref.split('/').at(-1)] : selected;
      if (contract.content) check(response.data, contract.content['application/json'].schema);
      for (const [name, header] of Object.entries(contract.headers ?? {})) {
        const definition = header.$ref ? spec.components.headers[header.$ref.split('/').at(-1)] : header;
        const value = response.headers[name.toLowerCase()];
        if (value !== undefined || definition.required) check(value, definition.schema);
      }
      return response.data ?? response.headers;
    }

    assert.equal((await request('GET', '/healthz')).status, 'alive');
    assert.equal((await request('GET', '/readyz')).status, 'ready');
    const verifier = secret();
    const start = { challenge: digest(verifier), callback: 'reviewplan-mac', clientID: f.env.GITHUB_CLIENT_ID };
    const cancelled = await request('POST', '/v1/auth/start', { data: start });
    await request('DELETE', '/v1/auth/transaction', { data: { transactionID: cancelled.transactionID, verifier } }, 204);
    const flow = await request('POST', '/v1/auth/start', { data: start });
    const code = secret();
    const callback = await request('GET', '/v1/auth/github/callback?' + new URLSearchParams({ state: flow.state, code }), {}, 303);
    assert.equal(callback['referrer-policy'], 'no-referrer');
    const ticket = new URL(callback.location);
    assert.equal(ticket.searchParams.get('transactionID'), flow.transactionID);
    const redeem = { ...Object.fromEntries(ticket.searchParams), verifier };
    const bundle = await request('POST', '/v1/auth/redeem', { data: redeem });
    const { session, accessToken } = bundle;
    const channel = randomUUID().toUpperCase();
    const subscriptions = [scope()];
    await request('POST', '/v1/events/subscriptions', { session, channel, data: { accessToken, subscriptions } }, 204);
    const stream = await request('GET', '/v1/events', { session, channel, stream: true });
    assert.equal(stream.statusCode, 200);
    assert.equal(stream.headers['content-type'].split(';')[0], 'text/event-stream');
    const hook = f.hook();
    await request('POST', '/v1/github/webhooks', { headers: hook.headers, data: hook.raw }, 202);
    let frames = '';
    for await (const chunk of stream) {
      frames += chunk.toString('utf8');
      if (frames.includes('data: ') && frames.endsWith('\n\n')) break;
    }
    stream.destroy();
    const event = JSON.parse(frames.split('data: ')[1].trim());
    check(event, spec.components.schemas.Hint);
    assert.equal(event.repositoryID, 71);
    assert.equal(event.kind, 'changed');
    await request('DELETE', '/v1/events/subscriptions', { session, channel }, 204);
    const rotation = refresh(bundle);
    const refreshed = await request('POST', '/v1/auth/refresh', { session, data: rotation });
    const ack = { operationID: rotation.operationID, generation: refreshed.generation };
    await request('POST', '/v1/auth/refresh/ack', { session, data: ack }, 204);
    await request('DELETE', '/v1/auth/session', { session }, 204);
    await request('POST', '/v1/auth/refresh', { session, data: rotation }, 401);

    const operations = Object.values(spec.paths).flatMap(path => Object.values(path).map(item => item.operationId));
    assert.deepEqual([...covered].sort(), operations.sort());
    for (const value of [verifier, code, flow.state, session, accessToken, bundle.refreshToken,
      refreshed.accessToken, refreshed.refreshToken, redeem.ticket, 'DO_NOT_STORE', '机密文件.md']) {
      assert.equal(JSON.stringify(logs).includes(value), false);
    }
    for (const entry of logs) assert.deepEqual(Object.keys(entry).sort(), ['milliseconds', 'requestID', 'route', 'status']);
  });

test('HTTPS refuses query tokens, unsigned hooks, wrong content types, oversize input and missing sessions', async t => {
  const f = fixture(t);
  const { call } = await f.listen();
  const bundle = await f.login();
  const channel = randomUUID();
  const query = '/v1/events?token=' + secret();
  assert.equal((await call('GET', query, { session: bundle.session, channel })).status, 400);
  assert.equal((await call('GET', '/v1/events', { channel })).status, 401);
  assert.equal((await call('GET', '/v1/events', { session: bundle.accessToken, channel })).status, 401);
  assert.equal((await call('POST', '/v1/github/webhooks', { data: {} })).status, 401);
  assert.equal((await call('POST', '/v1/auth/start', { data: {}, headers: { 'Content-Type': 'text/plain' } })).status, 415);
  assert.equal((await call('POST', '/v1/auth/start', { data: Buffer.alloc(50000) })).status, 413);
  assert.equal((await call('POST', '/v1/auth/start', { data: Buffer.from([255]) })).status, 400);
  assert.equal((await call('POST', '/v1/auth/start', { data: { __key: 'unsupported' } })).status, 400);
  const channelOwner = await f.subscribe(bundle);
  const other = await f.login();
  const denial = await call('GET', '/v1/events', { channel: channelOwner.channel, session: other.session });
  assert.equal(denial.status, 403);
  assert.equal(denial.data.error, 'scope-denied');
  f.broker.db.connection.exec(`CREATE TRIGGER limit_probe BEFORE UPDATE OF probe ON deployment BEGIN
    SELECT RAISE(ABORT, 'private path'); END`);
  assert.equal((await call('GET', '/readyz')).status, 503);
  assert.equal((await call('GET', '/healthz')).status, 200);
});

test('missing or invalid configuration, key rotation, deployment mismatch, secret injection and transaction TTL', async t => {
  const f = fixture(t);
  const invalid = [
    { REVIEWPLAN_PUBLIC_URL: 'http://broker.example.invalid' }, { REVIEWPLAN_PUBLIC_URL: 'https://x.y/custom' },
    { REVIEWPLAN_STORAGE_KEY: 'short' }, { GITHUB_CLIENT_SECRET: undefined }, { GITHUB_WEBHOOK_SECRET: 'secret' },
    { REVIEWPLAN_TRANSACTION_TTL: '601' }, { REVIEWPLAN_EVENTS_ENABLED: 'allow' }, { GITHUB_APP_ID: '0' },
    { REVIEWPLAN_STATE_DIR: 'relative' }, { NODE_TLS_REJECT_UNAUTHORIZED: '0' },
    { REVIEWPLAN_PREVIOUS_KEY: f.env.REVIEWPLAN_STORAGE_KEY },
    { REVIEWPLAN_STORAGE_KEY: 'A'.repeat(42) + 'B=' },
  ];
  for (const variant of invalid) assert.throws(() => configuration({ ...f.env, ...variant }));
  const file = join(f.dir, 'secret.txt');
  writeFileSync(file, f.env.GITHUB_CLIENT_SECRET + '\n', { mode: 0o600 });
  const sourced = { ...f.env, GITHUB_CLIENT_SECRET_FILE: file };
  assert.throws(() => configuration(sourced));
  delete sourced.GITHUB_CLIENT_SECRET;
  assert.equal(configuration(sourced).clientSecret, f.env.GITHUB_CLIENT_SECRET);
  const changed = { ...f.env, GITHUB_APP_ID: '520' };
  assert.throws(() => new Database(configuration(changed)), /registration-changed/);
  const rotated = randomBytes(32).toString('base64');
  assert.throws(() => new Database(configuration({ ...f.env, REVIEWPLAN_STORAGE_KEY: rotated })), /storage-unavailable/);
  const bundle = await f.login();
  const request = refresh(bundle);
  const next = await f.auth.refresh(bundle.session, request);
  f.env.REVIEWPLAN_PREVIOUS_KEY = f.env.REVIEWPLAN_STORAGE_KEY;
  f.env.REVIEWPLAN_STORAGE_KEY = rotated;
  f.restart();
  assert.deepEqual(await f.auth.refresh(bundle.session, request), next);
  f.now += 901;
  f.db.cleanup();
  delete f.env.REVIEWPLAN_PREVIOUS_KEY;
  f.restart();
  assert.throws(() => f.db.boxes.open('x', f.db.boxes.seal('y', {})));
});

test('production CLI checks real keys, opens TLS listener and reports incomplete deployment without disclosing secrets',
  { timeout: 15_000 }, async t => {
    const dir = workspace();
    t.after(() => rmSync(dir, { recursive: true, force: true }));
    const env = environment(dir);
    const { cert } = certificate(env);
    const check = config => spawnSync(process.execPath, [server, '--check'], { env: config, encoding: 'utf8' });
    const ok = check(env);
    assert.equal(ok.status, 0);
    assert.deepEqual(JSON.parse(ok.stdout), { status: 'ready' });
    const missing = { ...env };
    delete missing.GITHUB_CLIENT_SECRET;
    const bad = check(missing);
    assert.equal(bad.status, 1);
    assert.equal(bad.stdout.includes(dir), false);
    const state = new Database(configuration(env));
    state.run("INSERT INTO deliveries(registration,delivery,digest,received,phase,attempts,due) VALUES(?,?,?,?,'retry',5,?)",
      Number(env.GITHUB_APP_ID), randomUUID(), secret(), state.now(), state.now());
    state.close();
    assert.equal(check(env).status, 1);
    for (const [config, expected] of [[env, 200], [missing, 503]]) {
      const probe = createServer();
      probe.listen(0, '127.0.0.1');
      await once(probe, 'listening');
      const { port } = probe.address();
      await new Promise(resolve => probe.close(resolve));
      const child = spawn(process.execPath, [server], {
        env: { ...config, REVIEWPLAN_LISTEN_PORT: String(port) }, stdio: ['ignore', 'pipe', 'pipe'],
      });
      const stdout = [];
      child.stdout.on('data', chunk => stdout.push(chunk.toString()));
      try {
        while (!stdout.join('').includes('"listening"')) await once(child.stdout, 'data');
        const call = client(cert, port);
        assert.equal((await call('GET', '/healthz')).status, 200);
        if (expected === 200) {
          // Readiness must recover as the worker drains the preexisting job.
          for (let i = 0; i < 25 && (await call('GET', '/readyz')).status === 503; i += 1) {
            await new Promise(resolve => setTimeout(resolve, 100));
          }
        }
        assert.equal((await call('GET', '/readyz')).status, expected);
        const probe = spawnSync(process.execPath, [fileURLToPath(new URL('../src/probe.mjs', import.meta.url))], {
          env: { ...config, REVIEWPLAN_LISTEN_PORT: String(port), NODE_EXTRA_CA_CERTS: env.REVIEWPLAN_TLS_CERT_FILE },
          encoding: 'utf8',
        });
        assert.equal(probe.status, expected === 200 ? 0 : 1);
        const data = { callback: 'reviewplan-mac', challenge: secret(), clientID: env.GITHUB_CLIENT_ID };
        assert.equal((await call('POST', '/v1/auth/start', { data })).status, expected);
      } finally {
        child.kill('SIGTERM');
        await once(child, 'exit');
      }
      assert.equal(stdout.join('').includes(env.GITHUB_CLIENT_SECRET), false);
      assert.equal(stdout.join('').includes(dir), false);
    }
  });

test('live TLS stream sends comment heartbeats, replays only newer hints, and closes on logout',
  { timeout: 12_000 }, async t => {
    const f = fixture(t);
    const { call } = await f.listen();
    const user = await f.login();
    const { session } = user;
    const { channel } = await f.subscribe(user);
    const live = await call('GET', '/v1/events', { session, channel, stream: true });
    const frames = live[Symbol.asyncIterator]();
    assert.match((await frames.next()).value.toString(), /^: ReviewPlan/);
    f.now += 16;
    const heartbeat = (await frames.next()).value.toString();
    assert.equal(heartbeat, ': heartbeat\n\n');
    f.hook().send();
    f.hooks.drain();
    const first = (await frames.next()).value.toString();
    const cursor = /^id: ([a-f0-9-]+)\n/m.exec(first)?.[1];
    assert.ok(cursor);
    live.destroy();
    f.hook(push('2')).send();
    f.hooks.drain();
    await f.subscribe(user, [scope()], channel);
    const resumed = await call('GET', '/v1/events', { session, channel, stream: true,
      headers: { 'Last-Event-ID': cursor.toUpperCase() } });
    let contents = '';
    for await (const chunk of resumed) {
      contents += chunk.toString();
      if (contents.includes('data: ')) {
        assert.equal((await call('DELETE', '/v1/auth/session', { session })).status, 204);
        f.hook(push('3')).send();
        f.hooks.drain();
      }
    }
    assert.ok(!contents.includes(cursor));
    assert.equal(contents.match(/data: /g)?.length, 1);
    assert.equal(f.db.get('SELECT count(*) AS total FROM channels').total, 0);
  });

test('an idle timeout after SSE headers terminates the reader without an unhandled ClientRequest error',
  { timeout: 5000 }, async t => {
    const f = fixture(t);
    const { call } = await f.listen();
    const user = await f.login();
    const { channel } = await f.subscribe(user);
    const stream = await call('GET', '/v1/events', { session: user.session, channel, stream: true });
    const frames = stream[Symbol.asyncIterator]();
    assert.match((await frames.next()).value.toString(), /^: ReviewPlan/);
    const waiting = assert.rejects(frames.next(), /test HTTPS request timed out/);
    // Trigger the same ClientRequest event as an idle socket, without sleeping.
    stream.req.emit('timeout');
    await waiting;
    assert.equal(stream.destroyed, true);
    assert.equal((await call('GET', '/healthz')).status, 200);
  });
