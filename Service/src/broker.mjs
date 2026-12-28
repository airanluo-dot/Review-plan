import { createServer } from 'node:https';
import { randomUUID } from 'node:crypto';
import { Authorization } from './auth.mjs';
import { CALLBACK_PATH, Problem, digest, json, opaque, requireThat, uuid } from './core.mjs';
import { Database } from './db.mjs';
import { Events } from './events.mjs';
import { GitHub } from './github.mjs';
import { Webhooks } from './webhooks.mjs';

function reply(res, status, data) {
  if (status === 204) {
    res.writeHead(status);
    res.end();
    return;
  }
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8' });
  res.end(JSON.stringify(data));
}

async function read(request, limit) {
  requireThat(/^application\/json(?:;\s*charset=utf-8)?$/i.test(request.headers['content-type'] ?? '')
    && !request.headers['content-encoding'], 'unsupported-media-type', 415);
  requireThat(Number(request.headers['content-length'] ?? 0) <= limit, 'body-too-large', 413);
  const chunks = [];
  let size = 0;
  for await (const bytes of request.iterator({ destroyOnReturn: false })) {
    size += bytes.length;
    requireThat(size <= limit, 'body-too-large', 413);
    chunks.push(bytes);
  }
  requireThat(request.complete);
  return Buffer.concat(chunks);
}

async function body(req) { return json(await read(req, 48 * 1024)); }

function authenticate(req) {
  const value = req.headers.authorization;
  requireThat(value?.startsWith('Bearer ') && opaque(value.slice(7)), 'reauthorization-required', 401);
  return value.slice(7);
}

class Quotas {
  constructor() { this.windows = new Map(); }
  allow(key, limit) {
    const minute = Math.floor(Date.now() / 60000);
    let item = this.windows.get(key);
    if (!item || item.minute !== minute) {
      if (this.windows.size > 8192) {
        for (const [id, row] of this.windows) if (row.minute < minute) this.windows.delete(id);
      }
      if (this.windows.size > 8192) throw new Problem(429, 'rate-limited', 60);
      item = { minute, count: 0 };
      this.windows.set(key, item);
    }
    if (++item.count > limit) throw new Problem(429, 'rate-limited', 60);
  }
}

export class Broker {
  constructor(config, { request, now, validCertificate = () => true } = {}) {
    this.db = new Database(config, now);
    const github = new GitHub(config, request);
    this.auth = new Authorization(this.db, github);
    this.events = new Events(this.db, github);
    this.hooks = new Webhooks(this.db);
    this.quotas = new Quotas();
    this.validCertificate = validCertificate;
    this.workerHealthy = true;
    this.cleanupHealthy = true;
    this.activeHooks = 0;
  }

  start() {
    this.worker = setInterval(() => {
      try {
        this.checkStorage();
        this.hooks.drain();
        this.workerHealthy = true;
      } catch {
        this.workerHealthy = false;
        this.events.close();
      }
    }, 400);
    this.sweep = setInterval(() => {
      try { this.db.cleanup(); this.cleanupHealthy = true; }
      catch { this.cleanupHealthy = false; }
    }, 30_000);
    this.worker.unref();
    this.sweep.unref();
  }

  close() {
    clearInterval(this.worker);
    clearInterval(this.sweep);
    this.events.close();
    this.db.close();
  }

  checkStorage() {
    requireThat(this.validCertificate(), 'service-unavailable', 503);
    this.db.verifyFiles();
  }

  ready() {
    this.db.check();
    return this.validCertificate() && this.workerHealthy && this.cleanupHealthy && !this.db.get(`SELECT delivery FROM deliveries WHERE phase='retry' AND attempts>=5 LIMIT 1`);
  }

