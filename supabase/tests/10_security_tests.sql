-- ArchiFlow – security test suite.
-- Each block logs in as a user (exactly like PostgREST: role + JWT claims), runs reads/writes,
-- and asserts the result. Everything is rolled back. Output: lines starting with PASS / FAIL.

\set QUIET on
\set ON_ERROR_STOP on
create schema if not exists tests;
grant usage on schema tests to anon, authenticated;

create or replace function tests.email(p uuid) returns text language sql security definer set search_path = '' as $$ select email from auth.users where id = p $$;

create or replace function tests.login(p_user text) returns void language plpgsql as $$
declare ids jsonb := '{
  "michal":"11111111-0000-4000-8000-000000000001","yoav":"11111111-0000-4000-8000-000000000002",
  "noa":"11111111-0000-4000-8000-000000000003","ori":"11111111-0000-4000-8000-000000000004",
  "shira":"11111111-0000-4000-8000-000000000005","dana":"11111111-0000-4000-8000-000000000021",
  "yael":"11111111-0000-4000-8000-000000000022","ronit":"11111111-0000-4000-8000-000000000023",
  "avital":"11111111-0000-4000-8000-000000000031","zvi":"11111111-0000-4000-8000-000000000032",
  "ron":"11111111-0000-4000-8000-000000000099"}';
declare uid text; mail text;
begin
  if p_user = 'anon' then
    perform set_config('request.jwt.claims', '{"role":"anon"}', true);
    perform set_config('role', 'anon', true);
    return;
  end if;
  uid := ids ->> p_user;
  mail := tests.email(uid::uuid);
  perform set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated', 'email', mail)::text, true);
  perform set_config('role', 'authenticated', true);
end $$;

