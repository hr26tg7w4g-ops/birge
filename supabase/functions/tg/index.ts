// Birge: подтверждение номера телефона через Telegram-бота.
// Секрет TG_BOT_TOKEN хранится в Supabase (Edge Functions → Secrets), не в коде.
// "Verify JWT" для этой функции должен быть выключен: запросы Telegram защищены своим секретом.
import { createClient } from 'npm:@supabase/supabase-js@2';

const env = (k: string) => Deno.env.get(k) ?? '';
const TOKEN = env('TG_BOT_TOKEN').trim();
const URL_ = env('SUPABASE_URL');
const secretKey = () => {
  try { const k = JSON.parse(env('SUPABASE_SECRET_KEYS')).default; if (k) return k; } catch { /* старый формат ключей */ }
  return env('SUPABASE_SERVICE_ROLE_KEY');
};
const db = createClient(URL_, secretKey(), { auth: { persistSession: false, autoRefreshToken: false } });
const HOST = 'hr26tg7w4g-ops.github.io';
const TTL = 15 * 60 * 1000;

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'content-type, apikey, authorization',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (o: unknown, status = 200) =>
  new Response(JSON.stringify(o), { status, headers: { ...cors, 'content-type': 'application/json' } });
const sha = async (s: string) =>
  [...new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(s)))]
    .map((b) => b.toString(16).padStart(2, '0')).join('');
const hookSecret = () => sha('birge-hook:' + TOKEN);

async function tg(method: string, body: unknown) {
  const r = await fetch(`https://api.telegram.org/bot${TOKEN}/${method}`, {
    method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body),
  });
  const d = await r.json();
  if (!d.ok) console.error('telegram', method, d.error_code, d.description);
  return d;
}
let botName = '';
async function username() {
  if (!botName) botName = (await tg('getMe', {})).result?.username ?? '';
  return botName;
}
async function findUser(phone: string): Promise<string | null> {
  const { data, error } = await db.rpc('uid_by_email', { e: `${phone}@${HOST}` });
  if (error) throw error;
  return data;
}

// ---------- сообщения от Telegram ----------
// deno-lint-ignore no-explicit-any
async function onUpdate(u: any) {
  const m = u.message;
  if (!m || m.chat?.type !== 'private' || !m.from) return;
  const say = (text: string, extra = {}) => tg('sendMessage', { chat_id: m.chat.id, text, ...extra });
  const now = new Date().toISOString();

  if (typeof m.text === 'string' && m.text.startsWith('/start')) {
    const nonce = m.text.split(' ')[1] ?? '';
    if (!/^[a-f0-9]{32}$/.test(nonce)) {
      return say(`Это бот Birge, он подтверждает номер телефона. Начните регистрацию на сайте: https://${HOST}/birge/`);
    }
    const { data } = await db.from('phone_codes').update({ chat_id: m.from.id })
      .eq('nonce', nonce).gt('expires_at', now).or(`chat_id.is.null,chat_id.eq.${m.from.id}`).select('id');
    if (!data?.length) return say('Ссылка устарела. Вернитесь на сайт Birge и начните заново.');
    return say('Нажмите кнопку «Поделиться номером» внизу. Мы сверим его с номером на сайте и пришлём код.', {
      reply_markup: { keyboard: [[{ text: 'Поделиться номером', request_contact: true }]], resize_keyboard: true, one_time_keyboard: true },
    });
  }

  if (m.contact) {
    if (m.contact.user_id !== m.from.id) return say('Это чужой контакт. Нажмите кнопку «Поделиться номером».');
    const { data: row } = await db.from('phone_codes').select('id, phone').eq('chat_id', m.from.id)
      .gt('expires_at', now).order('created_at', { ascending: false }).limit(1).maybeSingle();
    if (!row) return say('Заявка устарела. Вернитесь на сайт Birge и начните заново.');
    if (String(m.contact.phone_number).replace(/\D/g, '') !== row.phone) {
      return say('На сайте указан другой номер. Вернитесь на сайт и введите номер, к которому привязан ваш Telegram.');
    }
    const code = String(crypto.getRandomValues(new Uint32Array(1))[0] % 1000000).padStart(6, '0');
    const { error } = await db.from('phone_codes').update({ code_hash: await sha(row.id + ':' + code) }).eq('id', row.id);
    if (error) { console.error(error); return say('Ошибка на нашей стороне. Нажмите кнопку ещё раз.'); }
    return say(`Ваш код для Birge: <code>${code}</code>\n\nВведите его на сайте. Никому не сообщайте код, даже команде Birge. Если вы не регистрировались, просто не отвечайте.`,
      { parse_mode: 'HTML', reply_markup: { remove_keyboard: true } });
  }
}

