import { test } from 'node:test';
import { DatabaseSync } from 'node:sqlite';
import { chmodSync, cpSync, globSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import assert from 'node:assert/strict';
import { Database } from '../src/db.mjs';
import { configuration } from '../src/core.mjs';
import { certificate, environment, workspace } from './support.mjs';

const service = fileURLToPath(new URL('../', import.meta.url));

test('a clean runtime tree boots using only files copied by the Dockerfile and the published template keys', t => {
  const dir = workspace();
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const env = environment(dir);
  certificate(env);
  const docker = readFileSync(join(service, 'Dockerfile'), 'utf8');
  const recipe = JSON.parse(readFileSync(join(service, 'package.json'), 'utf8'));
  assert.ok(docker.includes('FROM node:' + recipe.engines.node + '-bookworm-slim@sha256:'));
  assert.match(docker, /@sha256:[0-9a-f]{64}[\r\n]/);
  assert.match(docker, /\nUSER node\n/);
  assert.match(docker, /HEALTHCHECK.*"node", "src\/probe.mjs"/);
  assert.equal(recipe.dependencies, undefined);
  const runtime = join(dir, 'runtime');
  mkdirSync(runtime);
  const copied = [...docker.matchAll(/^COPY --chown=node:node (\S+) (\S+)$/gm)].map(match => match[1]);
  assert.deepEqual(copied, ['package.json', 'src/*.mjs', 'migrations/*.sql']);
  for (const pattern of copied) {
    for (const item of globSync(pattern, { cwd: service })) cpSync(join(service, item), join(runtime, item));
  }
  const example = readFileSync(join(service, '.env.example'), 'utf8');
  const keys = Object.fromEntries(example.split('\n').filter(l => /^[A-Z_]+=/.test(l)).map(l => l.split('=')));
  for (const name of ['GITHUB_CLIENT_SECRET', 'GITHUB_WEBHOOK_SECRET', 'REVIEWPLAN_STORAGE_KEY']) {
    const path = join(dir, name);
    writeFileSync(path, env[name] + '\n', { mode: 0o600 });
    env[name + '_FILE'] = path;
    delete env[name];
  }
  for (const name of Object.keys(env)) assert.ok(Object.hasOwn(keys, name));
  const resolved = { ...keys, ...env };
  const envPath = join(dir, 'broker.env');
  writeFileSync(envPath, Object.entries(resolved).map(([key, value]) => key + '=' + value).join('\n'),
    { mode: 0o600 });
  const check = spawnSync(process.execPath, ['--env-file=' + envPath, 'src/server.mjs', '--check'], {
    cwd: runtime, env: {}, encoding: 'utf8',
  });
  assert.equal(check.status, 0);
  assert.deepEqual(JSON.parse(check.stdout), { status: 'ready' });
  assert.equal(check.stdout.includes(dir), false);
  assert.throws(() => configuration({ ...resolved, GITHUB_APP_ID: '<id>' }));
});

test('database upgrades preserve existing transactions and reject newer database versions', t => {
  const dir = workspace();
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const config = configuration(environment(dir));
  mkdirSync(config.state, { mode: 0o700 });
  const file = join(config.state, 'reviewplan.sqlite');
  const initial = new DatabaseSync(file);
  initial.exec(readFileSync(join(service, 'migrations/001.sql'), 'utf8'));
  initial.exec("INSERT INTO transactions(id,state_hash,challenge,expires) VALUES('example','X','Y',1800000100)");
  initial.close();
  chmodSync(file, 0o600);
  const upgraded = new Database(config, () => 1800000000);
  assert.equal(upgraded.get('PRAGMA user_version').user_version, 3);
  assert.equal(upgraded.get('SELECT id FROM transactions').id, 'example');
  upgraded.connection.exec('PRAGMA user_version = 99');
  upgraded.close();
  assert.throws(() => new Database(config), /unsupported-db-schema/);
  const original = new DatabaseSync(file, { readOnly: true });
  assert.equal(original.prepare('PRAGMA user_version').get().user_version, 99);
  assert.equal(original.prepare('SELECT id FROM transactions').get().id, 'example');
  original.close();
});
