import { createHmac, randomUUID } from 'node:crypto';
import { Problem, digest, equal, json, positiveID, requireThat, text, uuid, validBranch } from './core.mjs';

const matchesOID = value => text(value) && /^(?:[a-f0-9]{40}|[a-f0-9]{64})$/.test(value);

function checkPayload(condition) {
  requireThat(condition, 'invalid-event', 400);
}

// Bind unsigned event headers to the signed body shape. Never retain push
// details, commit messages, sender names, file lists or the raw delivery.
function extract(event, payload, registration) {
  checkPayload(payload && typeof payload === 'object' && !Array.isArray(payload));
  const { action, sender, installation, repository, ref, before, after } = payload;
  if (event === 'github_app_authorization') {
    if (action !== 'revoked') return;
    checkPayload(positiveID(sender?.id) && !installation && !repository && !ref && !before && !after);
    return { kind: 'revoke', userID: sender.id };
  }
  if (!['push', 'repository', 'installation', 'installation_repositories'].includes(event)) return;
  checkPayload(positiveID(installation?.id));
  if (installation.app_id !== undefined) checkPayload(installation.app_id === registration);
  if (event === 'push') {
    checkPayload(!action && positiveID(repository?.id) && text(ref) && matchesOID(before) && matchesOID(after)
      && before.length === after.length && payload.pusher && typeof payload.pusher === 'object');
    if (!ref.startsWith('refs/heads/')) return;
    checkPayload(validBranch(ref.slice('refs/heads/'.length)));
    return { kind: 'hint', installation: installation.id, repo: repository.id, ref };
  }
  checkPayload(!ref && !before && !after && positiveID(sender?.id));
  if (event === 'repository') {
    if (!['deleted', 'renamed', 'transferred', 'archived', 'unarchived', 'privatized', 'publicized',
      'edited', 'visibility_changed'].includes(action)) return;
    checkPayload(positiveID(repository?.id));
    return { kind: action === 'deleted' || action === 'transferred' ? 'remove' : 'hint',
      installation: installation.id, repo: repository.id };
  }
  checkPayload(installation.app_id === registration);
  if (event === 'installation') {
    if (!['suspend', 'deleted', 'new_permissions_accepted', 'unsuspend', 'created'].includes(action)) return;
    return { kind: ['suspend', 'deleted'].includes(action) ? 'clear' : 'hint', installation: installation.id };
  }
  if (!['removed', 'added'].includes(action)) return;
  checkPayload(Array.isArray(payload.repositories_added) && Array.isArray(payload.repositories_removed)
    && ['all', 'selected'].includes(payload.repository_selection)
    && payload.repositories_removed.every(r => positiveID(r?.id)) && payload.repositories_added.every(r => positiveID(r?.id)));
  // Revoke just the channels containing a removed repo when the list is
  // known. Switching "all" to "selected" may provide an empty list. An
  // ambiguous or very large reduction conservatively renews the installation.
  if (action === 'removed' || payload.repositories_removed.length
      || (payload.repository_selection === 'selected' && !payload.repositories_added.length)) {
    const ids = payload.repositories_removed;
    if (ids.length && ids.length <= 128) {
      return { kind: 'remove-set', installation: installation.id, repos: [...new Set(ids.map(item => item.id))] };
    }
    return { kind: 'clear', installation: installation.id };
  }
  return { kind: 'hint', installation: installation.id };
}

export class Webhooks {
  constructor(db) {
    this.db = db;
    this.config = db.config;
  }

