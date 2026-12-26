/* ============================================================================
   IronTrack cloud API — Cloudflare Pages Functions + KV
   Account: email + password (PBKDF2-SHA256, 120k iterations).
   Sync:    state:{email}  (last write wins by state.updatedAt)
   Board:   board:{email}  (name + score, no emails exposed)
   ========================================================================== */

const JSON_HEADERS = {
  'content-type': 'application/json; charset=utf-8',
  'cache-control': 'no-store'
};
const enc = new TextEncoder();

function json(data, status) {
  return new Response(JSON.stringify(data), { status: status || 200, headers: JSON_HEADERS });
}
function b64url(bytes) {
  let s = '';
  for (let i = 0; i < bytes.length; i++) s += String.fromCharCode(bytes[i]);
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}
function randomBytes(n) {
  const a = new Uint8Array(n);
  crypto.getRandomValues(a);
  return a;
}
function normEmail(v) {
  return String(v || '').trim().toLowerCase();
}
function validEmail(e) {
  return /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(e);
}
async function pbkdf2(password, salt) {
  const key = await crypto.subtle.importKey('raw', enc.encode(password), { name: 'PBKDF2' }, false, ['deriveBits']);
  const bits = await crypto.subtle.deriveBits({ name: 'PBKDF2', salt: enc.encode(salt), iterations: 100000, hash: 'SHA-256' }, key, 256);
  return b64url(new Uint8Array(bits));
}
async function issueToken(env, email) {
  const token = b64url(randomBytes(32));
  await env.IRONTRACK.put('sess:' + token, email, { expirationTtl: 90 * 86400 });
  return token;
}
async function authEmail(request, env) {
  const h = request.headers.get('authorization') || '';
  const m = h.match(/^Bearer\s+(.+)$/i);
  if (!m) return '';
  const email = await env.IRONTRACK.get('sess:' + m[1].trim());
  return email || '';
}
function computeStats(state) {
  const sets = Array.isArray(state.sets) ? state.sets : [];
  let volume = 0;
  for (const s of sets) volume += (Number(s.weight) || 0) * (Number(s.reps) || 0);
  const workouts = Array.isArray(state.workouts) ? state.workouts.length : 0;
  const records = Array.isArray(state.records) ? state.records.length : 0;
  const goals = Array.isArray(state.goals) ? state.goals.filter((g) => g && g.achieved).length : 0;
  const score = Math.round(volume / 1000 + workouts * 10 + records * 5 + goals * 15);
  return { volume: Math.round(volume), workouts, records, goals, score };
}
async function writeBoard(env, email, state, acct) {
  const stats = computeStats(state);
  const stateName = state && state.settings && state.settings.name;
  const name = (stateName && stateName !== 'Атлет') ? stateName : (acct && acct.name) || 'Атлет';
  const board = {
    name: String(name).slice(0, 40),
    score: stats.score,
    workouts: stats.workouts,
    records: stats.records,
    goals: stats.goals,
    volume: stats.volume,
    updatedAt: Date.now()
  };
  await env.IRONTRACK.put('board:' + email, JSON.stringify(board));
}

