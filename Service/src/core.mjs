import {
  createCipheriv, createDecipheriv, createHash, randomBytes, timingSafeEqual,
} from 'node:crypto';
import { closeSync, constants, fstatSync, openSync, readSync } from 'node:fs';
import { isAbsolute } from 'node:path';

export const API_VERSION = '2026-03-10';
export const MAC_CALLBACK = 'reviewplan-auth://github/callback';
export const CALLBACK_PATH = '/v1/auth/github/callback';

export class Problem extends Error {
  constructor(status, tag, delay = undefined) {
    super(tag);
    this.status = status;
    this.tag = tag;
    this.delay = delay;
  }
}

export function requireThat(condition, tag = 'invalid-request', status = 400) {
  if (!condition) throw new Problem(status, tag);
}

export function record(value, keys) {
  requireThat(value && typeof value === 'object' && !Array.isArray(value)
    && Object.keys(value).length === keys.length && keys.every(k => Object.hasOwn(value, k)));
}
export const secret = () => randomBytes(32).toString('base64url');
export const digest = data => createHash('sha256').update(data).digest('base64url');
export const text = value => typeof value === 'string';
export const opaque = value => text(value) && /^[a-zA-Z0-9_-]{43}$/.test(value);
export const validToken = value => text(value) && /^[!-~]{1,1024}$/.test(value);
export const positiveID = id => Number.isSafeInteger(id) && id > 0;
export const equal = (a, b) => text(a) && text(b) && Buffer.byteLength(a) === Buffer.byteLength(b)
  && timingSafeEqual(Buffer.from(a), Buffer.from(b));
export function uuid(value) {
  requireThat(text(value) && /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(value));
  return value.toLowerCase();
}
export function validBranch(value) {
  return text(value) && value.length > 0 && Buffer.byteLength(value) <= 255
    && value !== '@' && !value.startsWith('-') && !value.includes('..') && !value.includes('@{')
    && !/[\p{Cc}\p{Cs}\s~^?*\[\\:]/u.test(value)
    && value.split('/').every(s => s && !s.startsWith('.') && !s.endsWith('.') && !s.endsWith('.lock'));
}
export function json(raw) {
  try { return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(raw)); }
  catch { throw new Problem(400, 'invalid-json'); }
}

// Standard authenticated encryption, fresh nonce per record. AAD confines a box
// to its purpose and identity. Keys come from the deployment secret manager.
export class Boxes {
  constructor(key, previousKey) {
    this.keys = [key, previousKey].filter(Boolean);
  }

  seal(purpose, data) {
    const iv = randomBytes(12);
    const cipher = createCipheriv('aes-256-gcm', this.keys[0], iv);
    cipher.setAAD(Buffer.from(purpose));
    const bytes = Buffer.concat([cipher.update(JSON.stringify(data), 'utf8'), cipher.final()]);
    return Buffer.concat([iv, cipher.getAuthTag(), bytes]).toString('base64');
  }

  open(purpose, box) {
    const bytes = Buffer.from(box, 'base64');
    for (const key of this.keys) {
      try {
        const decipher = createDecipheriv('aes-256-gcm', key, bytes.subarray(0, 12));
        decipher.setAAD(Buffer.from(purpose));
        decipher.setAuthTag(bytes.subarray(12, 28));
        return json(Buffer.concat([decipher.update(bytes.subarray(28)), decipher.final()]));
      } catch { /* Try only the configured retiring key. No unauthenticated fallback. */ }
    }
    throw new Problem(503, 'storage-unavailable');
  }
}

function configured(env, name, pattern) {
  const value = env[name];
  requireThat(text(value) && pattern.test(value) && !/[<>]/.test(value), 'configuration-' + name, 503);
  return value;
}

// Secret managers may update a symlink to a new immutable version. Pin its
// regular-file descriptor and bound the read; a FIFO cannot hang startup.
export function mountedBytes(file, limit) {
  const fd = openSync(file, constants.O_RDONLY | constants.O_NONBLOCK);
  try {
    const before = fstatSync(fd);
    requireThat(before.isFile() && before.size > 0 && before.size <= limit, 'configuration-file', 503);
    const data = Buffer.alloc(before.size);
    for (let offset = 0; offset < data.length;) {
      const count = readSync(fd, data, offset, data.length - offset, offset);
      requireThat(count > 0, 'configuration-file', 503);
      offset += count;
    }
    const after = fstatSync(fd);
    requireThat(before.size === after.size && before.ctimeMs === after.ctimeMs, 'configuration-file', 503);
    return data;
  } finally { closeSync(fd); }
}

