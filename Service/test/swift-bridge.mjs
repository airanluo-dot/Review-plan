// Test adapter only. Swift URLProtocol hands actual Mac-generated requests to
// a local CA-verified HTTPS listener. Every GitHub call ends in OfflineGitHub.
// Stdin/stdout are private process pipes, never an HTTP development mode.
import { createInterface } from 'node:readline';
import { secret } from '../src/core.mjs';
import { fixture } from './support.mjs';

let cleanup;
const f = fixture({ after: fn => { cleanup = fn; } });
f.now = Math.floor(Date.now() / 1000);
const { call } = await f.listen();
const input = createInterface({ input: process.stdin, crlfDelay: Infinity });

async function send(message) {
  const url = new URL(message.url);
  if (url.origin === 'https://github.com' && url.pathname === '/login/oauth/authorize') {
    const state = url.searchParams.get('state');
    const query = new URLSearchParams(message.deny ? { state, error: 'access_denied' } : { state, code: secret() });
    const result = await call('GET', '/v1/auth/github/callback?' + query);
    if (result.status !== 303) throw new Error('no callback');
    return { status: 303, callback: result.headers.location };
  }
  const headers = message.headers;
  if (url.origin === 'https://api.github.com' && url.pathname === '/user') {
    const user = f.github.issued.get(headers.authorization?.slice(7));
    if (!user) throw new Error('identity');
    return { status: 200, data: { id: user } };
  }
  if (url.origin !== f.env.REVIEWPLAN_PUBLIC_URL || url.search || url.hash) throw new Error('untrusted route');
  const request = {
    session: headers.authorization?.slice(7),
    channel: headers['x-reviewplan-channel'],
    headers: headers['last-event-id'] ? { 'Last-Event-ID': headers['last-event-id'] } : {},
    data: message.body ? Buffer.from(message.body, 'base64') : undefined,
  };
  if (url.pathname === '/v1/events') {
    const stream = await call('GET', url.pathname, { ...request, stream: true });
    if (stream.statusCode !== 200) throw new Error('not subscribed');
    const hook = f.hook();
    await call('POST', '/v1/github/webhooks', { headers: hook.headers, data: hook.raw });
    let frames = '';
    for await (const chunk of stream) {
      frames += chunk.toString('utf8');
      if (frames.includes('data: ') && frames.endsWith('\n\n')) break;
    }
    stream.destroy();
    return { status: 200, frames };
  }
  const result = await call(message.method, url.pathname, request);
  return { status: result.status, data: result.data };
}

try {
  for await (const line of input) {
    try { process.stdout.write(JSON.stringify(await send(JSON.parse(line))) + '\n'); }
    catch { process.stdout.write('{"status":503}\n'); }
  }
} finally {
  cleanup();
}