/* ---------------------------------------------------------------- OAuth helpers */
const OAUTH_LABELS = { google: 'Google', apple: 'Apple', vk: 'VK', yandex: 'Яндекс', telegram: 'Telegram' };
const OAUTH_SCOPES = {
  google: 'openid email profile',
  yandex: 'login:email login:info',
  vk: 'email',
  apple: 'name email'
};
function oauthBase(request, env) {
  const base = (env && env.OAUTH_BASE_URL) ? String(env.OAUTH_BASE_URL) : new URL(request.url).origin;
  return base.replace(/\/+$/, '');
}
function oauthRedirectUri(request, env, provider) {
  return oauthBase(request, env) + '/api/oauth/' + provider + '/callback';
}
function oauthRedirect(location) {
  return new Response(null, { status: 302, headers: { location, 'cache-control': 'no-store' } });
}
function oauthErrorRedirect(message) {
  return oauthRedirect('/?oauth_error=' + encodeURIComponent(String(message || 'Не удалось войти через сервис.')));
}
function oauthFlags(env) {
  const vkId = (env.VK_AUTH_MODE || 'id') !== 'classic';
  return {
    google: !!(env.GOOGLE_CLIENT_ID && env.GOOGLE_CLIENT_SECRET),
    apple: !!(env.APPLE_CLIENT_ID && env.APPLE_TEAM_ID && env.APPLE_KEY_ID && env.APPLE_PRIVATE_KEY),
    vk: !!(env.VK_CLIENT_ID && (vkId || env.VK_CLIENT_SECRET)),
    yandex: !!(env.YANDEX_CLIENT_ID && env.YANDEX_CLIENT_SECRET),
    telegram: !!(env.TELEGRAM_BOT_TOKEN && env.TELEGRAM_BOT_USERNAME)
  };
}
function b64urlDecode(value) {
  let s = String(value || '').replace(/-/g, '+').replace(/_/g, '/');
  while (s.length % 4) s += '=';
  const bin = atob(s);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}