// ---------- запросы с сайта ----------
// deno-lint-ignore no-explicit-any
async function start(b: any, req: Request) {
  const phone = String(b.phone ?? ''), purpose = b.purpose === 'reset' ? 'reset' : 'signup';
  if (!/^\d{10,15}$/.test(phone)) return json({ error: 'phone' }, 400);
  const bot = await username();
  if (!bot) return json({ error: 'setup' }, 503);
  const ip = await sha('ip:' + (req.headers.get('x-forwarded-for') ?? '').split(',')[0].trim());
  await db.from('phone_codes').delete().lt('created_at', new Date(Date.now() - 864e5).toISOString());
  const { count } = await db.from('phone_codes').select('id', { count: 'exact', head: true })
    .eq('ip', ip).gt('created_at', new Date(Date.now() - 36e5).toISOString());
  if ((count ?? 0) >= 30) return json({ error: 'limit' }, 429);
  const uid = await findUser(phone);
  if (purpose === 'signup' && uid) return json({ error: 'exists' }, 409);
  if (purpose === 'reset' && !uid) return json({ error: 'nouser' }, 404);
  const nonce = crypto.randomUUID().replace(/-/g, '');
  const { data, error } = await db.from('phone_codes')
    .insert({ phone, purpose, nonce, ip, expires_at: new Date(Date.now() + TTL).toISOString() }).select('id').single();
  if (error) throw error;
  return json({ id: data.id, link: `https://t.me/${bot}?start=${nonce}` });
}

// deno-lint-ignore no-explicit-any
async function finish(b: any) {
  const id = String(b.id ?? ''), code = String(b.code ?? ''), password = String(b.password ?? '');
  if (!/^[0-9a-f-]{36}$/.test(id)) return json({ error: 'expired' }, 400);
  if (password.length < 6 || new TextEncoder().encode(password).length > 72) return json({ error: 'password' }, 400);
  const { data: row } = await db.from('phone_codes').select('*').eq('id', id).gt('expires_at', new Date().toISOString()).maybeSingle();
  if (!row) return json({ error: 'expired' }, 410);
  if (!row.code_hash) return json({ error: 'nocode' }, 400);
  if (row.attempts >= 5) return json({ error: 'attempts' }, 429);
  // счётчик попыток увеличиваем до проверки, условие по старому значению защищает от параллельного перебора
  const { data: ok } = await db.from('phone_codes').update({ attempts: row.attempts + 1 })
    .eq('id', id).eq('attempts', row.attempts).select('id');
  if (!ok?.length) return json({ error: 'code' }, 400);
  if (await sha(id + ':' + code) !== row.code_hash) return json({ error: 'code' }, 400);

  if (row.purpose === 'signup') {
    const { error } = await db.auth.admin.createUser({
      email: `${row.phone}@${HOST}`, password, email_confirm: true,
      user_metadata: { name: String(b.name ?? '').trim().slice(0, 60), phone: '+' + row.phone, role: b.role === 'org' ? 'org' : 'guest' },
      app_metadata: { phone_verified: true },
    });
    if (error) {
      if (await findUser(row.phone)) return json({ error: 'exists' }, 409);
      if (/password/i.test(error.message)) return json({ error: 'password' }, 400);
      throw error;
    }
  } else {
    const uid = await findUser(row.phone);
    if (!uid) return json({ error: 'nouser' }, 404);
    const { error } = await db.auth.admin.updateUserById(uid, { password, app_metadata: { phone_verified: true } });
    if (error) { if (/password/i.test(error.message)) return json({ error: 'password' }, 400); throw error; }
  }
  await db.from('phone_codes').delete().eq('id', id);
  return json({ ok: true });
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ error: 'method' }, 405);
  if (!TOKEN) return json({ error: 'setup' }, 503);
  try {
    const hook = req.headers.get('x-telegram-bot-api-secret-token');
    if (hook !== null) {
      if (hook !== await hookSecret()) return json({ error: 'forbidden' }, 403);
      try { await onUpdate(await req.json()); } catch (e) { console.error(e); }
      return json({ ok: true });
    }
    const b = await req.json();
    if (b.action === 'start') return await start(b, req);
    if (b.action === 'finish') return await finish(b);
    if (b.action === 'setup') { // включает приём сообщений; адрес всегда один и тот же
      const r = await tg('setWebhook', { url: `${URL_}/functions/v1/tg`, secret_token: await hookSecret(), allowed_updates: ['message'] });
      const w = (await tg('getWebhookInfo', {})).result ?? {};
      return json({ ok: !!r.ok, bot: await username(), waiting: w.pending_update_count ?? null, last_error: w.last_error_message ?? null, last_error_at: w.last_error_date ?? null });
    }
    return json({ error: 'action' }, 400);
  } catch (e) {
    console.error(e);
    return json({ error: 'server' }, 500);
  }
});
