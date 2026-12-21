// SiteUnion plan emails. Runs on Supabase as the Edge Function "plan-mail".
// Turn "Verify JWT with legacy secret" OFF for it. Called with no login, it only sends you the
// plan requests the database is already holding, once each. Sending an invoice needs your admin login.
// Secrets (Edge Functions > Secrets): RESEND_API_KEY, and for invoices INVOICE_COMPANY, INVOICE_COMPANY_NUMBER,
// INVOICE_ADDRESS, INVOICE_EMAIL, INVOICE_SORT_CODE, INVOICE_ACCOUNT_NUMBER.
import { createClient } from 'npm:@supabase/supabase-js@2.119.2';

const env = (name: string) => (Deno.env.get(name) ?? '').trim();
const secret = JSON.parse(Deno.env.get('SUPABASE_SECRET_KEYS') ?? '{}').default ?? env('SUPABASE_SERVICE_ROLE_KEY');
const db = createClient(env('SUPABASE_URL'), secret, { auth: { persistSession: false } });
const APP = 'https://site-union.com/app.html';

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const reply = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } });

// Names are typed by agencies, so they are made safe before going into an email
const safe = (text: unknown) => String(text ?? '').replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);
const oneLine = (text: string) => text.replace(/\s+/g, ' ').trim();
const money = (pence: number) => '£' + (pence / 100).toLocaleString('en-GB', pence % 100 ? { minimumFractionDigits: 2 } : {});
const longDate = (day: string) => new Date(day + 'T12:00:00Z').toLocaleDateString('en-GB', { day: 'numeric', month: 'long', year: 'numeric' });
const fillsText = (n: number | null) => n === null ? 'unlimited fills' : `${n} fills`;

const page = (title: string, body: string) => `<!doctype html><html lang="en-GB"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="color-scheme" content="light"><title>${title}</title></head>
<body style="margin:0;padding:0;background:#eef3f9;"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#eef3f9;padding:24px 12px;"><tr><td align="center">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:560px;"><tr><td align="center" style="padding:6px 0 18px 0;"><table role="presentation" cellpadding="0" cellspacing="0"><tr>
<td style="padding-right:10px;"><img src="https://site-union.com/logo-main.jpg" width="44" height="44" alt="" style="display:block;border-radius:11px;border:0;"></td>
<td style="font-family:Arial,Helvetica,sans-serif;font-size:26px;font-weight:800;color:#0c1d38;">Site<span style="color:#06b0ea;">Union</span></td></tr></table></td></tr>
<tr><td style="background:#ffffff;border-radius:18px;border:1px solid #dbe5f0;padding:32px 28px;font-family:Arial,Helvetica,sans-serif;font-size:16px;line-height:1.55;color:#0c1d38;">${body}</td></tr></table></td></tr></table></body></html>`;
const h1 = (text: string) => `<h1 style="margin:0 0 14px 0;font-size:24px;line-height:1.25;">${text}</h1>`;
const button = (text: string, link: string, main: boolean) => `<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="margin:0 0 12px 0;"><tr><td align="center" style="background:${main ? '#006fa0' : '#e8f0f7'};border-radius:12px;"><a href="${link}" style="display:block;padding:15px 20px;font-size:16px;font-weight:bold;color:${main ? '#ffffff' : '#0c1d38'};text-decoration:none;">${text}</a></td></tr></table>`;
const rows = (list: [string, string][]) => `<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="margin:0 0 22px 0;">${list.map(([a, b]) =>
  `<tr><td style="padding:7px 12px 7px 0;color:#5c6b82;vertical-align:top;">${a}</td><td style="padding:7px 0;font-weight:bold;">${b}</td></tr>`).join('')}</table>`;

async function send(to: string[], subject: string, html: string, replyTo?: string) {
  if (!env('RESEND_API_KEY')) throw new Error('RESEND_API_KEY is missing');
  const response = await fetch('https://api.resend.com/emails', {
    method: 'POST',
    headers: { Authorization: 'Bearer ' + env('RESEND_API_KEY'), 'Content-Type': 'application/json' },
    body: JSON.stringify({ from: 'SiteUnion <noreply@site-union.com>', to, subject: oneLine(subject), html, ...(replyTo ? { reply_to: replyTo } : {}) }),
  });
  if (!response.ok) throw new Error(`Resend ${response.status}: ${await response.text()}`);
}

