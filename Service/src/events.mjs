import { randomUUID } from 'node:crypto';
import { setTimeout as delay } from 'node:timers/promises';
import { digest, equal, positiveID, record, requireThat, uuid, validBranch, validToken } from './core.mjs';

const purpose = (sid, channel, epoch) => `subscription:${sid}:${channel}:${epoch}`;
const allowed = ok => requireThat(ok, 'scope-denied', 403);
const resync = 'data: {"kind":"resync-required"}\n\n';

function targets(raw) {
  requireThat(Array.isArray(raw) && raw.length > 0 && raw.length <= 64);
  const seen = new Set();
  const entries = raw.map(item => {
    record(item, ['installationID', 'repositoryID', 'branch']);
    const { installationID: installation, repositoryID: repo, branch } = item;
    requireThat(positiveID(installation) && positiveID(repo) && validBranch(branch));
    const name = `${installation}/${repo}/${branch}`;
    requireThat(!seen.has(name));
    seen.add(name);
    return { installation, repo, ref: 'refs/heads/' + branch };
  });
  return { entries, binding: digest(JSON.stringify([...seen].sort())) };
}

export class Events {
  constructor(db, github) {
    this.db = db;
    this.github = github;
    this.live = new Map();
  }

  close() {
    for (const stop of this.live.values()) stop();
  }

  remove(sid, channel) {
    this.db.atomic(() => {
      this.db.invalidate('channel:' + sid + ':' + channel);
      this.db.run('DELETE FROM channels WHERE sid=? AND channel=?', sid, channel);
    });
  }

  async subscribe(sid, channel, body) {
    requireThat(this.db.config.events, 'events-disabled', 503);
    record(body, ['accessToken', 'subscriptions']);
    const { entries, binding } = targets(body.subscriptions);
    const token = body.accessToken;
    const revocation = this.db.scopeEpoch();
    const original = this.db.session(sid);
    const scopes = ['user:' + original.user_id, 'channel:' + sid + ':' + channel,
      ...entries.flatMap(item => ['installation:' + item.installation, 'repository:' + item.repo])];
    const existing = this.db.get('SELECT epoch FROM channels WHERE sid=? AND channel=?', sid, channel);
    const stillValid = () => {
      const device = this.db.session(sid);
      allowed(validToken(token) && device.access_expires > this.db.now()
        && device.generation === original.generation && equal(digest(token), device.access_hash)
        && !this.db.changedSince(revocation, scopes));
    };
    stillValid();
    try {
      await this.github.authorize(original.user_id, token, entries, { checkBranch: true, stillValid });
    } catch (error) {
      if (existing && error.status === 403) {
        this.db.run('DELETE FROM channels WHERE sid=? AND channel=? AND epoch=?', sid, channel, existing.epoch);
      }
      throw error;
    }
    const epoch = randomUUID();
    const box = this.db.boxes.seal(purpose(sid, channel, epoch), token);
    this.db.atomic(() => {
      stillValid();
      this.db.run('UPDATE sessions SET identity_epoch=? WHERE sid=?', this.db.scopeEpoch(), sid);
      const expires = Math.min(original.expires, original.access_expires, this.db.now() + this.db.config.subscriptionTTL);
      const old = this.db.get('SELECT * FROM channels WHERE sid=? AND channel=?', sid, channel);
      if (existing) allowed(old?.epoch === existing.epoch);
      if (old?.binding === binding && old.expires > this.db.now()) {
        this.db.run('UPDATE channels SET expires=?,token_box=?,epoch=? WHERE sid=? AND channel=?',
          expires, box, epoch, sid, channel);
        return;
      }
      allowed(!old || old.epoch === existing?.epoch);
      this.db.run('DELETE FROM channels WHERE sid=? AND channel=?', sid, channel);
      allowed(this.db.get('SELECT count(*) AS n FROM channels WHERE sid=?', sid).n < 64);
      this.db.run('INSERT INTO channels(sid,channel,binding,epoch,token_box,expires) VALUES(?,?,?,?,?,?)',
        sid, channel, binding, epoch, box, expires);
      for (const sub of entries) {
        this.db.run('INSERT INTO subscriptions(sid,channel,installation,repo,ref) VALUES(?,?,?,?,?)',
          sid, channel, sub.installation, sub.repo, sub.ref);
      }
    });
  }

  channel(sid, channel) {
    const row = this.db.get(`SELECT c.*,s.user_id,s.access_hash FROM channels c JOIN sessions s USING(sid)
       WHERE c.sid=? AND c.channel=? AND c.expires>? AND s.expires>? AND s.access_expires>?`,
    sid, channel, this.db.now(), this.db.now(), this.db.now());
    allowed(row);
    return row;
  }