function injected(env, name, pattern) {
  const file = env[name + '_FILE'];
  if (!file) return configured(env, name, pattern);
  requireThat(!env[name] && isAbsolute(file), 'configuration-' + name, 503);
  let value;
  try { value = mountedBytes(file, 4096).toString('utf8').replace(/\r?\n$/, ''); }
  catch { throw new Problem(503, 'configuration-' + name); }
  return configured({ [name]: value }, name, pattern);
}

function integer(env, name, fallback, min, max) {
  const value = env[name] ? Number(env[name]) : fallback;
  requireThat(Number.isSafeInteger(value) && value >= min && value <= max, 'configuration-' + name, 503);
  return value;
}

export function configuration(env) {
  requireThat(env.NODE_TLS_REJECT_UNAUTHORIZED !== '0', 'configuration-insecure-tls', 503);
  const publicURL = configured(env, 'REVIEWPLAN_PUBLIC_URL',
    /^https:\/\/(?:[a-z0-9](?:[-a-z0-9]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{0,62}$/);
  requireThat(new URL(publicURL).origin === publicURL && !publicURL.endsWith('-'), 'configuration-REVIEWPLAN_PUBLIC_URL', 503);
  const appID = integer(env, 'GITHUB_APP_ID', 0, 1, Number.MAX_SAFE_INTEGER);
  const clientID = configured(env, 'GITHUB_CLIENT_ID', /^[A-Za-z0-9._-]{1,128}$/);
  const appSlug = configured(env, 'GITHUB_APP_SLUG', /^[A-Za-z0-9_-]{1,100}$/);
  requireThat(![appSlug, clientID].some(value => /^(?:gh[pohusr]_|github_pat_)/.test(value)),
    'configuration-public-id', 503);
  const clientSecret = injected(env, 'GITHUB_CLIENT_SECRET', /^[!-~]{16,1024}$/);
  const webhookSecret = injected(env, 'GITHUB_WEBHOOK_SECRET', /^[!-~]{32,1024}$/);
  const readKey = key => {
    const value = injected(env, key, /^[a-zA-Z0-9+/]{43}=$/);
    const bytes = Buffer.from(value, 'base64');
    requireThat(bytes.length === 32 && bytes.toString('base64') === value, 'configuration-' + key, 503);
    return bytes;
  };
  const storageKey = readKey('REVIEWPLAN_STORAGE_KEY');
  const previousKey = env.REVIEWPLAN_PREVIOUS_KEY || env.REVIEWPLAN_PREVIOUS_KEY_FILE
    ? readKey('REVIEWPLAN_PREVIOUS_KEY') : undefined;
  const secrets = [clientSecret, webhookSecret, storageKey.toString('base64')];
  if (previousKey) secrets.push(previousKey.toString('base64'));
  requireThat(new Set(secrets).size === secrets.length, 'configuration-secrets', 503);
  const state = configured(env, 'REVIEWPLAN_STATE_DIR', /^\/[^\x00-\x1f]+$/);
  requireThat(!state.split('/').includes('..'), 'configuration-REVIEWPLAN_STATE_DIR', 503);
  const events = env.REVIEWPLAN_EVENTS_ENABLED || 'true';
  requireThat(['true', 'false'].includes(events), 'configuration-REVIEWPLAN_EVENTS_ENABLED', 503);
  return {
    publicURL, callback: publicURL + CALLBACK_PATH, appID, clientID, appSlug, clientSecret,
    webhookSecret, storageKey, previousKey, state, events: events === 'true',
    identity: digest([appID, clientID, appSlug, publicURL, 'browser-broker-v1'].join('\n')),
    transactionTTL: integer(env, 'REVIEWPLAN_TRANSACTION_TTL', 600, 60, 600),
    sessionTTL: integer(env, 'REVIEWPLAN_SESSION_TTL', 90 * 86400, 3600, 180 * 86400),
    recoveryTTL: integer(env, 'REVIEWPLAN_RECOVERY_TTL', 900, 60, 3600),
    subscriptionTTL: integer(env, 'REVIEWPLAN_SUBSCRIPTION_TTL', 600, 60, 900),
    replayTTL: integer(env, 'REVIEWPLAN_REPLAY_TTL', 300, 30, 900),
    deliveryTTL: integer(env, 'REVIEWPLAN_DELIVERY_TTL', 7 * 86400, 3600, 30 * 86400),
    hookBytes: integer(env, 'REVIEWPLAN_WEBHOOK_BYTES', 5 * 1024 * 1024, 1024, 25 * 1024 * 1024),
  };
}
