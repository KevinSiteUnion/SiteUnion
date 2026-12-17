// SiteUnion alert sender. Runs on Supabase as an Edge Function. Its address there ends in "bright-task".
// Turn "Verify JWT with legacy secret" OFF for it. It is safe to call without a login:
// it only hands out the public key, and sends alerts the database has already queued.
import webpush from 'npm:web-push@3.6.7';
import { createClient } from 'npm:@supabase/supabase-js@2.119.2';

// Supabase provides these. No keys are typed in by hand.
const secret = JSON.parse(Deno.env.get('SUPABASE_SECRET_KEYS') ?? '{}').default
  ?? Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
const db = createClient(Deno.env.get('SUPABASE_URL')!, secret, { auth: { persistSession: false } });

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
};
const reply = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } });

// The signing keys are made the first time and then reused
async function signingKeys() {
  const read = () => db.from('push_keys').select('public_key, private_key').maybeSingle();
  let { data, error } = await read();
  if (error) throw error;
  if (!data) {
    const fresh = webpush.generateVAPIDKeys();
    await db.from('push_keys').insert({ public_key: fresh.publicKey, private_key: fresh.privateKey });
    ({ data, error } = await read());
    if (error || !data) throw error ?? new Error('Could not save the signing keys');
  }
  return data;
}

Deno.serve(async (request) => {
  if (request.method === 'OPTIONS') return new Response('ok', { headers: cors });
  try {
    const keys = await signingKeys();
    if (request.method === 'GET') return reply({ publicKey: keys.public_key });

    const { data: waiting, error } = await db.rpc('claim_alerts');
    if (error) throw error;
    let sent = 0;
    await Promise.all(waiting.map(async (alert: Record<string, string>) => {
      try {
        const push = webpush.generateRequestDetails(
          { endpoint: alert.endpoint, keys: { p256dh: alert.p256dh, auth: alert.auth } },
          JSON.stringify({ title: alert.title, body: alert.body, link: alert.link ?? null }),
          {
            TTL: 86400,
            urgency: 'high',
            vapidDetails: {
              subject: 'https://kevinsiteunion.github.io/SiteUnion/',
              publicKey: keys.public_key,
              privateKey: keys.private_key,
            },
          },
        );
        const headers = { ...push.headers } as Record<string, string>;
        delete headers['Content-Length']; // fetch works this out itself
        const response = await fetch(push.endpoint, { method: push.method, headers, body: push.body });
        if (response.ok) sent++;
        // That phone has turned alerts off, so forget it
        else if (response.status === 404 || response.status === 410) {
          await db.from('push_subscriptions').delete().eq('endpoint', alert.endpoint);
        } else console.error('Push refused', response.status, await response.text());
      } catch (problem) {
        console.error('Push failed', problem);
      }
    }));
    return reply({ sent });
  } catch (problem) {
    console.error(problem);
    return reply({ error: 'Something went wrong' }, 500);
  }
});
