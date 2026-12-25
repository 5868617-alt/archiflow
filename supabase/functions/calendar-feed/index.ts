// Supabase Edge Function: a private calendar address (iCalendar / .ics) for one staff member.
// GET /functions/v1/calendar-feed?t=<secret>  – no sign-in: the long secret in the address is the key.
// The secret is checked, and the events are chosen with that person's own permissions, inside
// public.calendar_feed_events (service role only). Deploy with verify_jwt = false.
import { createClient } from 'jsr:@supabase/supabase-js@2';

const esc = (s: unknown) => String(s ?? '').replace(/\\/g, '\\\\').replace(/;/g, '\\;').replace(/,/g, '\\,').replace(/\r?\n/g, '\\n');
const utc = (iso: string) => new Date(iso).toISOString().replace(/[-:]/g, '').replace(/\.\d{3}/, '');
const day = (d: string) => d.slice(0, 10).replace(/-/g, '');
const nextDay = (d: string) => { const x = new Date(d.slice(0, 10) + 'T00:00:00Z'); x.setUTCDate(x.getUTCDate() + 1); return x.toISOString().slice(0, 10).replace(/-/g, ''); };

// lines longer than 75 bytes are folded (RFC 5545), without cutting a Hebrew letter in half
function fold(line: string): string {
  const enc = new TextEncoder(); const out: string[] = []; let cur = ''; let n = 0;
  for (const ch of line) {
    const b = enc.encode(ch).length;
    if (n + b > (out.length ? 74 : 75)) { out.push(cur); cur = ''; n = 0; }
    cur += ch; n += b;
  }
  out.push(cur);
  return out.join('\r\n ');
}

export function ics(data: { office: string; events: any[] }): string {
  const now = utc(new Date().toISOString());
  const L = ['BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//ArchiFlow//calendar-feed//HE', 'CALSCALE:GREGORIAN', 'METHOD:PUBLISH',
    `X-WR-CALNAME:${esc('ArchiFlow · ' + data.office)}`, 'X-WR-TIMEZONE:Asia/Jerusalem', 'REFRESH-INTERVAL;VALUE=DURATION:PT1H', 'X-PUBLISHED-TTL:PT1H'];
  for (const e of data.events || []) {
    L.push('BEGIN:VEVENT', `UID:${e.uid}@archiflow`, `DTSTAMP:${now}`, `SUMMARY:${esc(e.title)}`);
    if (e.allDay) L.push(`DTSTART;VALUE=DATE:${day(e.start)}`, `DTEND;VALUE=DATE:${nextDay(e.start)}`, 'TRANSP:TRANSPARENT');
    else L.push(`DTSTART:${utc(e.start)}`, `DTEND:${utc(e.end || e.start)}`);
    if (e.location) L.push(`LOCATION:${esc(e.location)}`);
    L.push('END:VEVENT');
  }
  L.push('END:VCALENDAR');
  return L.map(fold).join('\r\n') + '\r\n';
}

Deno.serve(async (req) => {
  const t = new URL(req.url).searchParams.get('t') || '';
  if (req.method !== 'GET' || !/^[0-9a-f]{64}$/.test(t)) return new Response('Not found', { status: 404 });
  const sb = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  const { data, error } = await sb.rpc('calendar_feed_events', { p_token: t });
  if (error) return new Response('Error', { status: 500 });
  // a wrong, replaced or turned-off link looks the same as an address that never existed
  if (!data) return new Response('Not found', { status: 404 });
  return new Response(ics(data), {
    headers: { 'content-type': 'text/calendar; charset=utf-8', 'content-disposition': 'inline; filename="archiflow.ics"', 'cache-control': 'private, max-age=300' },
  });
});
