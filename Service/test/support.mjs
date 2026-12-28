import { createHmac, randomBytes, randomUUID } from 'node:crypto';
import { mkdirSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { execFileSync } from 'node:child_process';
import { request as https } from 'node:https';
import { once } from 'node:events';
import assert from 'node:assert/strict';
import { Broker, createListener } from '../src/broker.mjs';
import { API_VERSION, configuration, digest, secret } from '../src/core.mjs';

export function workspace() {
  const root = fileURLToPath(new URL('../../.build/BrokerTests/', import.meta.url));
  mkdirSync(root, { recursive: true });
  return mkdtempSync(join(root, 'fixture-'));
}

export function environment(dir) {
  return {
    REVIEWPLAN_PUBLIC_URL: 'https://broker.example.invalid',
    GITHUB_APP_ID: '189', GITHUB_APP_SLUG: 'reviewplan-fixture', GITHUB_CLIENT_ID: 'fixture-client',
    GITHUB_CLIENT_SECRET: secret(), GITHUB_WEBHOOK_SECRET: secret(),
    REVIEWPLAN_STATE_DIR: join(dir, 'state'),
    REVIEWPLAN_STORAGE_KEY: randomBytes(32).toString('base64'),
    REVIEWPLAN_TLS_CERT_FILE: join(dir, 'test-cert.pem'), REVIEWPLAN_TLS_KEY_FILE: join(dir, 'test-key.pem'),
  };
}

export function certificate(env) {
  execFileSync('openssl', [
    'req', '-x509', '-newkey', 'rsa:2048', '-sha256', '-nodes', '-days', '1', '-subj', '/CN=localhost',
    '-addext', 'subjectAltName=DNS:localhost,DNS:broker.example.invalid,IP:127.0.0.1',
    '-keyout', env.REVIEWPLAN_TLS_KEY_FILE, '-out', env.REVIEWPLAN_TLS_CERT_FILE,
  ], { stdio: 'ignore' });
  return { key: readFileSync(env.REVIEWPLAN_TLS_KEY_FILE), cert: readFileSync(env.REVIEWPLAN_TLS_CERT_FILE) };
}

export const scope = (installationID = 23, repositoryID = 71, branch = 'main') =>
  ({ installationID, repositoryID, branch });

export const response = (object, status = 200, headers = {}) => new Response(JSON.stringify(object), {
  status, headers: { 'Content-Type': 'application/json; charset=utf-8', ...headers },
});

export class OfflineGitHub {
  constructor(env) {
    this.env = env;
    this.issued = new Map();
    this.refresh = new Map();
    this.requests = [];
    this.exchanges = 0;
    this.rotations = 0;
    this.user = 740;
    this.installations = [{ id: 23, app_id: 189, suspended_at: null, permissions: { contents: 'write' } }];
    this.repositories = new Map([[23, [{ id: 71, full_name: 'fixture/vault', permissions: { pull: true } }]]]);
    this.allowed = new Set(['refs/heads/main', 'refs/heads/second']);
    this.failures = [];
  }

  request = async (url, options) => {
    try {
      assert.equal(options.redirect, 'error');
      assert.equal(options.credentials, 'omit');
      const { pathname: path, searchParams, origin } = new URL(url);
      this.requests.push(path);
      if (origin === 'https://github.com') {
        assert.equal(path, '/login/oauth/access_token');
        assert.equal(searchParams.size, 0);
        assert.equal(options.method, 'POST');
        assert.equal(options.headers.Authorization, undefined);
        const params = options.body;
        assert.equal(params.get('client_secret'), this.env.GITHUB_CLIENT_SECRET);
        assert.equal(params.get('client_id'), this.env.GITHUB_CLIENT_ID);
        const previous = params.get('refresh_token');
        let user = this.user;
        if (previous) {
          this.rotations += 1;
          assert.equal(params.get('grant_type'), 'refresh_token');
          if (!this.refresh.has(previous)) return response({ error: 'bad_refresh_token' });
          user = this.refresh.get(previous);
          this.refresh.delete(previous);
        } else {
          this.exchanges += 1;
          assert.equal(params.get('redirect_uri'), this.env.REVIEWPLAN_PUBLIC_URL + '/v1/auth/github/callback');
          assert.ok(params.get('code_verifier')?.length === 43 && params.get('code')?.length);
        }
        const access_token = secret();
        const refresh_token = secret();
        this.issued.set(access_token, user);
        this.refresh.set(refresh_token, user);
        const grant = { access_token, refresh_token, token_type: 'bearer', expires_in: 500,
          refresh_token_expires_in: 123456 };
        if (this.onGrant) return this.onGrant(grant);
        return response(grant);
      }
      assert.equal(origin, 'https://api.github.com');
      assert.equal(options.method, 'GET');
      assert.equal(options.headers['X-GitHub-Api-Version'], API_VERSION);
      const user = this.issued.get(options.headers.Authorization?.replace(/^Bearer /, ''));
      if (!user) return response({}, 401);
      if (this.onRead) {
        const result = await this.onRead(path, user);
        if (result) return result;
      }
      if (path === '/user') return response({ id: user, login: 'fixture-user' });
      const page = (items, key) => {
        assert.equal(searchParams.get('per_page'), '100');
        const offset = 100 * (Number(searchParams.get('page')) - 1);
        return response({ total_count: items.length, [key]: items.slice(offset, offset + 100) }, 200,
          { Link: '<https://untrusted.invalid/do-not-follow>; rel="next"' });
      };
      if (path === '/user/installations') return page(this.installations, 'installations');
      if (/^\/user\/installations\/\d+\/repositories$/.test(path)) {
        return page(this.repositories.get(Number(path.split('/')[3])) ?? [], 'repositories');
      }
      if (path.startsWith('/repos/fixture/vault/git/ref/heads/')) {
        const ref = 'refs/' + decodeURIComponent(path.split('/git/ref/')[1]);
        return this.allowed.has(ref) ? response({ ref, object: { type: 'commit' } }) : response({}, 404);
      }
      throw new Error('unexpected GitHub route');
    } catch (error) {
      if (error.code === 'ERR_ASSERTION' || error.message === 'unexpected GitHub route') this.failures.push(error.message);
      throw error;
    }
  };
}

export function fixture(t, overrides = {}) {
  const dir = workspace();
  const env = { ...environment(dir), ...overrides };
  const github = new OfflineGitHub(env);
  const f = {
    dir, env, github, now: 1800000000,
    restart() {
      f.broker?.close();
      f.broker = new Broker(configuration(env), { request: github.request, now: () => f.now });
      Object.assign(f, { db: f.broker.db, auth: f.broker.auth, events: f.broker.events, hooks: f.broker.hooks });
    },
    start() {
      const verifier = secret();
      const response = f.auth.start({
        callback: 'reviewplan-mac', challenge: digest(verifier), clientID: env.GITHUB_CLIENT_ID,
      });
      return { verifier, ...response };
    },
    callback(flow, code = secret()) {
      const location = f.auth.callback(new URLSearchParams({ code, state: flow.state }));
      const { transactionID, ticket } = Object.fromEntries(new URL(location).searchParams);
      return { transactionID, ticket, verifier: flow.verifier };
    },
    async login() { return f.auth.redeem(f.callback(f.start())); },
    async subscribe(tokens, subscriptions = [scope()], channel = randomUUID()) {
      const sid = digest(tokens.session);
      await f.events.subscribe(sid, channel, { accessToken: tokens.accessToken, subscriptions });
      return { sid, channel };
    },
    hook(payload = push(), event = 'push', delivery = randomUUID()) {
      const raw = Buffer.from(JSON.stringify(payload));
      const headers = {
        'x-github-event': event, 'x-github-delivery': delivery,
        'x-github-hook-installation-target-type': 'integration',
        'x-github-hook-installation-target-id': env.GITHUB_APP_ID,
        'x-hub-signature-256': 'sha256=' + createHmac('sha256', env.GITHUB_WEBHOOK_SECRET).update(raw).digest('hex'),
      };
      return { headers, raw, send: () => f.hooks.receive(headers, raw) };
    },
    async listen() {
      const credentials = certificate(env);
      const logs = [];
      const server = createListener(credentials, f.broker, l => logs.push(l));
      f.broker.start();
      server.listen(0, '127.0.0.1');
      await once(server, 'listening');
      f.closeListener = () => { server.closeAllConnections(); server.close(); };
      return { call: client(credentials.cert, server.address().port), logs };
    },
  };
  f.restart();
  t.after(() => {
    f.closeListener?.();
    f.broker.close();
    rmSync(dir, { recursive: true, force: true });
    assert.deepEqual(github.failures, []);
  });
  return f;
}

export function refresh(bundle) {
  return { operationID: randomUUID(), generation: bundle.generation, refreshToken: bundle.refreshToken };
}

export function push(oid = '1') {
  return {
    installation: { id: 23 }, before: '0'.repeat(40), after: oid.repeat(40),
    pusher: { name: 'DO_NOT_STORE' }, ref: 'refs/heads/main', repository: { id: 71 },
    commits: [{ message: 'DO_NOT_STORE', added: ['机密文件.md'] }],
  };
}

export function client(ca, port) {
  return async function call(method, path, { data, session, channel, headers, stream } = {}) {
    const raw = Buffer.isBuffer(data) ? data : data === undefined ? undefined : Buffer.from(JSON.stringify(data));
    const req = https({
      method, path, host: '127.0.0.1', port, ca, agent: false, timeout: 10_000, headers: {
        ...(raw && { 'Content-Type': 'application/json', 'Content-Length': String(raw.length) }),
        ...(session && { Authorization: 'Bearer ' + session }),
        ...(channel && { 'X-ReviewPlan-Channel': channel }),
        ...headers,
      },
    });
    let response;
    // once(req, 'response') removes its temporary error listener at headers.
    // Keep handling late socket failures until the body or SSE consumer ends.
    req.on('error', error => {
      if (response && !response.destroyed && !response.complete) response.destroy(error);
    });
    const onTimeout = () => {
      const error = new Error('test HTTPS request timed out');
      if (!response) req.destroy(error);
      else if (!response.destroyed && !response.complete) response.destroy(error);
    };
    req.once('timeout', onTimeout);
    req.once('response', incoming => {
      response = incoming;
      // An SSE caller can be awaiting a second HTTPS request before it starts
      // iterating. Readable retains the failure for that later iterator.
      incoming.on('error', () => {});
      incoming.once('close', () => req.off('timeout', onTimeout));
      if (stream && incoming.statusCode === 200) req.setTimeout(45_000); // 15 s heartbeats
    });
    const incoming = once(req, 'response');
    req.end(raw);
    const [res] = await incoming;
    assert.equal(res.headers['cache-control'], 'no-store');
    if (stream && res.statusCode === 200) return res;
    const chunks = [];
    for await (const data of res) chunks.push(data);
    const bytes = Buffer.concat(chunks);
    return { status: res.statusCode, headers: res.headers, data: bytes.length ? JSON.parse(bytes) : undefined };
  };
}
