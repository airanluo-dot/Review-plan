// Loaded only by the fault tests via node --import. This file is excluded from
// the image. The unmodified server entry point still terminates real TLS and
// uses its normal SQLite migrations. No outbound network transport exists here.
if (!process.send || process.env.REVIEWPLAN_PUBLIC_URL !== 'https://broker.example.invalid') {
  throw new Error('This fixture requires an isolated test child.');
}
const clock = Date.now;
const offset = Number(process.env.REVIEWPLAN_FIXTURE_SECONDS ?? 0);
Date.now = () => clock() + offset * 1000;

let sequence = 0;
const waiting = new Map();
process.on('message', result => {
  const pending = waiting.get(result.id);
  if (!pending) return;
  waiting.delete(result.id);
  pending.finish();
  if (result.failure) pending.reject(new TypeError('isolated provider failure'));
  else pending.resolve(new Response(result.data, { status: result.status, headers: result.headers }));
});
process.channel.unref();
globalThis.fetch = (url, options) => new Promise((resolve, reject) => {
  const id = ++sequence;
  function abort() {
    waiting.delete(id);
    reject(new DOMException('aborted', 'AbortError'));
  }
  if (options.signal.aborted) return abort();
  options.signal.addEventListener('abort', abort, { once: true });
  waiting.set(id, { resolve, reject, finish: () => options.signal.removeEventListener('abort', abort) });
  const { method, headers, redirect, credentials, body } = options;
  process.send({ id, url, method, headers, redirect, credentials, form: body?.toString() });
});
