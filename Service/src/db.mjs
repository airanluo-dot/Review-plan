import { DatabaseSync } from 'node:sqlite';
import { closeSync, constants, lstatSync, mkdirSync, openSync, readFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { Boxes, Problem, digest, requireThat } from './core.mjs';

function owned(attributes, mode) {
  return attributes && (attributes.mode & 0o777) === mode &&
    (typeof process.getuid !== 'function' || attributes.uid === process.getuid());
}

function securePath(directory, path, allowMissing = false) {
  const dir = lstatSync(directory);
  requireThat(dir.isDirectory() && owned(dir, 0o700), 'storage-permissions', 503);
  const exists = Boolean(lstatSync(path, { throwIfNoEntry: false }));
  for (const file of [path, path + '-shm', path + '-wal', path + '-journal']) {
    const stat = lstatSync(file, { throwIfNoEntry: false });
    if (!stat && (allowMissing || file !== path)) continue;
    // lstat also sees dangling links. A multiply linked database could leave
    // protected contents reachable outside the private deployment directory.
    requireThat(exists && stat?.isFile() && stat.nlink === 1 && owned(stat, 0o600), 'storage-permissions', 503);
  }
}

export class Database {
  constructor(config, now = () => Math.floor(Date.now() / 1000)) {
    this.config = config;
    this.now = now;
    this.boxes = new Boxes(config.storageKey, config.previousKey);
    this.directory = resolve(config.state);
    mkdirSync(this.directory, { mode: 0o700, recursive: true });
    const path = this.path = join(this.directory, 'reviewplan.sqlite');
    securePath(this.directory, path, true);
    // Make private permissions independent of the caller's umask, including
    // embedded and test users of Broker that don't execute server.mjs.
    try {
      const fd = openSync(path, constants.O_CREAT | constants.O_EXCL | constants.O_RDWR | constants.O_NOFOLLOW, 0o600);
      closeSync(fd);
    } catch (error) {
      if (error.code !== 'EEXIST') throw error;
    }
    this.verifyFiles();
    const file = lstatSync(path);
    this.fileIdentity = [file.dev, file.ino];
    const db = this.connection = new DatabaseSync(path, { allowExtension: false });
    try {
      db.exec('PRAGMA foreign_keys=ON; PRAGMA busy_timeout=2000; PRAGMA journal_mode=WAL;'
        + ' PRAGMA synchronous=FULL; PRAGMA secure_delete=ON; PRAGMA trusted_schema=OFF;');
      this.atomic(() => {
        const { user_version: version } = this.get('PRAGMA user_version');
        requireThat(version >= 0 && version <= 3, 'unsupported-db-schema', 503);
        for (let step = version + 1; step <= 3; step += 1) {
          const migration = '../migrations/' + String(step).padStart(3, '0') + '.sql';
          db.exec(readFileSync(new URL(migration, import.meta.url), 'utf8'));
        }
        const existing = this.get('SELECT * FROM deployment WHERE singleton=1');
        if (existing) {
          requireThat(existing.identity === config.identity, 'registration-changed', 503);
          requireThat(this.boxes.open('deployment', existing.key_check) === config.identity,
            'storage-unavailable', 503);
        }
        this.run(`INSERT INTO deployment(singleton,identity,key_check) VALUES(1, ?, ?)
                  ON CONFLICT(singleton) DO UPDATE SET key_check=excluded.key_check`,
          config.identity, this.boxes.seal('deployment', config.identity));
        if (!config.events) this.run('DELETE FROM channels');
      });
      this.cleanup();
    } catch (error) {
      db.close();
      throw error;
    }
  }

  verifyFiles() {
    securePath(this.directory, this.path);
    if (this.fileIdentity) {
      const stat = lstatSync(this.path);
      requireThat(stat.dev === this.fileIdentity[0] && stat.ino === this.fileIdentity[1], 'storage-changed', 503);
    }
  }

  get(sql, ...args) { return this.connection.prepare(sql).get(...args); }
  all(sql, ...args) { return this.connection.prepare(sql).all(...args); }
  run(sql, ...args) {
    if (!this.connection.isTransaction) this.verifyFiles();
    return this.connection.prepare(sql).run(...args);
  }
  atomic(operation) {
    // No awaits inside transactions. External requests use a durable reservation
    // and a second conditional transaction to commit their result.
    this.verifyFiles();
    this.connection.exec('BEGIN IMMEDIATE');
    try {
      const value = operation();
      if (value instanceof Promise) throw new Problem(503, 'storage-unavailable');
      this.connection.exec('COMMIT');
      return value;
    } catch (error) {
      if (this.connection.isTransaction) this.connection.exec('ROLLBACK');
      throw error;
    }
  }

  scopeEpoch() { return this.get('SELECT scope_epoch FROM deployment').scope_epoch; }
  invalidate(scope) {
    this.run('UPDATE deployment SET scope_epoch=scope_epoch+1');
    this.run('INSERT OR REPLACE INTO invalidations(scope_hash, epoch, expires) VALUES(?,?,?)',
      digest(scope), this.scopeEpoch(), this.now() + (scope.startsWith('channel:') ? 120 : this.config.deliveryTTL));
  }

  changedSince(epoch, scopes) {
    if (this.scopeEpoch() === epoch) return false;
    const names = [...new Set(scopes.map(digest))];
    const placeholders = names.map(() => '?').join(',');
    return Boolean(this.get('SELECT 1 FROM invalidations WHERE epoch>? AND scope_hash IN ('
      + placeholders + ') LIMIT 1', epoch, ...names));
  }

  session(sid) {
    const row = this.get('SELECT * FROM sessions WHERE sid=? AND expires>?', sid, this.now());
    requireThat(row, 'reauthorization-required', 401);
    return row;
  }

  revoke(sid) { this.run('DELETE FROM sessions WHERE sid=?', sid); }

  cleanup() {
    this.verifyFiles();
    const now = this.now();
    this.atomic(() => {
      this.run('DELETE FROM invalidations WHERE expires<=?', now);
      this.run('DELETE FROM transactions WHERE expires<=?', now);
      this.run('DELETE FROM used_codes WHERE expires<=?', now);
      this.run('DELETE FROM sessions WHERE expires<=?', now);
      // A lost refresh between reservation and sealed response is ambiguous.
      // Never try a second grant using the same token, even across a restart.
      this.run(`DELETE FROM sessions WHERE sid IN
                (SELECT sid FROM rotations WHERE phase='working' AND deadline<=?)`, now);
      this.run(`UPDATE rotations SET response_box=NULL, old_hash='', phase='expired' WHERE phase='ready' AND deadline<=?`, now);
      this.run('DELETE FROM channels WHERE expires<=?', now);
      this.run('DELETE FROM notifications WHERE created<=?', now - this.config.replayTTL);
      this.run(`DELETE FROM deliveries WHERE received<=? AND phase='done'`, now - this.config.deliveryTTL);
    });
  }

  check() {
    this.atomic(() => {
      this.run('UPDATE deployment SET probe=1-probe');
      this.get('SELECT phase FROM deliveries LIMIT 1');
      this.get('SELECT event FROM notifications LIMIT 1');
    });
  }

  close() { this.connection.close(); }
}
