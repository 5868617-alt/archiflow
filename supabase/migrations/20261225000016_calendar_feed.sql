-- Calendar subscription link: each staff member can get a private address that Google Calendar,
-- Outlook or the iPhone calendar subscribe to. It shows the meetings and milestones of the projects
-- that person can see, and their own open tasks with a due date. One-way: the calendar only reads.
--
-- The address carries a long random secret. Only its SHA-256 is stored, so the link is shown once
-- when created; making a new one replaces the old one, and it can be turned off at any time.

create table public.calendar_feeds (
  id uuid primary key default gen_random_uuid(),
  office_id uuid not null references public.offices(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  token_hash text not null unique,
  created_at timestamptz not null default now(),
  last_used_at timestamptz,
  unique (office_id, user_id)
);
create index calendar_feeds_user_idx on public.calendar_feeds(user_id);
alter table public.calendar_feeds enable row level security;
-- a person sees only whether they have a link (never the secret, which is not stored)
create policy calendar_feeds_select on public.calendar_feeds for select to authenticated using (user_id = (select auth.uid()) and (select private.is_staff(office_id)));
-- written only through the functions below
create policy calendar_feeds_insert on public.calendar_feeds for insert to authenticated with check (false);
create policy calendar_feeds_update on public.calendar_feeds for update to authenticated using (false);
create policy calendar_feeds_delete on public.calendar_feeds for delete to authenticated using (false);
revoke all on public.calendar_feeds from anon;
revoke insert, update, delete on public.calendar_feeds from authenticated;

create or replace function private.feed_hash(p_token text) returns text
language sql immutable set search_path = '' as $$
  select encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex')
$$;

/** creates (or replaces) the signed-in person's link for this office and returns the secret once */
create or replace function public.calendar_feed_create(p_office uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare uid uuid := private.require_auth(); t text;
begin
  if not private.is_staff(p_office) then raise exception 'not allowed' using errcode = '42501'; end if;
  t := replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '');
  insert into public.calendar_feeds(office_id, user_id, token_hash) values (p_office, uid, private.feed_hash(t))
  on conflict (office_id, user_id) do update set token_hash = excluded.token_hash, created_at = now(), last_used_at = null;
  return t;
end $$;

/** turns the signed-in person's link off */
create or replace function public.calendar_feed_revoke(p_office uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare uid uuid := private.require_auth();
begin
  if not private.is_staff(p_office) then raise exception 'not allowed' using errcode = '42501'; end if;
  delete from public.calendar_feeds where office_id = p_office and user_id = uid;
end $$;

/** for the calendar-feed edge function only (service role): the events behind a secret, or null.
 *  Visibility is the person's own: the same checks as the app, evaluated as that person. */
create or replace function public.calendar_feed_events(p_token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare f record; prev text := current_setting('request.jwt.claims', true); res jsonb;
begin
  select * into f from public.calendar_feeds where token_hash = private.feed_hash(p_token);
  if f.id is null or length(coalesce(p_token, '')) < 32 then return null; end if;
  -- act as the link's owner. The secret stands in for the sign-in (and its two-factor step), and
  -- membership is checked again: someone who left the office gets nothing.
  perform set_config('request.jwt.claims', jsonb_build_object('sub', f.user_id, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  if not private.is_staff(f.office_id) then perform set_config('request.jwt.claims', coalesce(prev, ''), true); return null; end if;
  update public.calendar_feeds set last_used_at = now() where id = f.id;
  select jsonb_build_object('office', o.name, 'events', coalesce((
    select jsonb_agg(e) from (
      select jsonb_build_object('uid', 'm-' || m.id, 'title', m.title || coalesce(' · ' || p.name, ''), 'start', m.starts_at, 'end', m.ends_at,
                                'location', coalesce(m.location, ''), 'allDay', false) e
      from public.meetings m left join public.projects p on p.id = m.project_id
      where m.office_id = f.office_id and m.status <> 'cancelled' and m.starts_at > now() - interval '60 days'
        and (m.project_id is null or private.can_view_project(m.project_id))
      union all
      select jsonb_build_object('uid', 'ms-' || ms.id, 'title', 'אבן דרך: ' || ms.title || ' · ' || p.name, 'start', ms.due_date, 'allDay', true)
      from public.milestones ms join public.projects p on p.id = ms.project_id
      where ms.office_id = f.office_id and not ms.done and ms.due_date > current_date - 60 and private.can_view_project(ms.project_id)
      union all
      select jsonb_build_object('uid', 't-' || t.id, 'title', 'משימה: ' || t.title, 'start', t.due_date, 'allDay', true)
      from public.tasks t
      where t.office_id = f.office_id and t.assignee_id = f.user_id and t.status <> 'done' and t.due_date is not null and t.due_date > current_date - 60
        and (t.project_id is null or private.can_view_project(t.project_id))
    ) x), '[]'::jsonb)) into res
  from public.offices o where o.id = f.office_id;
  perform set_config('request.jwt.claims', coalesce(prev, ''), true);
  return res;
end $$;

revoke all on function private.feed_hash(text) from public, anon, authenticated;
revoke all on function public.calendar_feed_create(uuid) from public, anon;
revoke all on function public.calendar_feed_revoke(uuid) from public, anon;
revoke all on function public.calendar_feed_events(text) from public, anon, authenticated;
grant execute on function public.calendar_feed_create(uuid) to authenticated;
grant execute on function public.calendar_feed_revoke(uuid) to authenticated;
grant execute on function public.calendar_feed_events(text) to service_role;
