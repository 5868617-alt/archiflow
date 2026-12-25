-- Fee proposals with a signature in the client portal.
-- The office writes a proposal (usually from the project's phases and their fees), sends it, and the
-- client reads it in the portal and signs by typing their name and confirming – or declines with a note.
-- Status, sending and signing change only through the functions below. The signature stores who signed
-- (portal account and contact), the typed name, the time, and a SHA-256 of exactly what was signed.

create type public.proposal_status as enum ('draft', 'sent', 'signed', 'declined', 'cancelled');

create table public.proposals (
  id uuid primary key default gen_random_uuid(),
  office_id uuid not null references public.offices(id) on delete cascade,
  project_id uuid not null references public.projects(id) on delete cascade,
  title text not null check (length(trim(title)) between 1 and 200),
  intro text not null default '' check (length(intro) <= 4000),
  items jsonb not null default '[]' check (jsonb_typeof(items) = 'array' and jsonb_array_length(items) <= 50),
  total numeric(14, 2) not null default 0,
  vat_included boolean not null default false,
  terms text not null default '' check (length(terms) <= 8000),
  valid_until date not null default (current_date + 30),
  status public.proposal_status not null default 'draft',
  sent_at timestamptz,
  signed_at timestamptz,
  signed_contact_id uuid references public.client_contacts(id) on delete set null,
  signed_user_id uuid references auth.users(id) on delete set null,
  signer_name text,
  signed_hash text,
  client_comment text,
  created_by uuid references auth.users(id) default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index proposals_office_idx on public.proposals(office_id);
create index proposals_project_idx on public.proposals(project_id);
create index proposals_contact_idx on public.proposals(signed_contact_id);
create index proposals_signed_user_idx on public.proposals(signed_user_id);
create index proposals_created_by_idx on public.proposals(created_by);

create trigger same_office before insert or update on public.proposals
  for each row execute function private.same_office_check('project_id', 'projects', 'signed_contact_id', 'client_contacts');
create trigger immutable_office before update on public.proposals for each row execute function private.immutable_office_id();
create trigger touch before update on public.proposals for each row execute function private.touch_updated_at();

-- the total is always the sum of the items (never typed separately)
create or replace function private.proposal_total() returns trigger language plpgsql set search_path = '' as $$
begin
  new.total := coalesce((select sum(coalesce((x ->> 'amount')::numeric, 0)) from jsonb_array_elements(new.items) x), 0);
  return new;
end $$;
create trigger proposal_total before insert or update of items on public.proposals for each row execute function private.proposal_total();

-- status and signature columns: only inside the functions below
create or replace function private.guard_proposal() returns trigger language plpgsql set search_path = '' as $$
begin
  if private.rpc_context() or auth.uid() is null then return new; end if;
  if tg_op = 'INSERT' then
    if new.status <> 'draft' or new.sent_at is not null or new.signed_at is not null or new.signer_name is not null or new.signed_hash is not null
       or new.signed_contact_id is not null or new.signed_user_id is not null or new.client_comment is not null then
      raise exception 'a new proposal starts as a draft' using errcode = '42501';
    end if;
  elsif new.status is distinct from old.status or new.sent_at is distinct from old.sent_at or new.signed_at is distinct from old.signed_at
     or new.signer_name is distinct from old.signer_name or new.signed_hash is distinct from old.signed_hash
     or new.signed_contact_id is distinct from old.signed_contact_id or new.signed_user_id is distinct from old.signed_user_id
     or new.client_comment is distinct from old.client_comment then
    raise exception 'proposal status changes only by sending, signing or cancelling' using errcode = '42501';
  end if;
  return new;
end $$;
create trigger guard_status before insert or update on public.proposals for each row execute function private.guard_proposal();

alter table public.proposals enable row level security;
-- office: people who see fees on that project. Client: anything that was sent to them (never drafts).
create policy proposals_select on public.proposals for select to authenticated using (
  ((select private.can_see_finance(office_id)) and (select private.can_view_project(project_id)))
  or (status in ('sent', 'signed', 'declined') and (select private.is_project_client(project_id)))
);
create policy proposals_insert on public.proposals for insert to authenticated with check (
  (select private.can_see_finance(office_id)) and (select private.can_view_project(project_id)) and (select private.can_write(office_id))
);
-- content is editable only while it is a draft; after sending, what the client sees is fixed
create policy proposals_update on public.proposals for update to authenticated
  using (status = 'draft' and (select private.can_see_finance(office_id)) and (select private.can_view_project(project_id)) and (select private.can_write(office_id)))
  with check (status = 'draft' and (select private.can_see_finance(office_id)) and (select private.can_view_project(project_id)) and (select private.can_write(office_id)));
create policy proposals_delete on public.proposals for delete to authenticated
  using (status = 'draft' and (select private.can_see_finance(office_id)) and (select private.can_view_project(project_id)) and (select private.can_write(office_id)));
revoke all on public.proposals from anon;

-- what exactly is signed: title, intro, items, total, VAT note, terms and the validity date
create or replace function private.proposal_hash(p public.proposals) returns text language sql immutable set search_path = '' as $$
  select encode(sha256(convert_to(jsonb_build_object('title', p.title, 'intro', p.intro, 'items', p.items, 'total', p.total,
    'vat_included', p.vat_included, 'terms', p.terms, 'valid_until', p.valid_until)::text, 'UTF8')), 'hex')
$$;

create or replace function public.send_proposal(p_proposal uuid)
returns int language plpgsql security definer set search_path = '' as $$
declare r public.proposals; p record; c record; n int := 0;
begin
  perform private.require_auth();
  select * into r from public.proposals where id = p_proposal for update;
  if r.id is null or not private.can_see_finance(r.office_id) or not private.can_view_project(r.project_id) or not private.can_write(r.office_id) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  if r.status <> 'draft' then raise exception 'already sent' using errcode = '22023'; end if;
  if jsonb_array_length(r.items) = 0 or r.total <= 0 then raise exception 'a proposal needs at least one item with an amount' using errcode = '22023'; end if;
  if r.valid_until < current_date then raise exception 'the validity date has passed' using errcode = '22023'; end if;
  select * into p from public.projects where id = r.project_id;
  perform private.rpc_on();
  update public.proposals set status = 'sent', sent_at = now() where id = r.id;
  perform private.rpc_off();
  for c in select ct.* from public.client_contacts ct where ct.client_id = p.client_id and ct.portal_status = 'active' loop
    perform private.enqueue_email(r.office_id, c.email, 'proposal', 'הצעת מחיר: ' || r.title,
      jsonb_build_object('project', p.name, 'office', (select name from public.offices where id = r.office_id)), '/portal/proposals');
    perform private.notify(r.office_id, c.user_id, 'approval', 'הצעת מחיר מחכה לחתימה', r.title, '/portal/proposals');
    n := n + 1;
  end loop;
  perform private.log_activity(r.office_id, r.project_id, 'note', jsonb_build_object('text', 'נשלחה הצעת מחיר: ' || r.title), '/projects/' || p.id || '/proposals');
  return n;
end $$;

create or replace function public.sign_proposal(p_proposal uuid, p_name text, p_agree boolean)
returns text language plpgsql security definer set search_path = '' as $$
declare uid uuid := private.require_auth(); r public.proposals; c record; p record; h text;
begin
  select * into r from public.proposals where id = p_proposal for update;
  if r.id is null or not private.is_project_client(r.project_id) then raise exception 'not allowed' using errcode = '42501'; end if;
  select * into p from public.projects where id = r.project_id;
  select * into c from public.client_contacts where client_id = p.client_id and user_id = uid and portal_status = 'active' limit 1;
  if c.id is null then raise exception 'not allowed' using errcode = '42501'; end if;
  if r.status <> 'sent' then raise exception 'this proposal cannot be signed now' using errcode = '22023'; end if;
  if r.valid_until < current_date then raise exception 'the proposal has expired' using errcode = '22023'; end if;
  if not coalesce(p_agree, false) then raise exception 'please confirm' using errcode = '22023'; end if;
  if length(trim(coalesce(p_name, ''))) < 2 or length(p_name) > 120 then raise exception 'please type your full name' using errcode = '22023'; end if;
  h := private.proposal_hash(r);
  perform private.rpc_on();
  update public.proposals set status = 'signed', signed_at = now(), signed_contact_id = c.id, signed_user_id = uid, signer_name = trim(p_name), signed_hash = h
   where id = r.id;
  perform private.rpc_off();
  perform private.notify(r.office_id, r.created_by, 'approval', c.name || ' חתם/ה על הצעת המחיר', r.title, '/projects/' || p.id || '/proposals');
  if p.lead_id is distinct from r.created_by then
    perform private.notify(r.office_id, p.lead_id, 'approval', c.name || ' חתם/ה על הצעת המחיר', r.title, '/projects/' || p.id || '/proposals');
  end if;
  perform private.log_activity(r.office_id, r.project_id, 'note', jsonb_build_object('text', 'הצעת המחיר "' || r.title || '" נחתמה על ידי ' || trim(p_name)), '/projects/' || p.id || '/proposals');
  return h;
end $$;

create or replace function public.decline_proposal(p_proposal uuid, p_comment text)
returns void language plpgsql security definer set search_path = '' as $$
declare uid uuid := private.require_auth(); r public.proposals; c record; p record;
begin
  select * into r from public.proposals where id = p_proposal for update;
  if r.id is null or not private.is_project_client(r.project_id) then raise exception 'not allowed' using errcode = '42501'; end if;
  select * into p from public.projects where id = r.project_id;
  select * into c from public.client_contacts where client_id = p.client_id and user_id = uid and portal_status = 'active' limit 1;
  if c.id is null then raise exception 'not allowed' using errcode = '42501'; end if;
  if r.status <> 'sent' then raise exception 'this proposal cannot be declined now' using errcode = '22023'; end if;
  if length(trim(coalesce(p_comment, ''))) = 0 then raise exception 'a comment is required' using errcode = '22023'; end if;
  if length(p_comment) > 2000 then raise exception 'comment too long' using errcode = '22001'; end if;
  perform private.rpc_on();
  update public.proposals set status = 'declined', client_comment = trim(p_comment), signed_contact_id = c.id where id = r.id;
  perform private.rpc_off();
  perform private.notify(r.office_id, r.created_by, 'approval', c.name || ' ביקש/ה שינוי בהצעת המחיר', r.title || ' – "' || trim(p_comment) || '"', '/projects/' || p.id || '/proposals');
  perform private.log_activity(r.office_id, r.project_id, 'note', jsonb_build_object('text', 'הלקוח ביקש שינוי בהצעת המחיר "' || r.title || '"'), '/projects/' || p.id || '/proposals');
end $$;

-- the office takes back a proposal that was sent and not signed (to send a corrected one)
create or replace function public.cancel_proposal(p_proposal uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare r public.proposals;
begin
  perform private.require_auth();
  select * into r from public.proposals where id = p_proposal for update;
  if r.id is null or not private.can_see_finance(r.office_id) or not private.can_view_project(r.project_id) or not private.can_write(r.office_id) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  if r.status not in ('sent', 'declined') then raise exception 'only a sent, unsigned proposal can be cancelled' using errcode = '22023'; end if;
  perform private.rpc_on();
  update public.proposals set status = 'cancelled' where id = r.id;
  perform private.rpc_off();
  perform private.log_activity(r.office_id, r.project_id, 'note', jsonb_build_object('text', 'הצעת המחיר "' || r.title || '" בוטלה'), '/projects/' || r.project_id || '/proposals');
end $$;

revoke all on function private.proposal_hash(public.proposals) from public, anon;
revoke execute on function public.send_proposal(uuid), public.sign_proposal(uuid, text, boolean), public.decline_proposal(uuid, text), public.cancel_proposal(uuid) from public, anon;
grant execute on function public.send_proposal(uuid), public.sign_proposal(uuid, text, boolean), public.decline_proposal(uuid, text), public.cancel_proposal(uuid) to authenticated;

-- ---------------------------------------------------------------- one-call load includes proposals (rest unchanged from migration 012)
create or replace function public.app_snapshot(p_office uuid default null)
returns jsonb language plpgsql stable security invoker set search_path = '' as $$
declare
  out jsonb := '{}';
  t text; q text; rows jsonb;
  office_tables text[] := array[
    'office_settings', 'office_members', 'invitations', 'clients', 'client_contacts', 'projects', 'project_assignments', 'milestones',
    'tasks', 'task_checklist_items', 'task_comments', 'work_templates', 'work_template_items', 'plans', 'plan_versions', 'plan_annotations',
    'suppliers', 'spec_items', 'spec_alternatives', 'spec_versions', 'documents', 'document_versions', 'approvals',
    'meetings', 'meeting_attendees', 'meeting_contacts', 'meeting_suppliers', 'absences', 'purchase_orders', 'purchase_order_items',
    'budget_lines', 'expenses', 'fee_milestones', 'messages', 'office_subscriptions', 'invoices', 'support_tickets', 'ticket_messages',
    'project_phases', 'permits', 'project_consultants', 'time_entries', 'member_rates', 'site_visits', 'site_findings',
    'client_briefs', 'mood_items', 'library_items', 'proposals'];
  global_tables text[] := array['subscription_plans', 'plan_features', 'feature_definitions', 'announcements', 'retention_policies'];
begin
  if auth.uid() is null then raise exception 'not authenticated' using errcode = '28000'; end if;
  foreach t in array office_tables loop
    q := format('select coalesce(jsonb_agg(to_jsonb(r_)), ''[]'') from public.%I r_', t);
    if p_office is not null then q := q || ' where r_.office_id = $1'; end if;
    execute q into rows using p_office;
    out := out || jsonb_build_object(t, rows);
  end loop;
  foreach t in array global_tables loop
    execute format('select coalesce(jsonb_agg(to_jsonb(r_)), ''[]'') from public.%I r_', t) into rows;
    out := out || jsonb_build_object(t, rows);
  end loop;

  out := out || jsonb_build_object(
    'offices', (select coalesce(jsonb_agg(to_jsonb(o)), '[]') from public.offices o where p_office is null or o.id = p_office),
    'profiles', (select coalesce(jsonb_agg(to_jsonb(p)), '[]') from public.profiles p),
    'notifications', (select coalesce(jsonb_agg(to_jsonb(n) order by n.created_at desc), '[]')
                      from (select * from public.notifications n where n.user_id = auth.uid() and (p_office is null or n.office_id = p_office or n.office_id is null)
                            order by n.created_at desc limit 200) n),
    'notification_preferences', (select coalesce(jsonb_agg(to_jsonb(np)), '[]') from public.notification_preferences np where np.user_id = auth.uid()),
    'activity_log', (select coalesce(jsonb_agg(to_jsonb(a) order by a.created_at desc), '[]')
                     from (select * from public.activity_log a where p_office is null or a.office_id = p_office order by a.created_at desc limit 300) a),
    'audit_log', (select coalesce(jsonb_agg(to_jsonb(a) order by a.created_at desc), '[]')
                  from (select a.id, a.office_id, a.actor_id, a.actor_is_super_admin, a.action, a.table_name, a.record_id, a.created_at
                        from public.audit_log a where p_office is null or a.office_id = p_office order by a.created_at desc limit 300) a),
    'email_outbox', (select coalesce(jsonb_agg(to_jsonb(e) order by e.created_at desc), '[]')
                     from (select e.id, e.office_id, e.to_email, e.template, e.subject, e.related_link, e.status, e.created_at, e.sent_at
                           from public.email_outbox e where p_office is null or e.office_id = p_office order by e.created_at desc limit 100) e),
    'subscription_events', (select coalesce(jsonb_agg(to_jsonb(s) order by s.created_at), '[]')
                            from public.subscription_events s where p_office is null or s.office_id = p_office),
    'pricing_changes', (select coalesce(jsonb_agg(to_jsonb(c) order by c.created_at desc), '[]') from (select * from public.pricing_changes order by created_at desc limit 200) c),
    'system_events', (select coalesce(jsonb_agg(to_jsonb(s) order by s.created_at desc), '[]') from (select * from public.system_events order by created_at desc limit 200) s),
    'branding', case when p_office is null then null else public.office_branding(p_office) end
  );
  return out;
end $$;
