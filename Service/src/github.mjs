import { API_VERSION, Problem, json, positiveID, requireThat, text, validToken } from './core.mjs';

const tokenEndpoint = 'https://github.com/login/oauth/access_token';
const denied = () => new Problem(403, 'scope-denied');
const unavailable = () => new Problem(503, 'github-unavailable');

async function decode(response, limit) {
  if (response.status !== 200) {
    await response.body?.cancel();
    const retry = response.headers.get('retry-after');
    const reset = response.headers.get('x-ratelimit-remaining') === '0'
      ? Number(response.headers.get('x-ratelimit-reset')) : undefined;
    if (response.status === 429 || (response.status === 403 && (retry || reset))) {
      const seconds = retry && /^\d+$/.test(retry) ? Number(retry)
        : Math.ceil((retry ? Date.parse(retry) / 1000 : reset) - Date.now() / 1000);
      throw new Problem(429, 'rate-limited', Number.isFinite(seconds) ? Math.max(1, seconds) : 60);
    }
    if ([401, 403, 404].includes(response.status)) throw denied();
    throw unavailable();
  }
  if (!/^application\/(?:[a-z0-9.+-]+\+)?json(?:;|$)/i.test(response.headers.get('content-type') ?? '')
      || !response.body || Number(response.headers.get('content-length')) > limit) {
    await response.body?.cancel();
    throw unavailable();
  }
  const chunks = [];
  let size = 0;
  for await (const bytes of response.body) {
    size += bytes.length;
    if (size > limit) throw unavailable();
    chunks.push(bytes);
  }
  try { return json(Buffer.concat(chunks)); }
  catch { throw unavailable(); }
}

export class GitHub {
  constructor(config, request = globalThis.fetch) {
    this.config = config;
    this.request = request;
  }

  async send(url, options, limit, deadline) {
    try {
      const response = await this.request(url, {
        ...options, redirect: 'error', credentials: 'omit',
        signal: AbortSignal.any([deadline, AbortSignal.timeout(10_000)]),
        headers: { 'User-Agent': 'ReviewPlan-Broker/1.0', ...options.headers },
      });
      if (response.redirected) throw unavailable();
      return await decode(response, limit);
    } catch (error) {
      if (error instanceof Problem) throw error;
      throw unavailable();
    }
  }

  async grant(kind, value, verifier) {
    const params = kind === 'refresh'
      ? { grant_type: 'refresh_token', refresh_token: value }
      : { code: value, code_verifier: verifier, redirect_uri: this.config.callback };
    const body = new URLSearchParams({
      ...params, client_id: this.config.clientID, client_secret: this.config.clientSecret,
    });
    const deadline = AbortSignal.timeout(22_000);
    const response = await this.send(tokenEndpoint, {
      method: 'POST', headers: { Accept: 'application/json' }, body,
    }, 32 * 1024, deadline);
    requireThat(response && !response.error && response.token_type === 'bearer'
      && validToken(response.access_token) && validToken(response.refresh_token)
      && response.access_token !== response.refresh_token
      && positiveID(response.expires_in) && response.expires_in <= 365 * 86400
      && positiveID(response.refresh_token_expires_in) && response.refresh_token_expires_in <= 730 * 86400,
    'reauthorization-required', 401);
    const identity = await this.identity(response.access_token, deadline);
    return {
      userID: identity.id, login: identity.login,
      accessToken: response.access_token, refreshToken: response.refresh_token,
      lifetime: response.expires_in, refreshLifetime: response.refresh_token_expires_in,
    };
  }

  async api(path, accessToken, deadline) {
    return this.send('https://api.github.com' + path, {
      method: 'GET', headers: {
        Accept: 'application/vnd.github+json', Authorization: 'Bearer ' + accessToken,
        'X-GitHub-Api-Version': API_VERSION,
      },
    }, 8 * 1024 * 1024, deadline);
  }

  async identity(token, deadline) {
    const user = await this.api('/user', token, deadline);
    if (!positiveID(user?.id) || !text(user.login) || !/^[!-~]{1,100}$/.test(user.login)) throw denied();
    return user;
  }

  // Never send credentials to a Link target. Rebuild each page against the
  // fixed GitHub origin. A changing or incomplete list grants no subscription.
  async *pages(route, field, token, deadline, stillValid) {
    const ids = new Set();
    let count;
    for (let page = 1; page <= 1000; page += 1) {
      stillValid();
      const result = await this.api(route + '?per_page=100&page=' + page, token, deadline);
      count ??= result?.total_count;
      const items = result?.[field];
      if (!Number.isSafeInteger(count) || count < 0 || count > 100_000 || result?.total_count !== count
          || !Array.isArray(items) || items.length > 100 || ids.size + items.length > count) throw denied();
      for (const item of items) {
        if (!positiveID(item?.id) || ids.has(item.id)) throw denied();
        ids.add(item.id);
        yield item;
      }
      if (ids.size === count) return;
      if (!items.length) throw denied();
    }
    throw denied();
  }

  async authorize(userID, token, subscriptions, { checkBranch = false, stillValid = () => {}, signal } = {}) {
    const timer = AbortSignal.timeout(25_000);
    const deadline = signal ? AbortSignal.any([signal, timer]) : timer;
    stillValid();
    if ((await this.identity(token, deadline)).id !== userID) throw denied();
    const wanted = new Map();
    for (const sub of subscriptions) {
      if (!wanted.has(sub.installation)) wanted.set(sub.installation, []);
      wanted.get(sub.installation).push(sub);
    }
    const valid = new Set();
    for await (const item of this.pages('/user/installations', 'installations', token, deadline, stillValid)) {
      if (item.app_id === this.config.appID && item.suspended_at === null
          && ['read', 'write'].includes(item.permissions?.contents)) valid.add(item.id);
    }
    for (const [installation, group] of wanted) {
      if (!valid.has(installation)) throw denied();
      const names = new Map();
      const route = `/user/installations/${installation}/repositories`;
      for await (const repo of this.pages(route, 'repositories', token, deadline, stillValid)) {
        if (!group.some(item => item.repo === repo.id)) continue;
        if (!text(repo.full_name) || !/^[A-Za-z0-9_-]{1,39}\/[A-Za-z0-9._-]{1,100}$/.test(repo.full_name)
            || ['.', '..'].includes(repo.full_name.split('/')[1]) || repo.disabled || repo.permissions?.pull === false) {
          throw denied();
        }
        names.set(repo.id, repo.full_name);
      }
      for (const sub of group) {
        if (!names.has(sub.repo)) throw denied();
        if (!checkBranch) continue;
        stillValid();
        const target = sub.ref.slice('refs/'.length).split('/').map(encodeURIComponent).join('/');
        const result = await this.api(`/repos/${names.get(sub.repo)}/git/ref/${target}`, token, deadline);
        if (result?.ref !== sub.ref || result.object?.type !== 'commit') throw denied();
      }
    }
    stillValid();
  }
}
