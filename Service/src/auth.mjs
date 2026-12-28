import { randomUUID } from 'node:crypto';
import { MAC_CALLBACK, Problem, digest, equal, opaque, record, requireThat, secret, uuid, validToken } from './core.mjs';

function challenge(verifier) {
  requireThat(opaque(verifier), 'invalid-transaction');
  return digest(verifier);
}

function packet(grant, session, generation, issued, sessionExpiresAt) {
  return {
    session, generation, sessionExpiresAt, userID: grant.userID, login: grant.login,
    accessToken: grant.accessToken, refreshToken: grant.refreshToken,
    expiresAt: issued + grant.lifetime, refreshExpiresAt: issued + grant.refreshLifetime,
  };
}

const reconnect = () => new Problem(401, 'reauthorization-required');
const recoveryPurpose = (sid, generation, operation) => `refresh:${sid}:${generation}:${operation}`;

export class Authorization {
  constructor(db, github) {
    this.db = db;
    this.github = github;
    this.config = db.config;
  }

  start(body) {
    record(body, ['clientID', 'callback', 'challenge']);
    requireThat(body.clientID === this.config.clientID && body.callback === 'reviewplan-mac'
      && opaque(body.challenge), 'invalid-transaction');
    const transactionID = randomUUID();
    const state = secret();
    const expiresAt = this.db.now() + this.config.transactionTTL;
    this.db.run('INSERT INTO transactions(id,state_hash,challenge,expires) VALUES(?,?,?,?)',
      transactionID, digest(state), body.challenge, expiresAt);
    const url = new URL('https://github.com/login/oauth/authorize');
    url.search = new URLSearchParams({
      client_id: this.config.clientID, state, redirect_uri: this.config.callback,
      scope: 'offline_access', code_challenge: body.challenge, code_challenge_method: 'S256',
      prompt: 'select_account',
    });
    return { transactionID, state, expiresAt, authorizationURL: url.href };
  }

  callback(query) {
    const state = query.get('state');
    const code = query.get('code');
    const denied = query.get('error') === 'access_denied';
    requireThat([...query.keys()].every(k => query.getAll(k).length === 1)
      && opaque(state) && (denied ? code === null : validToken(code) && !query.has('error')),
    'invalid-transaction');
    return this.db.atomic(() => {
      const now = this.db.now();
      const row = this.db.get(`SELECT id FROM transactions WHERE state_hash=? AND ticket_hash IS NULL AND expires>?`,
        digest(state), now);
      requireThat(row, 'invalid-transaction');
      if (!denied) {
        // Track replay of a code across two independently valid transactions.
        const inserted = this.db.run('INSERT OR IGNORE INTO used_codes(code_hash,expires) VALUES(?,?)',
          digest(code), now + 600);
        requireThat(inserted.changes === 1, 'invalid-transaction');
      }
      const ticket = secret();
      this.db.run('UPDATE transactions SET ticket_hash=?,code_box=?,denied=? WHERE id=?',
        digest(ticket), denied ? null : this.db.boxes.seal('code:' + row.id, code), Number(denied), row.id);
      return MAC_CALLBACK + '?' + new URLSearchParams({ transactionID: row.id, ticket });
    });
  }

  cancel(body) {
    record(body, ['transactionID', 'verifier']);
    const id = uuid(body.transactionID);
    const expected = challenge(body.verifier);
    this.db.run('DELETE FROM transactions WHERE id=? AND challenge=?', id, expected);
  }

  async redeem(body) {
    record(body, ['transactionID', 'ticket', 'verifier']);
    const id = uuid(body.transactionID);
    requireThat(opaque(body.ticket), 'invalid-ticket');
    const expected = challenge(body.verifier);
    const epoch = this.db.scopeEpoch();
    const row = this.db.atomic(() => {
      const row = this.db.get('SELECT * FROM transactions WHERE id=? AND expires>?', id, this.db.now());
      requireThat(row && equal(row.ticket_hash, digest(body.ticket)) && equal(row.challenge, expected),
        'invalid-ticket');
      this.db.run('DELETE FROM transactions WHERE id=?', id);
      return row;
    });
    if (row.denied) throw new Problem(400, 'authorization-denied');
    const code = this.db.boxes.open('code:' + id, row.code_box);
    const issued = this.db.now();
    const grant = await this.github.grant('exchange', code, body.verifier);
    const session = secret();
    const bundle = packet(grant, session, 0, issued, issued + this.config.sessionTTL);
    this.db.atomic(() => {
      requireThat(!this.db.changedSince(epoch, ['user:' + grant.userID])
        && Math.min(bundle.expiresAt, bundle.refreshExpiresAt,
        bundle.sessionExpiresAt) > this.db.now(), 'reauthorization-required', 401);
      this.db.run(`INSERT INTO sessions(sid,user_id,generation,access_hash,refresh_hash,
        expires,access_expires,refresh_expires,identity_epoch) VALUES(?,?,0,?,?,?,?,?,?)`,
      digest(session), grant.userID, digest(grant.accessToken), digest(grant.refreshToken),
      bundle.sessionExpiresAt, bundle.expiresAt, bundle.refreshExpiresAt, this.db.scopeEpoch());
    });
    return bundle;
  }