// ---- To you: an agency asked for a plan
async function sendRequests() {
  if (!env('RESEND_API_KEY')) return 0; // leave them waiting until the key is in
  const { data, error } = await db.rpc('claim_plan_emails');
  if (error) throw error;
  let sent = 0;
  for (const r of data ?? []) {
    try {
      const st = r.state;
      await send(r.send_to, `${r.agency_name} wants the ${r.plan_name} plan`, page('Plan request',
        h1(`${safe(r.agency_name)} wants the ${safe(r.plan_name)} plan`) +
        rows([['Price', `${money(r.price_pence)} a month, ${fillsText(r.fills)}`],
          ['Now on', `${safe(st.name)}, ${st.cap === null ? `${st.used} fills used` : `${st.used} of ${st.cap} fills used`}`],
          ['Email', safe(r.agency_email)]]) +
        button('Send invoice', `${APP}?open=invoice:${r.agency}`, true) + button('Set their plan', `${APP}?open=plan:${r.agency}`, false) +
        `<p style="margin:8px 0 0 0;font-size:13px;color:#5c6b82;">Send the invoice first. Set their plan once the money is in your bank.</p>`));
      sent++;
    } catch (problem) {
      console.error('Plan email failed', problem);
      await db.from('plan_requests').update({ emailed_at: null }).eq('id', r.request); // goes out with the next one
    }
  }
  return sent;
}

// ---- To the agency: the invoice
async function sendInvoice(request: Request, agency: string, plan: string) {
  const token = (request.headers.get('Authorization') ?? '').replace(/^Bearer /i, '');
  const { data: who } = await db.auth.getUser(token);
  if (!who?.user) return reply({ error: 'Log in again first.' }, 401);
  const { data: me } = await db.from('profiles').select('is_admin').eq('id', who.user.id).maybeSingle();
  if (!me?.is_admin) return reply({ error: 'Admins only.' }, 403);

  const c = { name: env('INVOICE_COMPANY'), number: env('INVOICE_COMPANY_NUMBER'), address: env('INVOICE_ADDRESS'),
    email: env('INVOICE_EMAIL'), sort: env('INVOICE_SORT_CODE'), account: env('INVOICE_ACCOUNT_NUMBER') };
  if (Object.values(c).some((v) => !v)) return reply({ error: 'Not sent. Your company and bank details need adding first.' }, 400);
  if (!env('RESEND_API_KEY')) return reply({ error: 'Not sent. The email key needs adding first.' }, 400);

  const { data: inv, error } = await db.rpc('new_invoice', { p_agency: agency, p_plan: plan });
  if (error) return reply({ error: error.message }, 400);
  const number = 'SU-' + String(inv.number).padStart(4, '0');
  const ref = 'SU' + agency.replace(/-/g, '').slice(0, 8).toUpperCase(); // the same every month for one agency
  try {
    await send([inv.agency_email], `Invoice ${number} from SiteUnion, ${money(inv.amount_pence)}`, page('Invoice ' + number,
      h1('Invoice ' + number) +
      rows([['From', `${safe(c.name)}<br><span style="font-weight:normal;">${safe(c.address)}<br>${safe(c.email)}</span>`],
        ['To', `${safe(inv.agency_name)}<br><span style="font-weight:normal;">${safe(inv.agency_email)}</span>`],
        ['Invoice date', longDate(inv.issued_on)], ['Pay by', longDate(inv.due_on)],
        ['For', `SiteUnion ${safe(inv.plan_name)} plan<br><span style="font-weight:normal;">One month, ${fillsText(inv.fills)}. Your month starts when your plan is switched on.</span>`],
        ['Total to pay', `<span style="font-size:22px;">£${(inv.amount_pence / 100).toLocaleString('en-GB', { minimumFractionDigits: 2 })}</span>`]]) +
      `<div style="background:#eaf6fd;border-radius:14px;padding:20px 20px 4px 20px;"><b style="font-size:18px;">Pay by bank transfer</b><br>Set up a monthly standing order so you don't have to remember.` +
      rows([['Account name', safe(c.name)], ['Sort code', safe(c.sort)], ['Account number', safe(c.account)], ['Reference', ref]]) + `</div>` +
      `<p style="margin:16px 0 0 0;font-size:13px;color:#5c6b82;">Our bank details won't change by email. If you get a message saying they have, check with us first.<br><br>${safe(c.name)}, company number ${safe(c.number)}.</p>`), c.email);
  } catch (problem) {
    console.error('Invoice failed', problem);
    await db.from('invoices').delete().eq('number', inv.number).is('sent_at', null);
    return reply({ error: "The email didn't go. Please try again." }, 502);
  }
  await db.from('invoices').update({ sent_at: new Date().toISOString() }).eq('number', inv.number);
  return reply({ sent: true, number, to: inv.agency_email });
}

Deno.serve(async (request) => {
  if (request.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (request.method !== 'POST') return reply({ error: 'Not found' }, 404);
  try {
    const body = await request.json().catch(() => ({}));
    if (body?.invoice) {
      const { agency, plan } = body.invoice;
      if (!/^[0-9a-f-]{36}$/i.test(String(agency)) || !/^[a-z]{1,20}$/.test(String(plan))) return reply({ error: 'Pick a paid plan first.' }, 400);
      return await sendInvoice(request, String(agency).toLowerCase(), String(plan));
    }
    return reply({ sent: await sendRequests() });
  } catch (problem) {
    console.error(problem);
    return reply({ error: 'Something went wrong. Please try again.' }, 500);
  }
});
