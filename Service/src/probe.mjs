import { get } from 'node:https';

// Connect locally but validate the certificate using the registered hostname.
// NODE_EXTRA_CA_CERTS can add a trusted private CA without disabling verification.
try {
  const hostname = new URL(process.env.REVIEWPLAN_PUBLIC_URL).hostname;
  const host = process.env.REVIEWPLAN_LISTEN_HOST || '127.0.0.1';
  const request = get({
    hostname: host === '0.0.0.0' ? '127.0.0.1' : host === '::' ? '::1' : host,
    servername: hostname, headers: { Host: hostname },
    port: Number(process.env.REVIEWPLAN_LISTEN_PORT || '8443'),
    path: '/readyz', agent: false, timeout: 5000,
  }, response => {
    response.resume();
    process.exitCode = response.statusCode === 200 ? 0 : 1;
  });
  request.once('timeout', () => request.destroy());
  request.once('error', () => { process.exitCode = 1; });
} catch { process.exitCode = 1; }