  async refresh(session, body) {
    record(body, ['operationID', 'generation', 'refreshToken']);
    const operation = uuid(body.operationID);
    const generation = body.generation;
    requireThat(Number.isSafeInteger(generation) && generation >= 0 && validToken(body.refreshToken));
    const sid = digest(session);
    const oldHash = digest(body.refreshToken);
    const purpose = recoveryPurpose(sid, generation, operation);
    const issued = this.db.now();
    const epoch = this.db.scopeEpoch();
    const reservation = this.db.atomic(() => {
      const device = this.db.session(sid);
      const previous = this.db.get('SELECT * FROM rotations WHERE sid=? AND operation=?', sid, operation);
      if (previous) {
        if (generation !== previous.generation || !equal(previous.old_hash, oldHash)
            || previous.deadline <= issued) throw reconnect();
        if (previous.phase === 'working') throw new Problem(409, 'refresh-in-progress', 2);
        if (previous.phase !== 'ready' || device.generation !== generation + 1) throw reconnect();
        const recovered = this.db.boxes.open(purpose, previous.response_box);
        if (recovered.userID !== device.user_id || recovered.generation !== device.generation
            || !equal(digest(recovered.session), sid)
            || Math.min(recovered.expiresAt, recovered.refreshExpiresAt, recovered.sessionExpiresAt) <= issued) throw reconnect();
        return { recovered, check: this.db.changedSince(device.identity_epoch, ['user:' + device.user_id]) };
      }
      if (device.generation !== generation || !equal(device.refresh_hash, oldHash)
          || device.refresh_expires <= issued) throw reconnect();
      const active = this.db.get('SELECT deadline FROM rotations WHERE sid=? AND generation=?', sid, generation);
      if (active && active.deadline > issued) throw new Problem(409, 'refresh-in-progress', 2);
      if (active) throw reconnect();
      this.db.run(`INSERT INTO rotations(sid,generation,operation,old_hash,phase,deadline)
                    VALUES(?,?,?,?,'working',?)`, sid, generation, operation, oldHash, issued + 45);
      return { device };
    });
    if (reservation.recovered) {
      const { recovered, check } = reservation;
      if (!check) return recovered;
      // A previously seen, signed revocation body with a new delivery ID
      // cannot distinguish a replay from a second real revocation. Revalidate
      // the sealed pair, without consuming another refresh grant.
      try {
        const identity = await this.github.identity(recovered.accessToken, AbortSignal.timeout(10_000));
        requireThat(identity.id === recovered.userID, 'scope-denied', 403);
      } catch (error) {
        if (error.status !== 403) throw error;
        this.db.revoke(sid);
        throw reconnect();
      }
      return this.db.atomic(() => {
        const current = this.db.session(sid);
        if (this.db.changedSince(epoch, ['user:' + current.user_id])
            || recovered.generation !== current.generation
            || Math.min(recovered.expiresAt, recovered.refreshExpiresAt, recovered.sessionExpiresAt) <= this.db.now()
            || !this.db.get("SELECT 1 FROM rotations WHERE sid=? AND generation=? AND operation=? AND phase='ready' AND deadline>?",
              sid, generation, operation, this.db.now())) throw reconnect();
        this.db.run('UPDATE sessions SET identity_epoch=? WHERE sid=?', this.db.scopeEpoch(), sid);
        return recovered;
      });
    }

    try {
      // After the reservation, a timeout may mean that GitHub already rotated.
      // In that window reauthorization is the only safe recovery.
      const grant = await this.github.grant('refresh', body.refreshToken);
      const old = reservation.device;
      if (grant.userID !== old.user_id || equal(digest(grant.refreshToken), oldHash)
          || equal(digest(grant.accessToken), old.access_hash)) throw reconnect();
      const bundle = packet(grant, session, generation + 1, issued, old.expires);
      const box = this.db.boxes.seal(purpose, bundle);
      this.db.atomic(() => {
        const now = this.db.now();
        const current = this.db.session(sid);
        if (current.user_id !== old.user_id || current.generation !== generation
            || this.db.changedSince(epoch, ['user:' + old.user_id]) || Math.min(bundle.expiresAt, bundle.refreshExpiresAt) <= now) throw reconnect();
        const saved = this.db.run(`UPDATE rotations SET phase='ready',response_box=?,deadline=?
          WHERE sid=? AND generation=? AND operation=? AND phase='working' AND deadline>?`,
        box, now + this.config.recoveryTTL, sid, generation, operation, now);
        if (saved.changes !== 1) throw reconnect();
        this.db.run(`UPDATE sessions SET generation=?,access_hash=?,refresh_hash=?,access_expires=?,refresh_expires=?,identity_epoch=?
          WHERE sid=?`, bundle.generation, digest(bundle.accessToken), digest(bundle.refreshToken),
        bundle.expiresAt, bundle.refreshExpiresAt, this.db.scopeEpoch(), sid);
        this.db.run(`UPDATE rotations SET phase='expired',response_box=NULL,old_hash=''
          WHERE sid=? AND generation<? AND phase='ready'`, sid, generation);
        this.db.run('DELETE FROM channels WHERE sid=?', sid);
      });
      return bundle;
    } catch {
      this.db.revoke(sid);
      throw reconnect();
    }
  }

  acknowledge(sid, body) {
    record(body, ['operationID', 'generation']);
    const operation = uuid(body.operationID);
    const generation = body.generation;
    this.db.atomic(() => {
      const device = this.db.session(sid);
      requireThat(device.generation === generation, 'invalid-operation', 409);
      const change = this.db.run(`UPDATE rotations SET phase='acknowledged',response_box=NULL,old_hash=''
        WHERE sid=? AND generation=? AND operation=? AND phase IN ('ready','acknowledged','expired')`,
      sid, generation - 1, operation);
      requireThat(change.changes === 1, 'invalid-operation', 409);
    });
  }
}