  receive(headers, body) {
    requireThat(body.length <= this.config.hookBytes, 'body-too-large', 413);
    const signature = headers['x-hub-signature-256'];
    const expected = 'sha256=' + createHmac('sha256', this.config.webhookSecret).update(body).digest('hex');
    requireThat(equal(signature, expected), 'invalid-signature', 401);
    const app = this.config.appID;
    requireThat(headers['x-github-hook-installation-target-id'] === String(app)
      && ['integration', 'github_app'].includes(headers['x-github-hook-installation-target-type']),
    'registration-mismatch', 403);
    const delivery = uuid(headers['x-github-delivery']);
    const event = headers['x-github-event'];
    requireThat(text(event), 'invalid-event');
    const hint = extract(event, json(body), app);
    if (!hint) return;
    const hash = digest(body);
    const now = this.db.now();
    this.db.atomic(() => {
      const old = this.db.get('SELECT digest FROM deliveries WHERE registration=? AND delivery=?', app, delivery);
      if (old) {
        requireThat(equal(old.digest, hash), 'delivery-mismatch', 409);
        // Failed jobs stay eligible even when GitHub repeats the same delivery.
        this.db.run(`UPDATE deliveries SET due=? WHERE registration=? AND delivery=? AND phase='retry'`,
          now, app, delivery);
        return;
      }
      const replay = this.db.get(`SELECT delivery FROM deliveries WHERE registration=? AND digest=? AND received>?`,
        app, hash, now - (hint.kind === 'hint' ? 60 : this.config.deliveryTTL));
      if (replay && hint.kind === 'hint') return;
      if (replay && this.db.get('SELECT 1 FROM deliveries WHERE registration=? AND digest=? AND received>? LIMIT 1 OFFSET 7',
        app, hash, now - 60)) throw new Problem(429, 'rate-limited', 60);
      const queued = hint.kind === 'hint' && this.config.events;
      this.db.run(`INSERT INTO deliveries(registration,delivery,digest,received,phase,installation,repo,ref,due)
        VALUES(?,?,?,?,?,?,?,?,?)`, app, delivery, hash, now, queued ? 'queued' : 'done',
      queued ? hint.installation : null, queued ? hint.repo ?? null : null, queued ? hint.ref ?? null : null, now);
      // Negative permissions are applied before acknowledging the webhook. A
      // racing create/subscribe operation is fenced by scope_epoch.
      if (hint.kind === 'revoke') {
        this.db.invalidate('user:' + hint.userID);
        if (replay) {
          // Delivery headers are not signed. Stop routing immediately and
          // require fresh GitHub validation before any pair can be recovered.
          this.db.run('DELETE FROM channels WHERE sid IN (SELECT sid FROM sessions WHERE user_id=?)', hint.userID);
        } else {
          this.db.run('DELETE FROM sessions WHERE user_id=?', hint.userID);
        }
      } else if (['clear', 'remove', 'remove-set'].includes(hint.kind)) {
        const removed = hint.repos ?? [hint.repo ?? null];
        for (const repo of removed) {
          this.db.invalidate(repo == null ? 'installation:' + hint.installation : 'repository:' + repo);
          this.db.run(`DELETE FROM channels WHERE (sid,channel) IN (
            SELECT sid,channel FROM subscriptions WHERE installation=? AND (? IS NULL OR repo=?))`,
          hint.installation, repo, repo);
        }
      }
    });
  }

  // Fan-out and completion are committed together, never an "already seen"
  // marker ahead of the actual job. Recheck every recipient again before SSE.
  drain(limit = 64) {
    const now = this.db.now();
    const jobs = this.db.all(`SELECT * FROM deliveries WHERE phase IN ('queued','retry') AND due<=?
      ORDER BY due LIMIT ?`, now, limit);
    for (const job of jobs) {
      try {
        this.db.atomic(() => {
          const claimed = this.db.run(`UPDATE deliveries SET phase='done',installation=NULL,repo=NULL,ref=NULL WHERE registration=? AND delivery=?
            AND phase!='done' AND due<=?`, job.registration, job.delivery, now);
          if (!claimed.changes || job.received + this.config.deliveryTTL <= now) return;
          const recipients = this.db.all(`SELECT s.* FROM subscriptions s JOIN channels c USING(sid,channel)
            WHERE s.installation=? AND (? IS NULL OR s.repo=?) AND (? IS NULL OR s.ref=?) AND c.expires>?`,
          job.installation, job.repo, job.repo, job.ref, job.ref, now);
          for (const sub of recipients) {
            this.db.run(`INSERT INTO notifications(event,sid,channel,installation,repo,ref,created)
              VALUES(?,?,?,?,?,?,?)`, randomUUID(), sub.sid, sub.channel, sub.installation, sub.repo, sub.ref, now);
          }
        });
      } catch {
        this.db.run(`UPDATE deliveries SET phase='retry', attempts=attempts+1,due=?
          WHERE registration=? AND delivery=? AND phase!='done'`,
        now + Math.min(60, 2 ** Math.min(job.attempts + 1, 6)), job.registration, job.delivery);
      }
    }
    return jobs.length;
  }
}