  open(sid, channel, lastEventID) {
    const { epoch } = this.channel(sid, channel);
    let position = 0;
    let gap = false;
    if (lastEventID !== undefined) {
      const last = this.db.get(`SELECT seq FROM notifications WHERE sid=? AND channel=? AND event=? AND created>?`,
        sid, channel, uuid(lastEventID), this.db.now() - this.db.config.replayTTL);
      gap = !last;
      position = last?.seq ?? 0;
    }
    return { sid, channel, epoch, position, gap };
  }

  async next(stream, signal) {
    const { sid, channel, epoch, position } = stream;
    const access = this.channel(sid, channel);
    allowed(access.epoch === epoch);
    const discarded = this.db.get(
      'SELECT max(seq) AS dropped FROM notifications WHERE sid=? AND channel=? AND created<=?',
      sid, channel, this.db.now() - this.db.config.replayTTL).dropped;
    const oldestPosition = Math.max(access.dropped_seq, discarded ?? 0);
    const pending = this.db.all(`SELECT * FROM notifications WHERE sid=? AND channel=? AND seq>?
      AND created>? ORDER BY seq LIMIT 128`, sid, channel, position, this.db.now() - this.db.config.replayTTL);
    const gap = stream.gap || position < oldestPosition;
    if (!pending.length && !gap) return '';
    const latestAtRead = Math.max(position, oldestPosition, pending.at(-1)?.seq ?? 0);
    const token = this.db.boxes.open(purpose(sid, channel, epoch), access.token_box);
    const stillValid = () => {
      signal?.throwIfAborted();
      const current = this.channel(sid, channel);
      allowed(current.epoch === epoch && equal(digest(token), current.access_hash));
    };
    const latest = new Map();
    for (const item of pending) latest.set(`${item.installation}/${item.repo}/${item.ref}`, item);
    const batch = gap
      ? this.db.all('SELECT installation,repo,ref FROM subscriptions WHERE sid=? AND channel=?', sid, channel)
      : [...latest.values()].sort((a, b) => a.seq - b.seq);
    allowed(batch.length > 0);
    try {
      // Replay, live notifications and coalesced pushes all use fresh GitHub
      // access checks. Permissions can change while those requests are in flight.
      await this.github.authorize(access.user_id, token, batch, { stillValid, signal });
      stillValid();
    } catch (error) {
      if (error.status === 403) {
        this.db.run('DELETE FROM channels WHERE sid=? AND channel=? AND epoch=?', sid, channel, epoch);
      }
      throw error;
    }
    if (gap) {
      stream.position = latestAtRead;
      stream.gap = false;
      return resync;
    }
    stream.position = batch.at(-1).seq;
    return batch.map(item => {
      const json = JSON.stringify({ kind: 'changed', repositoryID: item.repo, ref: item.ref });
      return `id: ${item.event}\ndata: ${json}\n\n`;
    }).join('');
  }

  async stream(sid, channel, lastEventID, response) {
    const stream = this.open(sid, channel, lastEventID);
    const key = stream.epoch;
    requireThat(!this.live.has(key), 'channel-busy', 409);
    const controller = new AbortController();
    const stop = () => {
      controller.abort();
      if (!response.destroyed && !response.writableEnded) response.end();
    };
    this.live.set(key, stop);
    response.once('close', stop);
    let heartbeat = this.db.now() + 15;
    // A provider check may be slow. Expiry, explicit revocation and closing a
    // Mac window must stop the socket even while that request is still pending.
    const monitor = setInterval(() => {
      try {
        if (this.channel(sid, channel).epoch !== key) return stop();
        if (this.db.now() >= heartbeat) {
          if (!response.write(': heartbeat\n\n')) return stop();
          heartbeat = this.db.now() + 15;
        }
      } catch { stop(); }
    }, 1000);
    monitor.unref();
    let retry = 2;
    let nextAttempt = 0;
    try {
      response.writeHead(200, {
        'Content-Type': 'text/event-stream; charset=utf-8',
        'X-Accel-Buffering': 'no',
      });
      response.write(': ReviewPlan\n\n');
      while (!controller.signal.aborted && !response.destroyed && !response.writableEnded) {
        if (this.channel(sid, channel).epoch !== key) break;
        if (this.db.now() >= nextAttempt) {
          try {
            const frames = await this.next(stream, controller.signal);
            if (frames && (controller.signal.aborted || response.destroyed || this.channel(sid, channel).epoch !== key
                || !response.write(frames))) break;
            retry = 2;
          } catch (error) {
            if (controller.signal.aborted || ![429, 503].includes(error.status)) break;
            nextAttempt = this.db.now() + Math.max(retry, error.delay ?? 0);
            retry = Math.min(120, retry * 2);
          }
        }
        await delay(1000, undefined, { signal: controller.signal });
      }
    } catch (error) {
      if (!controller.signal.aborted) throw error;
    } finally {
      clearInterval(monitor);
      this.live.delete(key);
      stop();
    }
  }
}