  async route(req, res, url) {
    this.checkStorage();
    const method = req.method, path = url.pathname;
    // No query-string credentials. Clients have exactly one callback identifier.
    if (path !== CALLBACK_PATH) requireThat(!req.url.includes('?'));
    if (method === 'POST' && path === '/v1/github/webhooks') {
      requireThat(this.activeHooks < 8, 'webhook-capacity', 503);
      this.activeHooks += 1;
      try {
        const raw = await read(req, this.db.config.hookBytes);
        this.hooks.receive(req.headers, raw);
        return reply(res, 202, { accepted: true });
      } finally { this.activeHooks -= 1; }
    }
    const peer = digest(req.socket.remoteAddress ?? '');
    this.quotas.allow(peer, 600);
    if (method === 'GET' && path === CALLBACK_PATH) {
      const location = this.auth.callback(url.searchParams);
      res.writeHead(303, { Location: location });
      res.end();
      return;
    }
    if (method === 'POST' && path === '/v1/auth/start') {
      this.quotas.allow(peer + '/start', 60);
      return reply(res, 200, this.auth.start(await body(req)));
    }
    if (method === 'DELETE' && path === '/v1/auth/transaction') {
      this.auth.cancel(await body(req));
      return reply(res, 204);
    }
    if (method === 'POST' && path === '/v1/auth/redeem') {
      this.quotas.allow(peer + '/redeem', 120);
      return reply(res, 200, await this.auth.redeem(await body(req)));
    }
    const bearer = authenticate(req);
    const sid = digest(bearer);
    this.db.session(sid);
    this.quotas.allow(sid + '/session', 180);
    if (method === 'DELETE' && path === '/v1/auth/session') {
      this.db.revoke(sid);
      return reply(res, 204);
    }
    if (method === 'POST' && path === '/v1/auth/refresh') {
      this.quotas.allow(sid + '/refresh', 20);
      return reply(res, 200, await this.auth.refresh(bearer, await body(req)));
    }
    if (method === 'POST' && path === '/v1/auth/refresh/ack') {
      this.auth.acknowledge(sid, await body(req));
      return reply(res, 204);
    }
    if (path === '/v1/events/subscriptions' || path === '/v1/events') {
      const channel = uuid(req.headers['x-reviewplan-channel']);
      if (path === '/v1/events/subscriptions') {
        if (method === 'POST') {
          await this.events.subscribe(sid, channel, await body(req));
          return reply(res, 204);
        }
        if (method === 'DELETE') {
          this.events.remove(sid, channel);
          return reply(res, 204);
        }
      } else if (method === 'GET') {
        return this.events.stream(sid, channel, req.headers['last-event-id'], res);
      }
    }
    throw new Problem(404, 'not-found');
  }
}

// The same TLS listener is exercised by the black-box integration tests. No
// development HTTP bypass and no provider replacement selected by environment.
export function createListener(credentials, broker, log = () => {}) {
  const server = createServer({
    ...credentials, minVersion: 'TLSv1.2', maxHeaderSize: 16 * 1024,
    requestTimeout: 20_000, headersTimeout: 10_000, keepAliveTimeout: 5000,
  }, async (request, response) => {
    response.setHeader('Cache-Control', 'no-store');
    response.setHeader('Referrer-Policy', 'no-referrer');
    response.setHeader('X-Content-Type-Options', 'nosniff');
    response.setHeader('Content-Security-Policy', "default-src 'none'; frame-ancestors 'none'");
    const started = Date.now();
    const requestID = randomUUID();
    let route = 'other';
    response.once('finish', () => {
      if (route !== 'probe') log({ requestID, route, status: response.statusCode, milliseconds: Date.now() - started });
    });
    try {
      requireThat(/^\/[a-z0-9/]+(?:\?[^#]*)?$/.test(request.url) && !request.url.startsWith('//'));
      const url = new URL(request.url, 'https://localhost');
      requireThat(['authorization', 'x-reviewplan-channel', 'x-hub-signature-256', 'x-github-event',
        'x-github-delivery', 'x-github-hook-installation-target-id', 'x-github-hook-installation-target-type',
        'last-event-id', 'content-type'].every(name => (request.headersDistinct[name]?.length ?? 0) <= 1));
      if (request.method === 'GET' && ['/healthz', '/readyz'].includes(request.url)) {
        route = 'probe';
        if (request.url === '/healthz') return reply(response, 200, { status: 'alive' });
        if (broker?.ready()) return reply(response, 200, { status: 'ready' });
        return reply(response, 503, { status: 'unavailable' });
      }
      requireThat(broker, 'service-unavailable', 503);
      if (url.pathname.startsWith('/v1/auth/')) route = 'auth';
      if (url.pathname.startsWith('/v1/events')) route = 'events';
      if (url.pathname === '/v1/github/webhooks') route = 'webhook';
      await broker.route(request, response, url);
    } catch (error) {
      if (response.headersSent) { response.end(); return; }
      if (!request.complete) { response.setHeader('Connection', 'close'); request.resume(); }
      const problem = error instanceof Problem ? error : new Problem(503, 'service-unavailable');
      if (problem.delay) response.setHeader('Retry-After', String(problem.delay));
      reply(response, problem.status, { error: problem.tag });
    }
  });
  server.maxConnections = 1024;
  return server;
}