create or replace function tests.ok(cond boolean, name text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(cond, false) then 'PASS ' else 'FAIL ' end || name;
end $$;

create or replace function tests.n(q text) returns bigint language plpgsql as $$
declare r bigint; begin execute 'select count(*) from (' || q || ') x' into r; return r; end $$;

-- runs a statement that must fail (permission error, RLS violation, trigger, or affects 0 rows)
create or replace function tests.denied(q text, name text) returns void language plpgsql as $$
declare rc bigint;
begin
  execute q; get diagnostics rc = row_count;
  raise notice '%', case when rc = 0 then 'PASS ' else 'FAIL ' end || name || case when rc = 0 then ' (0 rows affected)' else ' (statement succeeded: ' || rc || ' rows)' end;
exception when others then
  raise notice 'PASS % (%)', name, left(sqlerrm, 90);
end $$;

-- runs a statement that must succeed
create or replace function tests.allowed(q text, name text) returns void language plpgsql as $$
declare rc bigint;
begin
  execute q; get diagnostics rc = row_count;
  raise notice '%', case when rc > 0 or q ilike 'select%' then 'PASS ' else 'FAIL ' end || name || ' (' || rc || ' rows)';
exception when others then
  raise notice 'FAIL % (%)', name, sqlerrm;
end $$;
grant execute on all functions in schema tests to anon, authenticated;

\echo '--- anonymous visitor'
begin;
select tests.login('anon');
select tests.ok(tests.n('select * from public.subscription_plans') = 2, 'anon reads the public pricing catalogue');
select tests.denied('select * from public.projects', 'anon cannot read projects');
select tests.denied('select * from public.profiles', 'anon cannot read profiles');
select tests.denied('select * from storage.objects', 'anon cannot list files');
select tests.denied($$select public.create_office('x')$$, 'anon cannot call RPCs');
rollback;

\echo '--- office owner (Michal)'
begin;
select tests.login('michal');
select tests.ok(tests.n('select * from public.projects') = 3, 'owner sees all 3 projects of her office');
select tests.ok(tests.n('select * from public.projects where office_id = ''a0000000-0000-4000-8000-000000000002''') = 0, 'owner sees nothing of another office');
select tests.ok(tests.n('select * from public.expenses') = 2, 'owner sees expenses');
select tests.ok(tests.n('select * from public.fee_milestones') = 2, 'owner sees fee milestones');
select tests.ok(tests.n('select * from public.documents') = 3, 'owner sees owners-only documents');
select tests.ok(tests.n('select * from public.invoices') = 0 and tests.n('select * from public.office_subscriptions') = 1, 'owner sees her subscription only');
select tests.ok(tests.n('select * from public.audit_log where office_id <> ''a0000000-0000-4000-8000-000000000001''') = 0, 'owner audit log is scoped to her office');
select tests.allowed($$update public.office_settings set member_can_see_finance = true where office_id = 'a0000000-0000-4000-8000-000000000001'$$, 'owner changes office permission settings');
select tests.denied($$insert into public.tasks(office_id, project_id, title) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000011', 'cross-office')$$, 'cannot attach a task to another office''s project');
select tests.denied($$insert into public.tasks(office_id, title) values ('a0000000-0000-4000-8000-000000000002', 'into other office')$$, 'cannot write into another office');
select tests.denied($$update public.projects set office_id = 'a0000000-0000-4000-8000-000000000002' where id = 'e0000000-0000-4000-8000-000000000001'$$, 'office_id is immutable');
select tests.denied($$update public.projects set status = 'completed' where id = 'e0000000-0000-4000-8000-000000000001'$$, 'project status cannot be changed directly');
select tests.allowed($$select public.set_project_status('e0000000-0000-4000-8000-000000000003', 'pending_approval', 'נשלח לאישור')$$, 'owner changes status through set_project_status()');
select tests.ok(tests.n($$select * from public.project_status_history where project_id = 'e0000000-0000-4000-8000-000000000003'$$) = 1, 'status change written to history');
select tests.denied($$update public.spec_items set status = 'approved' where id = '50000000-0000-4000-8000-000000000008'$$, 'staff cannot mark a spec as client-approved');
select tests.denied($$update public.plan_versions set status = 'approved' where id = '71000000-0000-4000-8000-000000000002'$$, 'staff cannot mark a plan as client-approved');
select tests.denied($$insert into public.approvals(office_id, project_id, kind, title, contact_id, status) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 'spec', 'fake', 'd0000000-0000-4000-8000-000000000001', 'approved')$$, 'approvals cannot be inserted directly');
select tests.denied($$update public.office_subscriptions set plan_id = 'pro', status = 'active'$$, 'owner cannot change her own subscription row');
select tests.denied($$update public.profiles set is_super_admin = true where id = auth.uid()$$, 'cannot grant herself super admin');
rollback;

\echo '--- office admin (Yoav)'
begin;
select tests.login('yoav');
select tests.ok(tests.n('select * from public.projects') = 3, 'admin sees all office projects');
select tests.denied($$update public.office_members set role = 'admin' where user_id = '11111111-0000-4000-8000-000000000005'$$, 'admin cannot grant admin (owner only)');
select tests.denied($$update public.office_members set role = 'member' where user_id = '11111111-0000-4000-8000-000000000001'$$, 'admin cannot demote the owner');
select tests.denied($$update public.office_members set status = 'disabled' where user_id = '11111111-0000-4000-8000-000000000002'$$, 'nobody changes their own membership');
select tests.allowed($$update public.office_members set status = 'disabled' where user_id = '11111111-0000-4000-8000-000000000006'$$, 'admin disables a member');
select tests.denied($$update public.office_settings set member_can_see_finance = true$$, 'admin cannot change permission settings (owner only)');
select tests.denied($$select public.invite_member('a0000000-0000-4000-8000-000000000001', 'new.admin@example.com', 'x', 'admin')$$, 'admin cannot invite another admin');
select tests.allowed($$select public.invite_member('a0000000-0000-4000-8000-000000000001', 'adi@example.com', 'עדי גולן', 'member')$$, 'admin invites a member');
select tests.ok(tests.n($$select id from public.email_outbox where template = 'team_invite'$$) = 1, 'invitation email queued in the outbox');
select tests.denied($$select payload from public.email_outbox$$, 'outbox payload (invite token) is not readable');
select tests.ok(tests.n('select * from public.invoices') = 0, 'admin does not see invoices by default');
select tests.denied($$select public.request_cancellation('a0000000-0000-4000-8000-000000000001', 'test')$$, 'admin cannot cancel the subscription by default');
rollback;

\echo '--- team member (Shira): assigned to 2 of 3 projects, no finance'
begin;
select tests.login('shira');
select tests.ok(tests.n('select * from public.projects') = 2, 'member sees only her 2 assigned projects');
select tests.ok(tests.n($$select * from public.projects where id = 'e0000000-0000-4000-8000-000000000002'$$) = 0, 'member does not see an unassigned project');
select tests.ok(tests.n($$select * from public.tasks where project_id = 'e0000000-0000-4000-8000-000000000002'$$) = 0, 'member does not see tasks of unassigned project');
select tests.ok(tests.n('select * from public.expenses') = 0 and tests.n('select * from public.budget_lines') = 0, 'member sees no budgets or expenses');
select tests.ok(tests.n('select * from public.fee_milestones') = 0, 'member sees no fees');
select tests.ok(tests.n('select * from public.project_finance') = 0, 'member gets nothing from the finance view');
select tests.ok(tests.n('select * from public.documents') = 1, 'member sees team document only, not owners-only documents');
select tests.ok(tests.n('select * from public.audit_log') = 0, 'member cannot read the audit log');
select tests.allowed($$insert into public.tasks(office_id, project_id, title, assignee_id) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 'משימה חדשה', '11111111-0000-4000-8000-000000000004')$$, 'member creates a task in her project');
select tests.ok(tests.n($$select * from public.notifications where user_id = '11111111-0000-4000-8000-000000000004'$$) = 0, 'member cannot read colleagues'' notifications');
select tests.denied($$insert into public.tasks(office_id, project_id, title) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000002', 'x')$$, 'member cannot write into an unassigned project');
select tests.denied($$insert into public.tasks(office_id, project_id, title, assignee_id) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 'x', '11111111-0000-4000-8000-000000000031')$$, 'cannot assign a task to a user outside the office');
select tests.denied($$select public.set_project_status('e0000000-0000-4000-8000-000000000001', 'completed')$$, 'member cannot change project status');
select tests.denied($$update public.office_members set role = 'admin' where user_id = auth.uid()$$, 'member cannot promote herself');
select tests.denied($$insert into public.office_members(office_id, user_id, role) values ('a0000000-0000-4000-8000-000000000002', auth.uid(), 'owner')$$, 'member cannot join another office');
select tests.denied($$insert into public.expenses(office_id, project_id, expense_date, category, description, amount) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', current_date, 'x', 'x', 10)$$, 'member cannot record expenses');
select tests.denied($$select * from public.client_budget_summary('e0000000-0000-4000-8000-000000000001')$$, 'member cannot read budget summary RPC');
rollback;

\echo '--- configurable assumption: owner allows members to see finance'
begin;
update public.office_settings set member_can_see_finance = true where office_id = 'a0000000-0000-4000-8000-000000000001';
select tests.login('shira');
select tests.ok(tests.n('select * from public.expenses') = 2, 'member sees finance once the owner enables it');
select tests.ok(tests.n('select * from public.fee_milestones') = 0, 'fees stay owner/admin only');
rollback;

\echo '--- client (Dana): active portal user of the Cohen project'
begin;
select tests.login('dana');
select tests.ok(tests.n('select * from public.projects') = 1, 'client sees only her own project');
select tests.ok(tests.n('select * from public.plans') = 1, 'client sees only shared plans');
select tests.ok(tests.n('select * from public.plan_versions') = 1, 'client sees only the latest version of a shared plan');
select tests.ok(tests.n('select * from public.plan_annotations') = 0, 'client never sees internal annotations');
select tests.ok(tests.n('select * from public.spec_items') = 2, 'client sees shared spec items only');
select tests.ok(tests.n('select * from public.spec_alternatives') = 1, 'client sees alternatives of shared items');
select tests.ok(tests.n('select * from public.documents') = 1, 'client sees the shared document only');
select tests.ok(tests.n('select * from public.tasks') = 0, 'client sees no internal tasks');
select tests.ok(tests.n('select * from public.expenses') = 0 and tests.n('select * from public.budget_lines') = 0, 'client sees no expenses or budget lines');
select tests.ok(tests.n('select * from public.purchase_orders') = 0 and tests.n('select * from public.suppliers') = 0, 'client sees no procurement data');
select tests.ok(tests.n('select * from public.fee_milestones') = 0, 'client sees no fee data');
select tests.ok(tests.n('select * from public.clients') = 1, 'client sees only her own client record');
select tests.ok(tests.n('select * from public.approvals') = 1, 'client sees approvals of her project only');
select tests.ok(tests.n('select * from public.messages') = 2, 'client sees her project conversation');
select tests.ok(tests.n('select * from public.profiles') >= 7, 'client sees studio team names');
select tests.ok(tests.n('select * from public.office_members') = 0, 'client cannot list office membership');
select tests.denied($$select * from public.client_budget_summary('e0000000-0000-4000-8000-000000000001')$$, 'budget summary hidden while the office has not enabled it');
select tests.denied($$update public.approvals set status = 'approved' where id = '60000000-0000-4000-8000-000000000001'$$, 'client cannot update an approval row directly');
select tests.denied($$update public.spec_items set status = 'approved'$$, 'client cannot update spec items');
select tests.denied($$select public.decide_approval('60000000-0000-4000-8000-000000000001', 'change_requested', '')$$, 'change request requires a comment');
select tests.denied($$insert into public.messages(office_id, project_id, author_id, side, body) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', auth.uid(), 'studio', 'spoof')$$, 'client cannot post as the studio');
select tests.denied($$insert into public.messages(office_id, project_id, author_id, side, body) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', '11111111-0000-4000-8000-000000000002', 'client', 'spoof')$$, 'client cannot post under someone else''s name');
select tests.denied($$insert into public.messages(office_id, project_id, author_id, side, body) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000003', auth.uid(), 'client', 'x')$$, 'client cannot post into another client''s project');
select tests.allowed($$insert into public.messages(office_id, project_id, author_id, side, body) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', auth.uid(), 'client', 'שאלה על התכנית')$$, 'client posts in her project conversation');
select tests.allowed($$select public.decide_approval('60000000-0000-4000-8000-000000000001', 'approved', 'מאשרים')$$, 'client approves through decide_approval()');
select tests.ok((select status::text from public.spec_items where id = '50000000-0000-4000-8000-000000000003') = 'approved', 'approval updates the spec item status');
select tests.denied($$select public.decide_approval('60000000-0000-4000-8000-000000000001', 'rejected', 'שינוי דעה')$$, 'a decision cannot be changed after the fact');
-- storage
select tests.ok(tests.n($$select * from storage.objects where name like '%/v2/A-101.pdf'$$) = 1, 'client can read the latest shared plan file');
select tests.ok(tests.n($$select * from storage.objects where name like '%/v1/A-101.pdf'$$) = 0, 'client cannot read superseded plan files');
select tests.ok(tests.n($$select * from storage.objects where name like '%E-201.dwg'$$) = 0, 'client cannot read internal plan files');
select tests.denied($$insert into storage.objects(bucket_id, name) values ('plans', 'a0000000-0000-4000-8000-000000000001/e0000000-0000-4000-8000-000000000001/x/hack.pdf')$$, 'client cannot upload into project storage');
rollback;

\echo '--- side effects of the client decision (studio view)'
begin;
select tests.login('dana');
select public.decide_approval('60000000-0000-4000-8000-000000000001', 'change_requested', 'אפשר בגוון כהה יותר?');
select tests.login('ori');
select tests.ok(tests.n($$select * from public.notifications where title like '%change_requested%'$$) = 1, 'requester notified of the client decision');
select tests.ok(tests.n($$select * from public.activity_log where action = 'approval_decided'$$) = 1, 'decision recorded in the activity log');
select tests.login('michal');
select tests.ok(tests.n($$select * from public.audit_log where table_name = 'approvals' and action = 'update'$$) >= 1, 'decision recorded in the audit log');
rollback;

\echo '--- other clients'
begin;
select tests.login('yael');
select tests.ok(tests.n('select * from public.projects') = 1, 'Yael sees only the Friedman project');
select tests.ok(tests.n($$select * from public.approvals where id = '60000000-0000-4000-8000-000000000001'$$) = 0, 'Yael cannot see Dana''s approvals');
select tests.denied($$select public.decide_approval('60000000-0000-4000-8000-000000000001', 'approved', null)$$, 'Yael cannot decide Dana''s approval');
select tests.login('ronit');
select tests.ok(tests.n('select * from public.projects') = 0, 'suspended portal user sees nothing');
select tests.login('zvi');
select tests.ok(tests.n('select * from public.projects') = 0, 'client of an office on Starter (no portal) sees nothing');
rollback;

\echo '--- feature gating by plan (office 2 is on Starter)'
begin;
select tests.login('avital');
select tests.ok(tests.n('select * from public.projects') = 1, 'Starter owner sees her own project');
select tests.ok(tests.n('select * from public.tasks') = 1, 'Starter owner sees only her own tasks');
select tests.denied($$insert into public.purchase_orders(office_id, project_id, supplier_id, number) select 'a0000000-0000-4000-8000-000000000002', 'e0000000-0000-4000-8000-000000000011', id, 'PO-1' from public.suppliers limit 1$$, 'procurement blocked on Starter');
select tests.denied($$select public.invite_client_contact('d0000000-0000-4000-8000-000000000011')$$, 'client portal invitations blocked on Starter');
select tests.allowed($$select public.invite_member('a0000000-0000-4000-8000-000000000002', 'a@example.com', 'A', 'member')$$, 'Starter: 2nd user allowed');
select tests.allowed($$select public.invite_member('a0000000-0000-4000-8000-000000000002', 'b@example.com', 'B', 'member')$$, 'Starter: 3rd user allowed');
select tests.denied($$select public.invite_member('a0000000-0000-4000-8000-000000000002', 'c@example.com', 'C', 'member')$$, 'Starter: 4th user blocked by plan limit');
rollback;

\echo '--- read-only after cancellation'
begin;
update public.office_subscriptions set status = 'expired' where office_id = 'a0000000-0000-4000-8000-000000000002';
select tests.login('avital');
select tests.ok(tests.n('select * from public.projects') = 1, 'expired office can still read its data');
select tests.denied($$insert into public.tasks(office_id, title) values ('a0000000-0000-4000-8000-000000000002', 'x')$$, 'expired office cannot write');
rollback;

\echo '--- invitation flow'
begin;
-- owner invites, then the invitee signs up with the same email and accepts using the token from the email
select tests.login('michal');
select public.invite_member('a0000000-0000-4000-8000-000000000001', 'newbie@example.com', 'חדשה', 'member');
reset role;
insert into auth.users (id, email) values ('11111111-0000-4000-8000-000000000077', 'newbie@example.com');
select payload ->> 'token' as tok from public.email_outbox where to_email = 'newbie@example.com' \gset
select set_config('request.jwt.claims', json_build_object('sub', '11111111-0000-4000-8000-000000000077', 'role', 'authenticated', 'email', 'newbie@example.com')::text, true);
select set_config('role', 'authenticated', true);
select tests.denied($$select public.accept_invitation('wrong-token')$$, 'wrong invitation token rejected');
select tests.allowed($$select public.accept_invitation('$$ || :'tok' || $$')$$, 'invitee accepts with the emailed token');
select tests.ok(tests.n('select * from public.projects') = 0, 'new member starts with no project access');
select tests.denied($$select public.accept_invitation('$$ || :'tok' || $$')$$, 'token cannot be reused');
reset role;
select set_config('request.jwt.claims', json_build_object('sub', '11111111-0000-4000-8000-000000000031', 'role', 'authenticated', 'email', 'avital@kav.example.com')::text, true);
select set_config('role', 'authenticated', true);
rollback;

\echo '--- super admin (Ron)'
begin;
select tests.login('ron');
select tests.ok(tests.n('select * from public.offices') = 2, 'super admin sees all offices');
select tests.ok(tests.n('select * from public.office_subscriptions') = 2, 'super admin sees all subscriptions');
select tests.ok(tests.n('select * from public.projects') = 0, 'super admin does NOT see project content');
select tests.ok(tests.n('select * from public.expenses') = 0 and tests.n('select * from public.messages') = 0, 'super admin does NOT see finance or client conversations');
select tests.ok(tests.n('select * from public.support_tickets') = 1, 'super admin sees support tickets');
select tests.allowed($$update public.subscription_plans set price_monthly = 159 where id = 'starter'$$, 'super admin edits a plan price');
select tests.ok(tests.n($$select * from public.pricing_changes where plan_id = 'starter' and new_value = '159.00'$$) = 1, 'price change automatically logged');
select tests.denied($$select public.admin_set_subscription_status('a0000000-0000-4000-8000-000000000002', 'past_due', '')$$, 'manual subscription change requires a note');
select tests.allowed($$select public.admin_set_subscription_status('a0000000-0000-4000-8000-000000000002', 'past_due', 'חיוב נכשל – בדיקה מול הלקוח')$$, 'super admin changes a subscription status with a note');
select tests.ok(tests.n($$select * from public.audit_log where table_name = 'office_subscriptions' and actor_is_super_admin$$) = 1, 'super admin action is audited');
rollback;

\echo '--- regular users cannot use platform powers'
begin;
select tests.login('michal');
select tests.denied($$update public.subscription_plans set price_monthly = 1$$, 'office owner cannot change platform prices');
select tests.denied($$select public.admin_set_subscription_status('a0000000-0000-4000-8000-000000000001', 'active', 'free')$$, 'office owner cannot use super admin RPCs');
select tests.ok(tests.n('select * from public.pricing_changes') = 0, 'office owner cannot read the pricing log');
rollback;

\echo '--- file uploads by staff'
begin;
select tests.login('shira');
select tests.allowed($$insert into storage.objects(bucket_id, name) values ('plans', 'a0000000-0000-4000-8000-000000000001/e0000000-0000-4000-8000-000000000001/r1/A-102.pdf')$$, 'member uploads a plan into her assigned project');
select tests.denied($$insert into storage.objects(bucket_id, name) values ('plans', 'a0000000-0000-4000-8000-000000000001/e0000000-0000-4000-8000-000000000002/r1/x.pdf')$$, 'member cannot upload into an unassigned project');
select tests.denied($$insert into storage.objects(bucket_id, name) values ('plans', 'a0000000-0000-4000-8000-000000000002/e0000000-0000-4000-8000-000000000011/r1/x.pdf')$$, 'member cannot upload into another office');
select tests.denied($$insert into storage.objects(bucket_id, name) values ('plans', 'a0000000-0000-4000-8000-000000000001/e0000000-0000-4000-8000-000000000011/r1/x.pdf')$$, 'path mixing office and foreign project rejected');
select tests.denied($$insert into storage.objects(bucket_id, name) values ('receipts', 'a0000000-0000-4000-8000-000000000001/e0000000-0000-4000-8000-000000000001/r1/r.pdf')$$, 'member without finance cannot upload receipts');
select tests.denied($$insert into storage.objects(bucket_id, name) values ('invoices', 'a0000000-0000-4000-8000-000000000001/office/r1/i.pdf')$$, 'nobody uploads into the invoices bucket from the app');
select tests.denied($$delete from storage.objects where bucket_id = 'plans'$$, 'member cannot delete stored files');
select tests.ok(tests.n($$select * from storage.objects where name like '%E-201.dwg'$$) = 1, 'member reads internal files of her project');
rollback;

\echo '--- sign-up through Supabase Auth'
begin;
set local role supabase_auth_admin;
insert into auth.users (id, email, raw_user_meta_data) values ('11111111-0000-4000-8000-000000000088', 'signup@example.com', '{"full_name":"משתמשת חדשה"}');
reset role;
select tests.ok((select full_name from public.profiles where id = '11111111-0000-4000-8000-000000000088') = 'משתמשת חדשה', 'sign-up as supabase_auth_admin creates the profile');
select tests.ok((select is_super_admin from public.profiles where id = '11111111-0000-4000-8000-000000000088') = false, 'new users are never super admins');
rollback;

\echo '--- first Super Admin bootstrap'
begin;
set local role supabase_auth_admin;
insert into auth.users (id, email) values ('11111111-0000-4000-8000-000000000066', 'shirameren2434@gmail.com');
reset role;
select tests.ok((select is_super_admin from public.profiles where id = '11111111-0000-4000-8000-000000000066') = false, 'bootstrap address is not admin before email confirmation');
set local role supabase_auth_admin;
update auth.users set email_confirmed_at = now() where id = '11111111-0000-4000-8000-000000000066';
reset role;
select tests.ok((select is_super_admin from public.profiles where id = '11111111-0000-4000-8000-000000000066') = true, 'bootstrap address becomes Super Admin once the email is confirmed');
select tests.ok((select count(*) from private.bootstrap_super_admins) = 0, 'bootstrap entry is consumed (one-time)');
set local role supabase_auth_admin;
insert into auth.users (id, email, email_confirmed_at) values ('11111111-0000-4000-8000-000000000067', 'someone.else@example.com', now());
reset role;
select tests.ok((select is_super_admin from public.profiles where id = '11111111-0000-4000-8000-000000000067') = false, 'other confirmed users do not become Super Admin');
rollback;

\echo '--- scheduled jobs'
begin;
update public.office_subscriptions set status = 'trialing', trial_ends_at = now() - interval '1 hour' where office_id = 'a0000000-0000-4000-8000-000000000002';
update public.office_subscriptions set pending_plan_id = 'starter', current_period_end = now() - interval '1 hour' where office_id = 'a0000000-0000-4000-8000-000000000001';
update public.fee_milestones set due_date = current_date - 3 where status = 'requested';
update public.approvals set due_at = current_date where status = 'pending';
select private.run_hourly_jobs();
select private.run_daily_jobs();
select tests.ok((select status::text from public.office_subscriptions where office_id = 'a0000000-0000-4000-8000-000000000002') = 'expired', 'ended trial becomes expired (read-only)');
select tests.ok((select plan_id from public.office_subscriptions where office_id = 'a0000000-0000-4000-8000-000000000001') = 'starter', 'pending downgrade applied after the period end');
select tests.ok((select count(*) from public.fee_milestones where status = 'overdue') = 1, 'requested fee past its due date becomes overdue');
select tests.ok((select count(*) from public.email_outbox where template = 'approval_reminder') = 2, 'approval reminders queued for pending approvals');
select private.run_daily_jobs();
select tests.ok((select count(*) from public.email_outbox where template = 'approval_reminder') = 2, 'reminders are not duplicated on the same day');
select tests.login('michal');
select tests.denied('select private.run_daily_jobs()', 'users cannot run scheduled jobs');
rollback;

\echo '--- platform overview and user context'
begin;
select tests.login('ron');
select tests.ok(tests.n('select * from public.admin_offices_overview()') = 2, 'super admin gets the offices overview');
select tests.ok((select owner_email from public.admin_offices_overview() where id = 'a0000000-0000-4000-8000-000000000001') = 'michal@levibarak.example.co.il', 'overview names the office owner');
select tests.login('michal');
select tests.denied('select * from public.admin_offices_overview()', 'office owner cannot read the platform overview');
select tests.ok((public.my_context() -> 'memberships' -> 0 ->> 'role') = 'owner', 'my_context returns the membership role');
select tests.login('dana');
select tests.ok(jsonb_array_length(public.my_context() -> 'client_contacts') = 1 and jsonb_array_length(public.my_context() -> 'memberships') = 0, 'my_context identifies a portal client');
select tests.login('anon');
select tests.denied('select public.my_context()', 'anon has no context');
rollback;

\echo '--- app snapshot respects RLS'
begin;
select tests.login('shira');
select tests.ok(jsonb_array_length(public.app_snapshot('a0000000-0000-4000-8000-000000000001') -> 'projects') = 2, 'snapshot: member gets only her 2 projects');
select tests.ok(jsonb_array_length(public.app_snapshot('a0000000-0000-4000-8000-000000000001') -> 'expenses') = 0, 'snapshot: member gets no finance');
select tests.login('michal');
select public.invite_member('a0000000-0000-4000-8000-000000000001', 'snap@example.com', 'S', 'member');
select tests.ok(jsonb_array_length(public.app_snapshot('a0000000-0000-4000-8000-000000000001') -> 'email_outbox') = 1
  and not (public.app_snapshot('a0000000-0000-4000-8000-000000000001') -> 'email_outbox' -> 0 ? 'payload'), 'snapshot never exposes outbox payloads (invite tokens)');
select tests.login('dana');
select tests.ok(jsonb_array_length(public.app_snapshot('a0000000-0000-4000-8000-000000000001') -> 'plan_versions') = 1, 'snapshot: client gets only the latest shared plan version');
select tests.ok(jsonb_array_length(public.app_snapshot('a0000000-0000-4000-8000-000000000001') -> 'tasks') = 0, 'snapshot: client gets no internal tasks');
select tests.login('avital');
select tests.ok(jsonb_array_length(public.app_snapshot('a0000000-0000-4000-8000-000000000001') -> 'projects') = 0, 'snapshot: asking for another office returns nothing');
select tests.login('ron');
select tests.ok(jsonb_array_length(public.app_snapshot(null) -> 'projects') = 0 and jsonb_array_length(public.app_snapshot(null) -> 'offices') = 2, 'snapshot: super admin gets offices but no project content');
select tests.login('anon');
select tests.denied('select public.app_snapshot(null)', 'anon cannot call the snapshot');
rollback;

\echo '--- app activity log'
begin;
select tests.login('shira');
select tests.allowed($$select public.app_log_activity('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 'יצירת משימה: בדיקה', '/tasks')$$, 'member logs activity in her project');
select tests.denied($$select public.app_log_activity('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000002', 'x', null)$$, 'member cannot log into an unassigned project');
select tests.denied($$select public.app_log_activity('a0000000-0000-4000-8000-000000000002', null, 'x', null)$$, 'cannot log into another office');
select tests.login('dana');
select tests.denied($$select public.app_log_activity('a0000000-0000-4000-8000-000000000001', null, 'x', null)$$, 'clients cannot write the studio activity log');
rollback;

\echo '--- app actions'
begin;
select tests.login('ori');
select tests.allowed($$select public.send_approval_reminder('60000000-0000-4000-8000-000000000001')$$, 'project member sends an approval reminder');
select tests.login('shira');
select tests.denied($$select public.send_fee_request((select id from public.fee_milestones limit 1))$$, 'members cannot send fee requests');
select tests.allowed($$select public.send_purchase_order('30000000-0000-4000-8000-000000000001')$$, 'member sends a purchase order of her project');
select tests.login('michal');
select tests.allowed($$select public.send_fee_request((select id from public.fee_milestones where status = 'requested' limit 1))$$, 'owner sends a fee request');
select tests.ok((select count(*) from public.email_outbox where template in ('approval_reminder', 'purchase_order', 'fee_request')) = 3, 'all three e-mails queued');
select public.invite_member('a0000000-0000-4000-8000-000000000001', 'again@example.com', 'A', 'member');
select tests.allowed($$select public.resend_invitation((select id from public.invitations where email = 'again@example.com'))$$, 'owner resends an invitation');
select tests.ok((select count(*) from public.invitations where email = 'again@example.com' and status = 'pending') = 1
  and (select count(*) from public.invitations where email = 'again@example.com' and status = 'revoked') = 1, 'old invitation revoked, one new pending');
select tests.login('avital');
select tests.denied($$select public.send_approval_reminder('60000000-0000-4000-8000-000000000002')$$, 'another office cannot send reminders');
select tests.login('dana');
select tests.denied($$select public.send_approval_reminder('60000000-0000-4000-8000-000000000001')$$, 'clients cannot send reminders');
rollback;

\echo '--- snapshot rows are whole records'
begin;
select tests.login('yoav');
select tests.ok((public.app_snapshot('a0000000-0000-4000-8000-000000000001') -> 'plan_annotations' -> 0 ->> 'body') is not null, 'snapshot returns annotation records (not a column named x)');
rollback;

\echo '--- architect workflow: phases, permit, consultants'
begin;
insert into public.project_phases (id, office_id, project_id, idx, name, status) values
  ('f1000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 0, 'פרוגרמה', 'done'),
  ('f1000000-0000-4000-8000-000000000002', 'a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000002', 0, 'פרוגרמה', 'active'),
  ('f1000000-0000-4000-8000-000000000011', 'a0000000-0000-4000-8000-000000000002', 'e0000000-0000-4000-8000-000000000011', 0, 'פרוגרמה', 'active');
insert into public.permits (id, office_id, project_id, authority, stage) values
  ('f2000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 'עיריית תל אביב-יפו', 'submitted');
insert into public.project_consultants (id, office_id, project_id, discipline) values
  ('f3000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 'קונסטרוקציה');
select tests.login('shira');
select tests.allowed($$insert into public.project_phases (office_id, project_id, idx, name) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 1, 'תכנון מוקדם')$$, 'assigned member adds a phase');
select tests.ok(tests.n('select * from public.project_phases where project_id = ''e0000000-0000-4000-8000-000000000002''') = 0, 'member does not see phases of an unassigned project');
select tests.denied($$insert into public.project_phases (office_id, project_id, idx, name) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000002', 1, 'x')$$, 'member cannot add phases to an unassigned project');
select tests.denied($$insert into public.project_phases (office_id, project_id, idx, name) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000011', 1, 'x')$$, 'cannot attach a phase to another office''s project');
select tests.allowed($$update public.permits set stage = 'review' where id = 'f2000000-0000-4000-8000-000000000001'$$, 'assigned member moves the permit stage');
select tests.denied($$update public.permits set stage = 'approved' where id = 'f2000000-0000-4000-8000-000000000001'$$, 'unknown permit stage rejected');
select tests.ok(tests.n('select * from public.project_consultants') = 1, 'member sees consultants of her project');
select tests.login('michal');
select tests.denied($$update public.fee_milestones set phase_id = 'f1000000-0000-4000-8000-000000000002' where project_id = 'e0000000-0000-4000-8000-000000000001'$$, 'a fee cannot point to a phase of another project');
select tests.allowed($$update public.fee_milestones set phase_id = 'f1000000-0000-4000-8000-000000000001' where project_id = 'e0000000-0000-4000-8000-000000000001'$$, 'owner links fees to a phase of the same project');
select tests.login('dana');
select tests.ok(tests.n('select * from public.project_phases') = 2, 'client sees the phases of her own project only');
select tests.ok(tests.n('select * from public.permits') = 1, 'client follows the permit of her project');
select tests.ok(tests.n('select * from public.project_consultants') = 0, 'client does not see consultants');
select tests.denied($$update public.project_phases set status = 'done' where project_id = 'e0000000-0000-4000-8000-000000000001'$$, 'client cannot change phases');
select tests.denied($$update public.permits set stage = 'granted'$$, 'client cannot change the permit');
select tests.login('avital');
select tests.ok(tests.n('select * from public.project_phases') = 1 and tests.n('select * from public.permits') = 0, 'no leak of phases or permits between offices');
select tests.login('anon');
select tests.denied('select * from public.project_phases', 'anon cannot read phases');
select tests.denied('select * from public.permits', 'anon cannot read permits');
rollback;

\echo '--- architect workflow: time tracking and cost rates'
begin;
insert into public.time_entries (office_id, project_id, user_id, hours) values
  ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', '11111111-0000-4000-8000-000000000004', 3),
  ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000002', '11111111-0000-4000-8000-000000000001', 5);
select tests.login('shira');
select tests.allowed($$insert into public.time_entries (office_id, project_id, hours, note) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 2.5, 'תכניות עבודה')$$, 'member logs her own hours');
select tests.denied($$insert into public.time_entries (office_id, project_id, user_id, hours) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', '11111111-0000-4000-8000-000000000004', 8)$$, 'member cannot log hours for someone else');
select tests.denied($$insert into public.time_entries (office_id, project_id, hours) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000002', 1)$$, 'member cannot log hours on an unassigned project');
select tests.denied($$insert into public.time_entries (office_id, project_id, hours) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 30)$$, 'more than 24 hours a day rejected');
select tests.ok(tests.n('select * from public.time_entries') = 1, 'member sees only her own hours');
select tests.denied($$update public.time_entries set hours = 1 where user_id = '11111111-0000-4000-8000-000000000004'$$, 'member cannot edit a colleague''s hours');
select tests.denied($$update public.time_entries set user_id = '11111111-0000-4000-8000-000000000004' where user_id = auth.uid()$$, 'member cannot move her hours to someone else');
select tests.ok(tests.n('select * from public.member_rates') = 0, 'member does not see cost rates');
select tests.denied($$insert into public.member_rates (office_id, user_id, hourly_cost) values ('a0000000-0000-4000-8000-000000000001', '11111111-0000-4000-8000-000000000005', 500)$$, 'member cannot set her own cost rate');
select tests.login('yoav');
select tests.ok(tests.n('select * from public.time_entries') = 3, 'office manager sees the whole office''s hours');
select tests.allowed($$insert into public.member_rates (office_id, user_id, hourly_cost) values ('a0000000-0000-4000-8000-000000000001', '11111111-0000-4000-8000-000000000005', 140)$$, 'manager sets a cost rate');
select tests.denied($$insert into public.member_rates (office_id, user_id, hourly_cost) values ('a0000000-0000-4000-8000-000000000001', '11111111-0000-4000-8000-000000000031', 140)$$, 'cost rate only for members of the office');
select tests.allowed($$update public.time_entries set hours = 4 where user_id = '11111111-0000-4000-8000-000000000004'$$, 'manager corrects hours');
select tests.login('dana');
select tests.ok(tests.n('select * from public.time_entries') = 0 and tests.n('select * from public.member_rates') = 0, 'clients see no hours and no rates');
select tests.login('avital');
select tests.ok(tests.n('select * from public.time_entries') = 0 and tests.n('select * from public.member_rates') = 0, 'no leak of hours or rates between offices');
select tests.denied($$insert into public.time_entries (office_id, project_id, hours) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 1)$$, 'cannot log hours into another office');
select tests.login('anon');
select tests.denied('select * from public.time_entries', 'anon cannot read hours');
rollback;

\echo '--- architect workflow: site supervision'
begin;
insert into public.site_visits (id, office_id, project_id, summary) values
  ('f4000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 'draft visit'),
  ('f4000000-0000-4000-8000-000000000002', 'a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000002', 'other project');
insert into storage.objects (bucket_id, name) values ('site-photos', 'a0000000-0000-4000-8000-000000000001/e0000000-0000-4000-8000-000000000001/x/crack.jpg');
insert into public.site_findings (id, office_id, project_id, visit_id, title, photo_path) values
  ('f5000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 'f4000000-0000-4000-8000-000000000001', 'סדק בטיח', 'a0000000-0000-4000-8000-000000000001/e0000000-0000-4000-8000-000000000001/x/crack.jpg');
select tests.login('dana');
select tests.ok(tests.n('select * from public.site_visits') = 0 and tests.n('select * from public.site_findings') = 0, 'client does not see a draft site report');
select tests.ok(not private.storage_can_read('site-photos', 'a0000000-0000-4000-8000-000000000001/e0000000-0000-4000-8000-000000000001/x/crack.jpg'), 'client cannot open photos of a draft report');
select tests.ok(tests.n($q$select * from storage.objects where bucket_id = 'site-photos'$q$) = 0, 'no photo object visible to the client before the report is sent');
select tests.denied($$select public.send_site_report('f4000000-0000-4000-8000-000000000001')$$, 'client cannot send a site report');
select tests.login('shira');
select tests.denied($$insert into public.site_findings (office_id, project_id, visit_id, title) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 'f4000000-0000-4000-8000-000000000002', 'x')$$, 'a finding cannot point to a visit of another project');
select tests.denied($$select public.send_site_report('f4000000-0000-4000-8000-000000000002')$$, 'member cannot send the report of an unassigned project');
select tests.ok(private.storage_can_write('site-photos', 'a0000000-0000-4000-8000-000000000001/e0000000-0000-4000-8000-000000000001/new/p.jpg'), 'member uploads site photos to her project');
select tests.ok(not private.storage_can_write('site-photos', 'a0000000-0000-4000-8000-000000000001/e0000000-0000-4000-8000-000000000002/new/p.jpg'), 'member cannot upload photos to an unassigned project');
select tests.allowed($$select public.send_site_report('f4000000-0000-4000-8000-000000000001')$$, 'member sends the site report of her project');
select tests.ok((select status from public.site_visits where id = 'f4000000-0000-4000-8000-000000000001') = 'sent', 'report marked as sent');
select tests.login('dana');
select tests.ok(tests.n('select * from public.site_visits') = 1 and tests.n('select * from public.site_findings') = 1, 'client sees the sent report and its findings');
select tests.ok(private.storage_can_read('site-photos', 'a0000000-0000-4000-8000-000000000001/e0000000-0000-4000-8000-000000000001/x/crack.jpg'), 'client opens the photos of a sent report');
select tests.ok(tests.n($q$select * from storage.objects where bucket_id = 'site-photos'$q$) = 1, 'the storage policy itself lets the client read the photo object');
select tests.denied($$update public.site_findings set status = 'verified'$$, 'client cannot change findings');
select tests.login('avital');
select tests.ok(tests.n('select * from public.site_visits') = 0, 'no leak of site visits between offices');
select tests.ok(not private.storage_can_read('site-photos', 'a0000000-0000-4000-8000-000000000001/e0000000-0000-4000-8000-000000000001/x/crack.jpg'), 'another office cannot open site photos');
select tests.ok(tests.n($q$select * from storage.objects where bucket_id = 'site-photos'$q$) = 0, 'another office sees no photo objects');
rollback;

\echo '--- architect workflow: client brief and mood board'
begin;
insert into public.client_briefs (id, office_id, project_id, status) values
  ('f6000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 'draft'),
  ('f6000000-0000-4000-8000-000000000003', 'a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000003', 'sent');
insert into public.mood_items (id, office_id, project_id, kind, title, shared, image_path) values
  ('f7000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 'image', 'מטבח', true, 'a0000000-0000-4000-8000-000000000001/e0000000-0000-4000-8000-000000000001/m/k.jpg'),
  ('f7000000-0000-4000-8000-000000000002', 'a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 'image', 'טיוטה', false, 'a0000000-0000-4000-8000-000000000001/e0000000-0000-4000-8000-000000000001/m/d.jpg');
select tests.login('dana');
select tests.ok(tests.n('select * from public.client_briefs') = 0, 'client does not see a brief that was not sent');
select tests.denied($$select public.submit_client_brief('f6000000-0000-4000-8000-000000000001', '{"a":1}')$$, 'client cannot answer a brief that was not sent');
select tests.denied($$select public.submit_client_brief('f6000000-0000-4000-8000-000000000003', '{"a":1}', true)$$, 'client cannot answer the brief of another client''s project');
select tests.ok(tests.n('select * from public.mood_items') = 1, 'client sees only shared mood board items');
select tests.ok(private.storage_can_read('moodboard', 'a0000000-0000-4000-8000-000000000001/e0000000-0000-4000-8000-000000000001/m/k.jpg')
  and not private.storage_can_read('moodboard', 'a0000000-0000-4000-8000-000000000001/e0000000-0000-4000-8000-000000000001/m/d.jpg'), 'client opens shared mood images only');
select tests.allowed($$select public.react_mood_item('f7000000-0000-4000-8000-000000000001', 'love', 'מושלם')$$, 'client reacts to a shared item');
select tests.denied($$select public.react_mood_item('f7000000-0000-4000-8000-000000000002', 'love')$$, 'client cannot react to an unshared item');
select tests.denied($$select public.react_mood_item('f7000000-0000-4000-8000-000000000001', 'hate')$$, 'unknown reaction rejected');
select tests.denied($$update public.mood_items set title = 'x'$$, 'client cannot edit mood items directly');
select tests.denied($$update public.client_briefs set status = 'submitted'$$, 'client cannot edit the brief directly');
select tests.denied($$insert into public.mood_items (office_id, project_id, title) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 'x')$$, 'client cannot add mood items');
select tests.login('yael');
select tests.allowed($$select public.submit_client_brief('f6000000-0000-4000-8000-000000000003', '{"family":"זוג ושני ילדים"}', true)$$, 'client submits the brief of her project');
select tests.ok((select status from public.client_briefs where id = 'f6000000-0000-4000-8000-000000000003') = 'submitted', 'brief marked as submitted');
select tests.denied($$select public.submit_client_brief('f6000000-0000-4000-8000-000000000003', '{"x":1}')$$, 'a submitted brief is locked');
select tests.ok(tests.n('select * from public.mood_items') = 0, 'clients see no other project''s mood board');
select tests.login('shira');
select tests.allowed($$select public.send_client_brief('e0000000-0000-4000-8000-000000000001')$$, 'assigned member sends the brief');
select tests.ok((select status from public.client_briefs where id = 'f6000000-0000-4000-8000-000000000001') = 'sent', 'brief opened to the client');
select tests.denied($$select public.send_client_brief('e0000000-0000-4000-8000-000000000002')$$, 'member cannot send a brief for an unassigned project');
select tests.login('dana');
select tests.ok(tests.n('select * from public.client_briefs') = 1, 'client now sees the sent brief');
select tests.ok(exists (select 1 from public.notifications where link = '/portal/brief'), 'client was notified about the brief');
select tests.allowed($$select public.submit_client_brief('f6000000-0000-4000-8000-000000000001', '{"style":["מינימליסטי"]}')$$, 'client saves a draft of her answers');
select tests.denied($$select public.send_client_brief('e0000000-0000-4000-8000-000000000001')$$, 'client cannot send briefs');
select tests.login('avital');
select tests.ok(tests.n('select * from public.client_briefs') = 0 and tests.n('select * from public.mood_items') = 0, 'no leak of briefs or mood boards between offices');
select tests.login('anon');
select tests.denied($$select public.react_mood_item('f7000000-0000-4000-8000-000000000001', 'love')$$, 'anon cannot react');
rollback;

\echo '--- architect workflow: library and branding'
begin;
insert into public.library_items (id, office_id, name, supplier_id, image_path) values
  ('f8000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001', 'אריח טראצו', 'b0000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001/office/l/t.jpg');
insert into public.suppliers (id, office_id, name) values ('b0000000-0000-4000-8000-000000000011', 'a0000000-0000-4000-8000-000000000002', 'ספק משרד אחר');
update public.office_settings set brand_color = '#3D2233', logo_path = 'a0000000-0000-4000-8000-000000000001/office/b/logo.png' where office_id = 'a0000000-0000-4000-8000-000000000001';
select tests.login('shira');
select tests.ok(tests.n('select * from public.library_items') = 1, 'every team member sees the studio library');
select tests.allowed($$insert into public.library_items (office_id, name, category) values ('a0000000-0000-4000-8000-000000000001', 'ברז מטבח', 'כלים סניטריים')$$, 'member adds to the library');
select tests.ok(private.storage_can_write('library', 'a0000000-0000-4000-8000-000000000001/office/new/x.jpg'), 'member uploads library images');
select tests.ok(not private.storage_can_write('branding', 'a0000000-0000-4000-8000-000000000001/office/new/logo.png'), 'member cannot replace the studio logo');
select tests.denied($$update public.office_settings set brand_color = '#000000'$$, 'member cannot change the brand color');
select tests.denied($$select public.set_office_branding('a0000000-0000-4000-8000-000000000001', '#000000', null)$$, 'member cannot call set_office_branding');
select tests.login('yoav');
select tests.allowed($$select public.set_office_branding('a0000000-0000-4000-8000-000000000001', '#1F3A5F', 'a0000000-0000-4000-8000-000000000001/office/b/logo.png')$$, 'office manager sets the branding');
select tests.ok((select brand_color from public.office_settings where office_id = 'a0000000-0000-4000-8000-000000000001') = '#1F3A5F', 'brand color stored');
select tests.denied($$select public.set_office_branding('a0000000-0000-4000-8000-000000000001', '#1F3A5F', 'a0000000-0000-4000-8000-000000000002/office/b/logo.png')$$, 'logo must live in the studio''s own folder');
select tests.denied($$select public.set_office_branding('a0000000-0000-4000-8000-000000000002', '#1F3A5F', null)$$, 'cannot brand another office');
select tests.denied($$select public.set_office_branding('a0000000-0000-4000-8000-000000000001', 'javascript:x', null)$$, 'invalid color rejected');
select tests.login('michal');
select tests.ok(private.storage_can_write('branding', 'a0000000-0000-4000-8000-000000000001/office/new/logo.png'), 'owner uploads the studio logo');
select tests.denied($$update public.office_settings set brand_color = 'red' where office_id = 'a0000000-0000-4000-8000-000000000001'$$, 'brand color must be a hex color');
select tests.denied($$insert into public.library_items (office_id, name, supplier_id) values ('a0000000-0000-4000-8000-000000000001', 'x', 'b0000000-0000-4000-8000-000000000011')$$, 'library cannot point to another office''s supplier');
select tests.denied($$insert into public.library_items (office_id, name, url) values ('a0000000-0000-4000-8000-000000000001', 'x', 'javascript:alert(1)')$$, 'library links must be web addresses');
select tests.login('dana');
select tests.ok(tests.n('select * from public.library_items') = 0, 'clients do not see the studio library');
select tests.ok((public.office_branding('a0000000-0000-4000-8000-000000000001') ->> 'brand_color') = '#1F3A5F', 'client gets her studio''s branding');
select tests.ok(public.office_branding('a0000000-0000-4000-8000-000000000002') is null, 'client gets no branding of another studio');
select tests.ok(private.storage_can_read('branding', 'a0000000-0000-4000-8000-000000000001/office/b/logo.png'), 'client sees the studio logo');
select tests.ok(not private.storage_can_read('library', 'a0000000-0000-4000-8000-000000000001/office/l/t.jpg'), 'client cannot open library images');
select tests.login('avital');
select tests.ok(tests.n('select * from public.library_items') = 0, 'no leak of the library between offices');
select tests.ok(not private.storage_can_read('branding', 'a0000000-0000-4000-8000-000000000001/office/b/logo.png') and public.office_branding('a0000000-0000-4000-8000-000000000001') is null, 'another office cannot read the branding');
select tests.ok(not private.storage_can_write('library', 'a0000000-0000-4000-8000-000000000001/office/new/x.jpg'), 'another office cannot upload into the library');
select tests.login('ori');
select tests.ok((public.app_snapshot('a0000000-0000-4000-8000-000000000001') ->> 'branding') is not null, 'snapshot carries the studio branding');
rollback;

\echo '--- office deletion: owner request, grace period, Super Admin delete, orphaned files'
begin;
insert into storage.objects (bucket_id, name, metadata) values
  ('documents', 'a0000000-0000-4000-8000-000000000002/office/d1/contract.pdf', '{"size": 1200}');
select tests.login('yoav');
select tests.denied($$select public.request_office_deletion('a0000000-0000-4000-8000-000000000001', 'לוי ברק אדריכלות ועיצוב פנים')$$, 'office admin (not owner) cannot ask to delete the office');
select tests.login('shira');
select tests.denied($$select public.request_office_deletion('a0000000-0000-4000-8000-000000000001', 'לוי ברק אדריכלות ועיצוב פנים')$$, 'team member cannot ask to delete the office');
select tests.denied($$select public.record_data_export('a0000000-0000-4000-8000-000000000001', 1)$$, 'team member cannot export the office data');
select tests.login('dana');
select tests.denied($$select public.request_office_deletion('a0000000-0000-4000-8000-000000000001', 'לוי ברק אדריכלות ועיצוב פנים')$$, 'client cannot ask to delete the office');
select tests.login('anon');
select tests.denied($$select public.request_office_deletion('a0000000-0000-4000-8000-000000000001', 'x')$$, 'anon cannot ask to delete an office');
select tests.denied($$select public.admin_delete_office('a0000000-0000-4000-8000-000000000002', 'סטודיו קו ישר')$$, 'anon cannot delete an office');
select tests.login('michal');
select tests.denied($$update public.offices set deletion_requested_at = now() where id = 'a0000000-0000-4000-8000-000000000001'$$, 'deletion fields cannot be written directly');
select tests.denied($$select public.request_office_deletion('a0000000-0000-4000-8000-000000000001', 'שם אחר')$$, 'the office name must be typed exactly');
select tests.denied($$select public.request_office_deletion('a0000000-0000-4000-8000-000000000002', 'סטודיו קו ישר')$$, 'owner cannot ask to delete another office');
select tests.allowed($$select public.request_office_deletion('a0000000-0000-4000-8000-000000000001', ' לוי ברק אדריכלות ועיצוב פנים ')$$, 'owner asks to delete her office');
select tests.ok((select deletion_due_at::date from public.offices where id = 'a0000000-0000-4000-8000-000000000001') = (now() + interval '30 days')::date, 'deletion due in 30 days');
select tests.denied($$select public.request_office_deletion('a0000000-0000-4000-8000-000000000001', 'לוי ברק אדריכלות ועיצוב פנים')$$, 'a second request is rejected');
select tests.allowed($$select public.cancel_office_deletion('a0000000-0000-4000-8000-000000000001')$$, 'owner cancels the request');
select tests.ok((select deletion_requested_at is null and deletion_due_at is null from public.offices where id = 'a0000000-0000-4000-8000-000000000001'), 'request cleared');
select tests.denied($$select public.cancel_office_deletion('a0000000-0000-4000-8000-000000000001')$$, 'nothing to cancel');
select tests.denied($$select public.admin_deletion_requests()$$, 'owner cannot list deletion requests');
select tests.denied($$select public.admin_delete_office('a0000000-0000-4000-8000-000000000001', 'לוי ברק אדריכלות ועיצוב פנים')$$, 'owner cannot run the final delete');
select tests.denied($$select * from public.admin_orphan_files()$$, 'owner cannot list orphaned files');
select tests.allowed($$select public.record_data_export('a0000000-0000-4000-8000-000000000001', 420)$$, 'owner export is recorded');
select tests.ok(exists (select 1 from public.audit_log where action = 'data_export' and office_id = 'a0000000-0000-4000-8000-000000000001'), 'export appears in the audit log');
select tests.denied($$select public.record_data_export('a0000000-0000-4000-8000-000000000002', 1)$$, 'cannot record an export for another office');
select tests.login('yoav');
select tests.ok(exists (select 1 from public.notifications where title = 'מחיקת המשרד בוטלה'), 'the team is told the deletion was cancelled');
select tests.login('avital');
select tests.allowed($$select public.request_office_deletion('a0000000-0000-4000-8000-000000000002', 'סטודיו קו ישר')$$, 'second office owner asks to delete her office');
select tests.ok(exists (select 1 from public.notifications where title = 'המשרד מתוכנן למחיקה'), 'owner is notified about the scheduled deletion');
select tests.denied($$select public.cancel_office_deletion('a0000000-0000-4000-8000-000000000001')$$, 'cannot cancel for another office');
select tests.login('ron');
select tests.ok(tests.n('select * from public.admin_deletion_requests()') = 1, 'Super Admin sees the deletion request');
select tests.denied($$select public.admin_delete_office('a0000000-0000-4000-8000-000000000002', 'סטודיו קו ישר')$$, 'no deletion before the grace period ends');
select tests.denied($$select public.admin_delete_office('a0000000-0000-4000-8000-000000000001', 'לוי ברק אדריכלות ועיצוב פנים')$$, 'no deletion of an office whose owner did not ask');
reset role;
select set_config('archiflow.rpc', 'on', true);
update public.offices set deletion_due_at = now() - interval '1 minute' where id = 'a0000000-0000-4000-8000-000000000002';
select set_config('archiflow.rpc', '', true);
select tests.login('ron');
select tests.denied($$select public.admin_delete_office('a0000000-0000-4000-8000-000000000002', 'שם שגוי')$$, 'Super Admin must type the office name');
select tests.ok(tests.n($$select * from storage.objects where name like 'a0000000-0000-4000-8000-000000000002/%'$$) = 0, 'Super Admin cannot see files of a live office');
select tests.allowed($$select public.admin_delete_office('a0000000-0000-4000-8000-000000000002', 'סטודיו קו ישר')$$, 'Super Admin deletes the office after the grace period');
reset role;
select tests.ok(not exists (select 1 from public.offices where id = 'a0000000-0000-4000-8000-000000000002'), 'office row is gone');
select tests.ok(not exists (select 1 from public.projects where office_id = 'a0000000-0000-4000-8000-000000000002')
  and not exists (select 1 from public.office_members where office_id = 'a0000000-0000-4000-8000-000000000002')
  and not exists (select 1 from public.clients where office_id = 'a0000000-0000-4000-8000-000000000002'), 'its projects, team and clients are gone');
select tests.ok(exists (select 1 from public.audit_log where action = 'office_deleted' and record_id = 'a0000000-0000-4000-8000-000000000002'), 'one summary row stays in the audit log');
select tests.ok(exists (select 1 from public.offices where id = 'a0000000-0000-4000-8000-000000000001')
  and (select count(*) from public.projects where office_id = 'a0000000-0000-4000-8000-000000000001') = 3, 'the other office is untouched');
select tests.login('ron');
select tests.ok(tests.n('select * from public.admin_orphan_files()') = 1, 'Super Admin lists the files left behind');
select tests.ok(tests.n($$select * from storage.objects where name like 'a0000000-0000-4000-8000-000000000002/%'$$) = 1, 'Super Admin can see orphaned files (to remove them)');
select tests.login('avital');
select tests.ok(tests.n('select * from storage.objects') = 0, 'former owner cannot see the orphaned files');
select tests.login('michal');
select tests.ok(tests.n($$select * from storage.objects where name like 'a0000000-0000-4000-8000-000000000002/%'$$) = 0, 'another office cannot see the orphaned files');
select tests.login('ron');
select tests.allowed($$delete from storage.objects where name = 'a0000000-0000-4000-8000-000000000002/office/d1/contract.pdf'$$, 'Super Admin removes an orphaned file');
reset role;
select tests.ok(not exists (select 1 from storage.objects where name like 'a0000000-0000-4000-8000-000000000002/%'), 'orphaned file removed');
rollback;

\echo '--- two-factor sign-in is enforced in the database'
begin;
insert into auth.mfa_factors (user_id, status) values ('11111111-0000-4000-8000-000000000001', 'verified'), ('11111111-0000-4000-8000-000000000002', 'unverified');
select tests.login('michal');
select tests.ok(tests.n('select * from public.projects') = 0, 'owner with two-factor, password only (aal1): sees no projects');
select tests.ok(not private.is_owner('a0000000-0000-4000-8000-000000000001'), 'aal1 session has no office role');
select tests.denied($$select public.record_data_export('a0000000-0000-4000-8000-000000000001', 1)$$, 'aal1 session cannot run office functions');
select tests.ok(tests.n('select * from public.clients') = 0 and tests.n('select * from public.expenses') = 0, 'aal1 session sees no clients or expenses');
select set_config('request.jwt.claims', (current_setting('request.jwt.claims')::jsonb || '{"aal":"aal2"}')::text, true);
select tests.ok(tests.n('select * from public.projects') = 3, 'after the code (aal2): full access again');
select tests.ok(private.is_owner('a0000000-0000-4000-8000-000000000001'), 'aal2 session is the owner again');
select tests.login('yoav');
select tests.ok(tests.n('select * from public.projects') = 3, 'an unfinished (unverified) factor does not block');
select tests.login('shira');
select tests.ok(tests.n('select * from public.projects') > 0, 'users without two-factor are not affected');
reset role;
insert into auth.mfa_factors (user_id, status) values ('11111111-0000-4000-8000-000000000099', 'verified');
select tests.login('ron');
select tests.ok(not private.is_super_admin(), 'Super Admin with two-factor needs the code too');
select tests.denied($$select public.admin_reset_mfa('11111111-0000-4000-8000-000000000001', 'lost phone')$$, 'aal1 Super Admin cannot reset two-factor');
select set_config('request.jwt.claims', (current_setting('request.jwt.claims')::jsonb || '{"aal":"aal2"}')::text, true);
select tests.denied($$select public.admin_reset_mfa('11111111-0000-4000-8000-000000000001', '')$$, 'a reset needs a note');
select tests.allowed($$select public.admin_reset_mfa('11111111-0000-4000-8000-000000000001', 'lost phone, identity checked by phone call')$$, 'Super Admin resets a lost two-factor');
reset role;
select tests.ok(not exists (select 1 from auth.mfa_factors where user_id = '11111111-0000-4000-8000-000000000001'), 'factor removed');
select tests.ok(exists (select 1 from public.audit_log where action = 'mfa_reset'), 'the reset is in the audit log');
select tests.login('michal');
select tests.ok(tests.n('select * from public.projects') = 3, 'after the reset the owner signs in with the password');
select tests.login('avital');
select tests.denied($$select public.admin_reset_mfa('11111111-0000-4000-8000-000000000001', 'x')$$, 'an owner cannot reset someone''s two-factor');
select tests.login('anon');
select tests.denied($$select public.admin_reset_mfa('11111111-0000-4000-8000-000000000001', 'x')$$, 'anon cannot reset two-factor');
rollback;

-- ---------------------------------------------------------------- calendar subscription link
begin;
reset role;
insert into public.meetings (office_id, project_id, title, starts_at, ends_at) values
  ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 'פגישה בפרויקט אחד', now() + interval '2 days', now() + interval '2 days 1 hour'),
  ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000003', 'פגישה בפרויקט שלוש', now() + interval '3 days', now() + interval '3 days 1 hour');
select tests.login('noa');
select set_config('tests.tok', public.calendar_feed_create('a0000000-0000-4000-8000-000000000001'), true);
select tests.ok(length(current_setting('tests.tok')) = 64, 'calendar: a staff member gets a private link');
select tests.ok(tests.n('select * from public.calendar_feeds') = 1, 'calendar: sees that she has a link');
select tests.ok((select token_hash from public.calendar_feeds) <> current_setting('tests.tok'), 'calendar: the secret itself is not stored');
select tests.denied($$select public.calendar_feed_events('x')$$, 'calendar: signed-in users cannot read feeds directly');
select tests.denied($$insert into public.calendar_feeds (office_id, user_id, token_hash) values ('a0000000-0000-4000-8000-000000000001', '11111111-0000-4000-8000-000000000003', 'x')$$, 'calendar: no direct insert');
select tests.denied($$update public.calendar_feeds set token_hash = 'x'$$, 'calendar: no direct update');
select tests.denied($$delete from public.calendar_feeds$$, 'calendar: no direct delete');
reset role; set local role service_role;
select set_config('tests.ev', coalesce(public.calendar_feed_events(current_setting('tests.tok'))::text, ''), true);
select set_config('tests.bad', coalesce(public.calendar_feed_events('0000000000000000000000000000000000000000000000000000000000000000')::text, 'null'), true);
reset role;
select tests.ok(current_setting('tests.ev') like '%פגישה בפרויקט שלוש%', 'calendar: the feed shows meetings of her projects');
select tests.ok(current_setting('tests.ev') not like '%פגישה בפרויקט אחד%', 'calendar: not meetings of projects she is not on');
select tests.ok(current_setting('tests.bad') = 'null', 'calendar: a wrong secret gets nothing');
select tests.login('shira');
select set_config('tests.tok2', public.calendar_feed_create('a0000000-0000-4000-8000-000000000001'), true);
select tests.ok(tests.n('select * from public.calendar_feeds') = 1, 'calendar: each person sees only their own link');
reset role;
select set_config('request.jwt.claims', '', true);
delete from public.office_members where user_id = '11111111-0000-4000-8000-000000000005';
set local role service_role;
select set_config('tests.ev2', coalesce(public.calendar_feed_events(current_setting('tests.tok2'))::text, 'null'), true);
reset role;
select tests.ok(current_setting('tests.ev2') = 'null', 'calendar: someone who left the office gets nothing from an old link');
select tests.login('noa');
select public.calendar_feed_revoke('a0000000-0000-4000-8000-000000000001');
select tests.ok(tests.n('select * from public.calendar_feeds') = 0, 'calendar: turning the link off removes it');
reset role; set local role service_role;
select set_config('tests.ev3', coalesce(public.calendar_feed_events(current_setting('tests.tok'))::text, 'null'), true);
reset role;
select tests.ok(current_setting('tests.ev3') = 'null', 'calendar: a link that was turned off stops working');
select tests.login('dana');
select tests.denied($$select public.calendar_feed_create('a0000000-0000-4000-8000-000000000001')$$, 'calendar: a client cannot get an office link');
select tests.login('avital');
select tests.denied($$select public.calendar_feed_create('a0000000-0000-4000-8000-000000000001')$$, 'calendar: another office cannot get a link here');
select tests.ok(tests.n('select * from public.calendar_feeds') = 0, 'calendar: another office sees no links');
select tests.login('anon');
select tests.denied($$select public.calendar_feed_create('a0000000-0000-4000-8000-000000000001')$$, 'calendar: anon cannot get a link');
select tests.denied($$select * from public.calendar_feeds$$, 'calendar: anon cannot read links');
rollback;

-- ---------------------------------------------------------------- fee proposals signed in the portal
begin;
select tests.login('yoav');
select tests.allowed($$insert into public.proposals (id, office_id, project_id, title, items) values ('f1000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 'הצעת מחיר – תכנון ופיקוח', '[{"name":"תכנון מוקדם","amount":40000},{"name":"פיקוח עליון","amount":25000}]')$$, 'proposals: an office manager writes a draft');
select tests.ok((select total from public.proposals where id = 'f1000000-0000-4000-8000-000000000001') = 65000, 'proposals: the total is the sum of the items');
select tests.denied($$insert into public.proposals (office_id, project_id, title, status) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 'x', 'signed')$$, 'proposals: cannot create one that is already signed');
select tests.denied($$insert into public.proposals (office_id, project_id, title) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000011', 'x')$$, 'proposals: a project of another office is rejected');
select tests.login('noa');
select tests.ok(tests.n('select * from public.proposals') = 0, 'proposals: a member without fee access sees none');
select tests.denied($$insert into public.proposals (office_id, project_id, title) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000003', 'x')$$, 'proposals: a member without fee access cannot write one');
select tests.denied($$select public.send_proposal('f1000000-0000-4000-8000-000000000001')$$, 'proposals: a member without fee access cannot send');
select tests.login('dana');
select tests.ok(tests.n('select * from public.proposals') = 0, 'proposals: the client does not see drafts');
select tests.login('yoav');
select tests.denied($$update public.proposals set status = 'sent' where id = 'f1000000-0000-4000-8000-000000000001'$$, 'proposals: status cannot be set directly');
select tests.allowed($$select public.send_proposal('f1000000-0000-4000-8000-000000000001')$$, 'proposals: the manager sends it');
select tests.ok((select status from public.proposals where id = 'f1000000-0000-4000-8000-000000000001') = 'sent', 'proposals: it is sent');
select tests.denied($$update public.proposals set items = '[{"name":"x","amount":1}]' where id = 'f1000000-0000-4000-8000-000000000001'$$, 'proposals: what was sent cannot be edited');
select tests.denied($$delete from public.proposals where id = 'f1000000-0000-4000-8000-000000000001'$$, 'proposals: a sent proposal cannot be deleted');
reset role;
select tests.ok(exists (select 1 from public.email_outbox where template = 'proposal' and to_email = 'dana.cohen@example.com'), 'proposals: an e-mail is queued for the client');
select tests.login('dana');
select tests.ok(tests.n('select * from public.proposals') = 1, 'proposals: the client sees what was sent to her');
select tests.denied($$update public.proposals set status = 'signed' where id = 'f1000000-0000-4000-8000-000000000001'$$, 'proposals: the client cannot write directly');
select tests.denied($$select public.sign_proposal('f1000000-0000-4000-8000-000000000001', 'דנה כהן', false)$$, 'proposals: signing needs the confirmation');
select tests.denied($$select public.sign_proposal('f1000000-0000-4000-8000-000000000001', ' ', true)$$, 'proposals: signing needs a typed name');
select tests.login('yael');
select tests.ok(tests.n('select * from public.proposals') = 0, 'proposals: a client of another project sees nothing');
select tests.denied($$select public.sign_proposal('f1000000-0000-4000-8000-000000000001', 'יעל', true)$$, 'proposals: a client of another project cannot sign');
select tests.login('dana');
select tests.allowed($$select public.sign_proposal('f1000000-0000-4000-8000-000000000001', 'דנה כהן', true)$$, 'proposals: the client signs');
reset role;
select tests.ok((select status = 'signed' and signer_name = 'דנה כהן' and signed_user_id = '11111111-0000-4000-8000-000000000021' and signed_contact_id = 'd0000000-0000-4000-8000-000000000001' and signed_hash = private.proposal_hash(p) from public.proposals p where id = 'f1000000-0000-4000-8000-000000000001'), 'proposals: the signature records who, when, and a hash of what was signed');
select tests.ok(exists (select 1 from public.notifications where user_id = '11111111-0000-4000-8000-000000000002' and title like '%חתם%'), 'proposals: the office is told it was signed');
select tests.login('dana');
select tests.denied($$select public.sign_proposal('f1000000-0000-4000-8000-000000000001', 'דנה כהן', true)$$, 'proposals: cannot sign twice');
select tests.login('yoav');
select tests.denied($$select public.cancel_proposal('f1000000-0000-4000-8000-000000000001')$$, 'proposals: a signed proposal cannot be cancelled');
-- a second one: the client asks for a change, the office cancels it
select tests.allowed($$insert into public.proposals (id, office_id, project_id, title, items) values ('f1000000-0000-4000-8000-000000000002', 'a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 'תוספת: עיצוב מטבח', '[{"name":"עיצוב מטבח","amount":12000}]')$$, 'proposals: a second draft');
select tests.allowed($$delete from public.proposals where id = 'f1000000-0000-4000-8000-000000000002'$$, 'proposals: a draft can be deleted');
select tests.allowed($$insert into public.proposals (id, office_id, project_id, title, items) values ('f1000000-0000-4000-8000-000000000003', 'a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 'תוספת: עיצוב מטבח', '[{"name":"עיצוב מטבח","amount":12000}]')$$, 'proposals: another draft');
select tests.denied($$select public.send_proposal('f1000000-0000-4000-8000-000000000099')$$, 'proposals: sending something that does not exist fails');
select public.send_proposal('f1000000-0000-4000-8000-000000000003');
select tests.login('dana');
select tests.denied($$select public.decline_proposal('f1000000-0000-4000-8000-000000000003', '')$$, 'proposals: asking for a change needs a note');
select tests.allowed($$select public.decline_proposal('f1000000-0000-4000-8000-000000000003', 'אפשר לפרק לשני שלבים?')$$, 'proposals: the client asks for a change');
select tests.login('yoav');
select tests.allowed($$select public.cancel_proposal('f1000000-0000-4000-8000-000000000003')$$, 'proposals: the office cancels it');
select tests.login('dana');
select tests.ok(tests.n('select * from public.proposals') = 1, 'proposals: a cancelled proposal disappears from the portal');
select tests.login('avital');
select tests.ok(tests.n('select * from public.proposals') = 0, 'proposals: another office sees nothing');
select tests.denied($$insert into public.proposals (office_id, project_id, title) values ('a0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 'x')$$, 'proposals: another office cannot write here');
select tests.login('anon');
select tests.denied($$select * from public.proposals$$, 'proposals: anon is blocked');
select tests.denied($$select public.sign_proposal('f1000000-0000-4000-8000-000000000001', 'x', true)$$, 'proposals: anon cannot sign');
rollback;