function b64urlEncodeText(text) {
  return b64url(enc.encode(String(text)));
}
async function providerJson(res) {
  let data = null;
  try { data = await res.json(); } catch (e) { data = null; }
  if (!res.ok) {
    const err = new Error('provider_' + res.status);
    err.status = res.status;
    err.data = data;
    throw err;
  }
  return data;
}
async function appleClientSecret(env) {
  const pem = String(env.APPLE_PRIVATE_KEY || '').replace(/\\n/g, '\n').replace(/-----[^-]+-----/g, '').replace(/\s+/g, '');
  const der = b64urlDecode(pem.replace(/\+/g, '-').replace(/\//g, '_'));
  const key = await crypto.subtle.importKey('pkcs8', der, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign']);
  const now = Math.floor(Date.now() / 1000);
  const header = b64urlEncodeText(JSON.stringify({ alg: 'ES256', kid: env.APPLE_KEY_ID, typ: 'JWT' }));
  const payload = b64urlEncodeText(JSON.stringify({ iss: env.APPLE_TEAM_ID, iat: now, exp: now + 3600, aud: 'https://appleid.apple.com', sub: env.APPLE_CLIENT_ID }));
  const sig = await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, enc.encode(header + '.' + payload));
  return header + '.' + payload + '.' + b64url(new Uint8Array(sig));
}
async function verifyAppleIdToken(env, idToken) {
  const parts = String(idToken || '').split('.');
  if (parts.length !== 3) throw new Error('bad_apple_token');
  const header = JSON.parse(new TextDecoder().decode(b64urlDecode(parts[0])));
  const payload = JSON.parse(new TextDecoder().decode(b64urlDecode(parts[1])));
  if (payload.aud !== env.APPLE_CLIENT_ID) throw new Error('bad_apple_aud');
  if (payload.iss !== 'https://appleid.apple.com') throw new Error('bad_apple_iss');
  if (payload.exp && payload.exp * 1000 < Date.now()) throw new Error('expired_apple_token');
  const keysRes = await fetch('https://appleid.apple.com/auth/keys');
  const keys = await providerJson(keysRes);
  const jwk = keys && Array.isArray(keys.keys) ? keys.keys.find((k) => k.kid === header.kid) : null;
  if (!jwk) throw new Error('no_apple_key');
  const key = await crypto.subtle.importKey('jwk', jwk, { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['verify']);
  const ok = await crypto.subtle.verify('RSASSA-PKCS1-v1_5', key, b64urlDecode(parts[2]), enc.encode(parts[0] + '.' + parts[1]));
  if (!ok) throw new Error('bad_apple_sig');
  return payload;
}
async function oauthProfile(env, provider, code, request, userJson, meta, params) {
  const redirectUri = oauthRedirectUri(request, env, provider);
  if (provider === 'google') {
    const tok = await providerJson(await fetch('https://oauth2.googleapis.com/token', {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({
        code, client_id: env.GOOGLE_CLIENT_ID, client_secret: env.GOOGLE_CLIENT_SECRET,
        redirect_uri: redirectUri, grant_type: 'authorization_code'
      })
    }));
    if (!tok || !tok.access_token) throw new Error('google_token');
    const ui = await providerJson(await fetch('https://openidconnect.googleapis.com/v1/userinfo', {
      headers: { authorization: 'Bearer ' + tok.access_token }
    }));
    return { sub: String(ui.sub || ''), email: ui.email || '', name: ui.name || [ui.given_name, ui.family_name].filter(Boolean).join(' '), emailVerified: ui.email_verified !== false };
  }
  if (provider === 'yandex') {
    const tok = await providerJson(await fetch('https://oauth.yandex.ru/token', {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({
        grant_type: 'authorization_code', code,
        client_id: env.YANDEX_CLIENT_ID, client_secret: env.YANDEX_CLIENT_SECRET,
        redirect_uri: redirectUri
      })
    }));
    if (!tok || !tok.access_token) throw new Error('yandex_token');
    const info = await providerJson(await fetch('https://login.yandex.ru/info?format=json', {
      headers: { authorization: 'OAuth ' + tok.access_token }
    }));
    const email = info.default_email || (Array.isArray(info.emails) && info.emails[0]) || '';
    return { sub: String(info.id || info.login || ''), email, name: info.display_name || info.real_name || info.login || '' };
  }
  if (provider === 'vk') {
    if ((env.VK_AUTH_MODE || 'id') !== 'classic') {
      const deviceId = String((params && params.device_id) || '');
      const verifier = String((meta && meta.verifier) || '');
      if (!deviceId || !verifier) throw new Error('vk_pkce_missing');
      const tq = new URLSearchParams({
        grant_type: 'authorization_code', redirect_uri: redirectUri, client_id: env.VK_CLIENT_ID,
        code_verifier: verifier, state: String((params && params.state) || ''), device_id: deviceId
      });
      const tok = await providerJson(await fetch('https://id.vk.com/oauth2/auth?' + tq.toString(), {
        method: 'POST', headers: { 'content-type': 'application/x-www-form-urlencoded' },
        body: new URLSearchParams({ code })
      }));
      if (!tok || !tok.access_token) throw new Error('vk_token');
      const info = await providerJson(await fetch('https://id.vk.com/oauth2/user_info?client_id=' + encodeURIComponent(env.VK_CLIENT_ID), {
        method: 'POST', headers: { 'content-type': 'application/x-www-form-urlencoded' },
        body: new URLSearchParams({ access_token: tok.access_token })
      }));
      const u = (info && info.user) || {};
      return { sub: String(u.user_id || tok.user_id || ''), email: u.email || '', name: [u.first_name, u.last_name].filter(Boolean).join(' ') };
    }
    const q = new URLSearchParams({
      client_id: env.VK_CLIENT_ID, client_secret: env.VK_CLIENT_SECRET,
      redirect_uri: redirectUri, code
    });
    const tok = await providerJson(await fetch('https://oauth.vk.com/access_token?' + q.toString()));
    if (!tok || (!tok.access_token && !tok.user_id)) throw new Error('vk_token');
    let name = '';
    if (tok.user_id) {
      const info = await providerJson(await fetch('https://api.vk.com/method/users.get?user_ids=' + encodeURIComponent(tok.user_id) + '&fields=first_name,last_name&v=5.199&access_token=' + encodeURIComponent(tok.access_token || '')));
      const u = info && Array.isArray(info.response) ? info.response[0] : null;
      if (u) name = [u.first_name, u.last_name].filter(Boolean).join(' ');
    }
    return { sub: String(tok.user_id || ''), email: tok.email || '', name };
  }
  if (provider === 'apple') {
    const secret = await appleClientSecret(env);
    const tok = await providerJson(await fetch('https://appleid.apple.com/auth/token', {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({
        client_id: env.APPLE_CLIENT_ID, client_secret: secret, code,
        grant_type: 'authorization_code', redirect_uri: redirectUri
      })
    }));
    if (!tok || !tok.id_token) throw new Error('apple_token');
    const payload = await verifyAppleIdToken(env, tok.id_token);
    let name = '';
    if (userJson) {
      try {
        const u = JSON.parse(userJson);
        name = [u.firstName, u.lastName].filter(Boolean).join(' ');
      } catch (e) { /* ignore */ }
    }
    return { sub: String(payload.sub || ''), email: payload.email || '', name, emailVerified: payload.email_verified !== false };
  }
  throw new Error('unknown_provider');
}
async function resolveSocialAccount(env, provider, profile) {
  const sub = String(profile.sub || '').trim();
  if (!sub) throw new Error('no_social_id');
  const mapKey = 'social:' + provider + ':' + sub;
  const mapped = await env.IRONTRACK.get(mapKey);
  let email = normEmail(profile.email);
  if (mapped && validEmail(mapped)) email = mapped;
  if (!email || !validEmail(email)) {
    const username = profile.username ? String(profile.username).replace(/[^a-z0-9_.-]/gi, '').toLowerCase() : '';
    const base = username || (provider + '-' + sub).replace(/[^a-z0-9]/gi, '').toLowerCase();
    email = base + '@' + provider + '.local';
  }
  let acct = null;
  const raw = await env.IRONTRACK.get('acct:' + email);
  if (raw) { try { acct = JSON.parse(raw); } catch (e) { acct = null; } }
  if (!acct) {
    acct = { email, name: String(profile.name || 'Атлет').slice(0, 40) || 'Атлет', createdAt: Date.now(), social: true, providers: {} };
  }
  if (!acct.providers) acct.providers = {};
  acct.providers[provider] = sub;
  if ((!acct.name || acct.name === 'Атлет') && profile.name) acct.name = String(profile.name).slice(0, 40);
  await env.IRONTRACK.put('acct:' + email, JSON.stringify(acct));
  await env.IRONTRACK.put(mapKey, email);
  return { email, name: acct.name || 'Атлет' };
}
async function pkcePair() {
  const verifier = b64url(randomBytes(48));
  const digest = await crypto.subtle.digest('SHA-256', enc.encode(verifier));
  return { verifier, challenge: b64url(new Uint8Array(digest)) };
}
async function oauthStart(request, env, provider) {
  if (!OAUTH_LABELS[provider] || provider === 'telegram') {
    return oauthErrorRedirect('Этот способ входа не поддерживается.');
  }
  if (!oauthFlags(env)[provider]) {
    return oauthErrorRedirect('Вход через ' + OAUTH_LABELS[provider] + ' пока не настроен.');
  }
  const state = b64url(randomBytes(24));
  const vkId = provider === 'vk' && (env.VK_AUTH_MODE || 'id') !== 'classic';
  let verifier = '';
  let challenge = '';
  if (vkId) {
    const pair = await pkcePair();
    verifier = pair.verifier;
    challenge = pair.challenge;
  }
  await env.IRONTRACK.put('ostate:' + state, JSON.stringify({ provider, createdAt: Date.now(), verifier }), { expirationTtl: 900 });
  const redirectUri = oauthRedirectUri(request, env, provider);
  const url = new URL(provider === 'google' ? 'https://accounts.google.com/o/oauth2/v2/auth'
    : provider === 'apple' ? 'https://appleid.apple.com/auth/authorize'
      : provider === 'vk' ? (vkId ? 'https://id.vk.com/authorize' : 'https://oauth.vk.com/authorize')
        : 'https://oauth.yandex.ru/authorize');
  url.searchParams.set('client_id', provider === 'google' ? env.GOOGLE_CLIENT_ID : provider === 'apple' ? env.APPLE_CLIENT_ID : provider === 'vk' ? env.VK_CLIENT_ID : env.YANDEX_CLIENT_ID);
  url.searchParams.set('redirect_uri', redirectUri);
  url.searchParams.set('response_type', 'code');
  url.searchParams.set('scope', OAUTH_SCOPES[provider]);
  url.searchParams.set('state', state);
  if (provider === 'google') url.searchParams.set('prompt', 'select_account');
  if (provider === 'apple') url.searchParams.set('response_mode', 'form_post');
  if (provider === 'vk') {
    if (vkId) {
      url.searchParams.set('code_challenge', challenge);
      url.searchParams.set('code_challenge_method', 'S256');
    } else {
      url.searchParams.set('v', '5.199');
    }
  }
  return oauthRedirect(url.toString());
}
async function oauthCallback(request, env, provider) {
  try {
    const method = request.method.toUpperCase();
    let params;
    if (method === 'POST') {
      const fd = await request.formData();
      params = Object.fromEntries(fd.entries());
    } else {
      params = Object.fromEntries(new URL(request.url).searchParams.entries());
    }
    if (params.error) return oauthErrorRedirect('Сервис отклонил вход: ' + (params.error_description || params.error));
    const state = String(params.state || '');
    if (!state) return oauthErrorRedirect('Сессия входа истекла. Попробуйте ещё раз.');
    const rawState = await env.IRONTRACK.get('ostate:' + state);
    if (!rawState) return oauthErrorRedirect('Сессия входа истекла. Попробуйте ещё раз.');
    await env.IRONTRACK.delete('ostate:' + state);
    let meta;
    try { meta = JSON.parse(rawState); } catch (e) { meta = null; }
    if (!meta || meta.provider !== provider) return oauthErrorRedirect('Проверка входа не пройдена.');
    const code = String(params.code || '');
    if (!code) return oauthErrorRedirect('Сервис не вернул код входа.');
    const profile = await oauthProfile(env, provider, code, request, params.user, meta, params);
    const acct = await resolveSocialAccount(env, provider, profile);
    const loginCode = b64url(randomBytes(32));
    await env.IRONTRACK.put('ocode:' + loginCode, JSON.stringify({ email: acct.email, name: acct.name, provider }), { expirationTtl: 180 });
    return oauthRedirect('/?oauth_code=' + encodeURIComponent(loginCode));
  } catch (err) {
    return oauthErrorRedirect('Не удалось войти через ' + (OAUTH_LABELS[provider] || 'сервис') + '. Попробуйте ещё раз.');
  }
}
async function telegramVerify(user, token) {
  if (!user || !user.hash || !user.id) return false;
  const authDate = Number(user.auth_date || 0);
  if (!authDate || Math.abs(Date.now() / 1000 - authDate) > 86400) return false;
  const data = Object.keys(user)
    .filter((k) => k !== 'hash' && user[k] !== undefined && user[k] !== null)
    .sort()
    .map((k) => k + '=' + user[k])
    .join('\n');
  const secret = await crypto.subtle.digest('SHA-256', enc.encode(token));
  const key = await crypto.subtle.importKey('raw', secret, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const sig = await crypto.subtle.sign('HMAC', key, enc.encode(data));
  const hex = Array.from(new Uint8Array(sig)).map((b) => b.toString(16).padStart(2, '0')).join('');
  return hex === String(user.hash).toLowerCase();
}

export async function onRequest(context) {
  const { request, env } = context;
  if (!env.IRONTRACK) return json({ ok: false, error: 'storage_not_configured' }, 500);
  const url = new URL(request.url);
  const path = url.pathname.replace(/^\/api\/?/, '');
  const action = path.split('/')[0] || '';
  const method = request.method.toUpperCase();

  if (method === 'OPTIONS') {
    return new Response(null, {
      status: 204,
      headers: {
        'access-control-allow-origin': '*',
        'access-control-allow-headers': 'authorization,content-type',
        'access-control-allow-methods': 'GET,POST,PUT,OPTIONS'
      }
    });
  }

  try {
    /* ---------------- oauth ---------------- */
    if (action === 'oauth') {
      const parts = path.split('/').filter(Boolean);
      const sub = parts[1] || '';
      if (sub === 'providers' && method === 'GET') {
        const flags = oauthFlags(env);
        return json({ ok: true, providers: flags, telegramBot: flags.telegram ? String(env.TELEGRAM_BOT_USERNAME || '').replace(/^@/, '') : '' });
      }
      if (sub === 'exchange' && method === 'POST') {
        let body;
        try { body = await request.json(); } catch (e) { return json({ ok: false, error: 'bad_json' }, 400); }
        const code = String(body.code || '');
        if (!code) return json({ ok: false, error: 'bad_code' }, 400);
        const raw = await env.IRONTRACK.get('ocode:' + code);
        if (!raw) return json({ ok: false, error: 'expired_code' }, 400);
        await env.IRONTRACK.delete('ocode:' + code);
        let rec;
        try { rec = JSON.parse(raw); } catch (e) { return json({ ok: false, error: 'bad_code' }, 400); }
        const token = await issueToken(env, rec.email);
        return json({ ok: true, token, user: { name: rec.name || 'Атлет', email: rec.email, provider: rec.provider || '' } });
      }
      if (sub === 'telegram' && method === 'POST') {
        if (!env.TELEGRAM_BOT_TOKEN) return json({ ok: false, error: 'not_configured' }, 503);
        let body;
        try { body = await request.json(); } catch (e) { return json({ ok: false, error: 'bad_json' }, 400); }
        const user = body && body.user ? body.user : body;
        if (!(await telegramVerify(user, env.TELEGRAM_BOT_TOKEN))) return json({ ok: false, error: 'bad_telegram_hash' }, 400);
        const displayName = [user.first_name, user.last_name].filter(Boolean).join(' ') || user.username || 'Telegram';
        const username = user.username ? String(user.username).replace(/[^a-z0-9_.-]/gi, '').toLowerCase() : '';
        const profile = {
          sub: String(user.id),
          email: (username || ('tg' + String(user.id))) + '@telegram.local',
          name: displayName,
          username: user.username || ''
        };
        const acct = await resolveSocialAccount(env, 'telegram', profile);
        const token = await issueToken(env, acct.email);
        return json({ ok: true, token, user: { name: acct.name, email: acct.email, provider: 'telegram' } });
      }
      if (sub === 'telegram' && method === 'GET') {
        return oauthErrorRedirect('Вход через Telegram выполняется кнопкой на экране входа.');
      }
      if (sub && parts[2] === 'callback' && (method === 'GET' || method === 'POST')) {
        return oauthCallback(request, env, sub);
      }
      if (sub && (!parts[2] || parts[2] === 'start') && method === 'GET') {
        return oauthStart(request, env, sub);
      }
      return json({ ok: false, error: 'not_found' }, 404);
    }

    /* ---------------- register ---------------- */
    if (action === 'register' && method === 'POST') {
      let body;
      try { body = await request.json(); } catch (e) { return json({ ok: false, error: 'bad_json' }, 400); }
      const email = normEmail(body.email);
      const password = String(body.password || '');
      const name = String(body.name || '').trim().slice(0, 40) || 'Атлет';
      if (!validEmail(email)) return json({ ok: false, error: 'bad_email' }, 400);
      if (password.length < 4) return json({ ok: false, error: 'weak_password' }, 400);
      if (password.length > 200) return json({ ok: false, error: 'long_password' }, 400);
      if (await env.IRONTRACK.get('acct:' + email)) return json({ ok: false, error: 'exists' }, 409);
      const salt = b64url(randomBytes(16));
      const hash = await pbkdf2(password, salt);
      const acct = { email, name, salt, hash, createdAt: Date.now() };
      await env.IRONTRACK.put('acct:' + email, JSON.stringify(acct));
      const token = await issueToken(env, email);
      return json({ ok: true, token, user: { name, email } });
    }

    /* ---------------- login ---------------- */
    if (action === 'login' && method === 'POST') {
      let body;
      try { body = await request.json(); } catch (e) { return json({ ok: false, error: 'bad_json' }, 400); }
      const email = normEmail(body.email);
      const password = String(body.password || '');
      if (!validEmail(email)) return json({ ok: false, error: 'bad_email' }, 400);
      const raw = await env.IRONTRACK.get('acct:' + email);
      if (!raw) return json({ ok: false, error: 'not_found' }, 404);
      let acct;
      try { acct = JSON.parse(raw); } catch (e) { return json({ ok: false, error: 'corrupt' }, 500); }
      if (!acct.salt || !acct.hash) return json({ ok: false, error: 'social_only' }, 400);
      const hash = await pbkdf2(password, acct.salt);
      if (hash !== acct.hash) return json({ ok: false, error: 'bad_password' }, 401);
      const token = await issueToken(env, email);
      return json({ ok: true, token, user: { name: acct.name, email } });
    }

    /* ---------------- state ---------------- */
    if (action === 'state' && method === 'GET') {
      const email = await authEmail(request, env);
      if (!email) return json({ ok: false, error: 'unauthorized' }, 401);
      const raw = await env.IRONTRACK.get('state:' + email);
      if (!raw) return json({ ok: true, state: null, updatedAt: 0 });
      try {
        const rec = JSON.parse(raw);
        return json({ ok: true, state: rec.state || null, updatedAt: rec.updatedAt || 0, savedAt: rec.savedAt || 0 });
      } catch (e) {
        return json({ ok: true, state: null, updatedAt: 0 });
      }
    }
    if (action === 'state' && method === 'PUT') {
      const email = await authEmail(request, env);
      if (!email) return json({ ok: false, error: 'unauthorized' }, 401);
      let body;
      try { body = await request.json(); } catch (e) { return json({ ok: false, error: 'bad_json' }, 400); }
      const st = body && body.state;
      if (!st || typeof st !== 'object') return json({ ok: false, error: 'bad_state' }, 400);
      const serialized = JSON.stringify({ state: st, updatedAt: Number(st.updatedAt) || Date.now(), savedAt: Date.now() });
      if (serialized.length > 20 * 1024 * 1024) return json({ ok: false, error: 'too_large' }, 413);
      await env.IRONTRACK.put('state:' + email, serialized);
      let acct = null;
      try { const raw = await env.IRONTRACK.get('acct:' + email); if (raw) acct = JSON.parse(raw); } catch (e) { /* ignore */ }
      await writeBoard(env, email, st, acct);
      return json({ ok: true, updatedAt: Number(st.updatedAt) || Date.now() });
    }

    /* ---------------- me ---------------- */
    if (action === 'me' && method === 'GET') {
      const email = await authEmail(request, env);
      if (!email) return json({ ok: false, error: 'unauthorized' }, 401);
      const raw = await env.IRONTRACK.get('acct:' + email);
      if (!raw) return json({ ok: false, error: 'not_found' }, 404);
      const acct = JSON.parse(raw);
      return json({ ok: true, user: { name: acct.name, email: acct.email } });
    }

    /* ---------------- leaderboard ---------------- */
    if (action === 'leaderboard' && method === 'GET') {
      const email = await authEmail(request, env);
      const list = [];
      let cursor = '';
      let pages = 0;
      do {
        const page = await env.IRONTRACK.list({ prefix: 'board:', cursor: cursor || undefined, limit: 1000 });
        for (const k of page.keys) {
          const v = await env.IRONTRACK.get(k.name);
          if (!v) continue;
          try {
            const rec = JSON.parse(v);
            if (!rec || !rec.name) continue;
            rec.you = !!email && k.name === 'board:' + email;
            list.push(rec);
          } catch (e) { /* skip corrupt entry */ }
        }
        cursor = page.cursor || '';
        pages++;
      } while (cursor && pages < 10);
      list.sort((a, b) => (Number(b.score) || 0) - (Number(a.score) || 0));
      let me = null;
      if (email) {
        const my = list.find((x) => x.you);
        if (my) me = { name: my.name, score: my.score, workouts: my.workouts, volume: my.volume };
      }
      return json({ ok: true, list: list.slice(0, 100), me });
    }

    return json({ ok: false, error: 'not_found' }, 404);
  } catch (err) {
    return json({ ok: false, error: 'server_error', message: String(err && err.message || err) }, 500);
  }
}
