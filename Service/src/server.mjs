import { X509Certificate } from 'node:crypto';
import { isAbsolute } from 'node:path';
import { isIP } from 'node:net';
import { createSecureContext } from 'node:tls';
import { Broker, createListener } from './broker.mjs';
import { Problem, configuration, mountedBytes, requireThat } from './core.mjs';

const env = process.env;
const status = message => process.stdout.write(JSON.stringify(message) + '\n');
const issue = error => error instanceof Problem ? error.tag : 'startup-failed';

function tls() {
  const cert = env.REVIEWPLAN_TLS_CERT_FILE;
  const key = env.REVIEWPLAN_TLS_KEY_FILE;
  requireThat(cert && key && isAbsolute(cert) && isAbsolute(key), 'configuration-tls', 503);
  try {
    const credentials = { cert: mountedBytes(cert, 1 << 20), key: mountedBytes(key, 1 << 20) };
    createSecureContext(credentials);
    return credentials;
  } catch { throw new Problem(503, 'configuration-tls'); }
}

async function run() {
  process.umask(0o077);
  const check = process.argv.includes('--check');
  const host = env.REVIEWPLAN_LISTEN_HOST || '127.0.0.1';
  const port = Number(env.REVIEWPLAN_LISTEN_PORT || '8443');
  requireThat(isIP(host) && Number.isInteger(port) && port >= 1 && port <= 65535, 'configuration-listen', 503);
  const credentials = tls();
  const leaf = new X509Certificate(credentials.cert);
  const validCertificate = () => leaf.validFromDate.getTime() <= Date.now() && Date.now() < leaf.validToDate.getTime();
  requireThat(validCertificate(), 'configuration-tls-validity', 503);
  let broker, ready = false;
  try {
    const config = configuration(env);
    requireThat(leaf.checkHost(new URL(config.publicURL).hostname, { subject: 'never' }),
      'configuration-tls-host', 503);
    broker = new Broker(config, { validCertificate });
    // A backlog can temporarily fail readiness, but the worker must still
    // start to recover persisted retries after a previous storage outage.
    ready = broker.ready();
    if (check) requireThat(ready, 'queue-unavailable', 503);
  } catch (error) {
    broker?.close();
    broker = undefined;
    if (check) throw error;
    status({ status: 'unavailable', reason: issue(error) });
  }

  if (check) {
    broker.close();
    status({ status: 'ready' });
    return;
  }
  broker?.start();
  const listener = createListener(credentials, broker, env.REVIEWPLAN_LOG_LEVEL === 'silent' ? undefined : status);
  listener.on('error', () => {
    status({ status: 'listen-failed' });
    process.exitCode = 1;
    broker?.close();
  });
  listener.listen(port, host, () => status({ status: 'listening', ready }));
  let closing = false;
  function shutdown() {
    if (closing) return;
    closing = true;
    broker?.events.close();
    listener.close(() => broker?.close());
    setTimeout(() => listener.closeAllConnections(), 5000).unref();
  }
  process.once('SIGTERM', shutdown);
  process.once('SIGINT', shutdown);
}

run().catch(error => {
  status({ status: 'unavailable', reason: issue(error) });
  process.exitCode = 1;
});
