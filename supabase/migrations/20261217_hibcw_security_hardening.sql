-- ════════════════════════════════════════════════════════════════════
-- HIBCW — Security hardening (December 2026 audit)
--
-- Run ONCE in Supabase → SQL Editor, AFTER the new website files are live
-- on Vercel (the public pages ask for alert columns by name now).
-- Safe to re-run. Deletes no data.
--
--  1. District Captains can only change records in their own district
--  2. Public forms can't set fields only staff should set
--  3. Rate limits use an address the visitor can't fake
--  4. Photo uploads: real photo/video formats only (no SVG)
--  5. Alert sender emails are no longer public
--  6. "Already registered?" check on the business form works again
--  7. Live map updates carry only an id (no report details)
-- ════════════════════════════════════════════════════════════════════

-- ── Helpers ─────────────────────────────────────────────────────────
create or replace function public.hibcw_is_admin()
returns boolean
language sql stable security definer set search_path = public
as $$
  select exists (select 1 from public.admin_roles
                 where user_id = auth.uid() and role in ('admin', 'superadmin'));
$$;

-- The signed-in Captain's district (null for admins and the public)
create or replace function public.hibcw_captain_district()
returns text
language sql stable security definer set search_path = public
as $$
  select district from public.admin_roles
   where user_id = auth.uid() and role = 'captain'
   limit 1;
$$;

-- Admins: any district. Captains: only their own.
create or replace function public.hibcw_can_district(p_district text)
returns boolean
language sql stable security definer set search_path = public
as $$
  select public.hibcw_is_admin()
      or (p_district is not null and p_district = public.hibcw_captain_district());
$$;

revoke all on function public.hibcw_is_admin()             from public;
revoke all on function public.hibcw_captain_district()     from public;
revoke all on function public.hibcw_can_district(text)     from public;
grant execute on function public.hibcw_is_admin()          to anon, authenticated;
grant execute on function public.hibcw_captain_district()  to anon, authenticated;
grant execute on function public.hibcw_can_district(text)  to anon, authenticated;

-- ── 1. District limits for Captains ─────────────────────────────────
-- incidents: everyone on staff can read; Captains can only edit their district
drop policy if exists hibcw_staff_update on public.incidents;
create policy hibcw_staff_update on public.incidents
  for update to authenticated
  using (public.hibcw_can_district(district))
  with check (public.hibcw_can_district(district));

-- incident_notes: Captains see and write notes on their district's reports
drop policy if exists hibcw_staff_all on public.incident_notes;
create policy hibcw_staff_all on public.incident_notes
  for all to authenticated
  using (public.hibcw_is_admin() or exists (
           select 1 from public.incidents i
            where i.id = incident_notes.incident_id
              and public.hibcw_can_district(i.district)))
  with check (public.hibcw_is_admin() or exists (
           select 1 from public.incidents i
            where i.id = incident_notes.incident_id
              and public.hibcw_can_district(i.district)));

-- district_alerts: staff read all; Captains send and edit only their district
drop policy if exists hibcw_staff_all    on public.district_alerts;
drop policy if exists hibcw_staff_read   on public.district_alerts;
drop policy if exists hibcw_staff_insert on public.district_alerts;
drop policy if exists hibcw_staff_update on public.district_alerts;
drop policy if exists hibcw_staff_delete on public.district_alerts;
create policy hibcw_staff_read on public.district_alerts
  for select to authenticated using (public.hibcw_is_staff());
create policy hibcw_staff_insert on public.district_alerts
  for insert to authenticated with check (public.hibcw_can_district(district));
create policy hibcw_staff_update on public.district_alerts
  for update to authenticated
  using (public.hibcw_can_district(district))
  with check (public.hibcw_can_district(district));
create policy hibcw_staff_delete on public.district_alerts
  for delete to authenticated using (public.hibcw_can_district(district));
-- (the admin-only delete rule from Dec 16 still applies on top of this)

-- member_applications: Captains see their district, plus every district's
-- Captain record (the Captains page shows each district's Captain)
drop policy if exists hibcw_staff_all    on public.member_applications;
drop policy if exists hibcw_staff_read   on public.member_applications;
drop policy if exists hibcw_staff_insert on public.member_applications;
drop policy if exists hibcw_staff_update on public.member_applications;
drop policy if exists hibcw_staff_delete on public.member_applications;
create policy hibcw_staff_read on public.member_applications
  for select to authenticated
  using (public.hibcw_can_district(district)
         or (public.hibcw_is_staff()
             and status = 'approved'
             and captain_name is not null
             and lower(trim(coalesce(full_name, ''))) = lower(trim(captain_name))));
create policy hibcw_staff_insert on public.member_applications
  for insert to authenticated with check (public.hibcw_can_district(district));
create policy hibcw_staff_update on public.member_applications
  for update to authenticated
  using (public.hibcw_can_district(district))
  with check (public.hibcw_can_district(district));
create policy hibcw_staff_delete on public.member_applications
  for delete to authenticated using (public.hibcw_can_district(district));

-- member_emails (no district column): Captains only for members whose
-- application is in their district
drop policy if exists hibcw_staff_all on public.member_emails;
create policy hibcw_staff_all on public.member_emails
  for all to authenticated
  using (public.hibcw_is_admin() or exists (
           select 1 from public.member_applications ma
            where lower(ma.email) = lower(member_emails.email)
              and ma.district = public.hibcw_captain_district()))
  with check (public.hibcw_is_admin() or exists (
           select 1 from public.member_applications ma
            where lower(ma.email) = lower(member_emails.email)
              and ma.district = public.hibcw_captain_district()));

-- business_registry: Captains only their district
drop policy if exists hibcw_staff_all on public.business_registry;
create policy hibcw_staff_all on public.business_registry
  for all to authenticated
  using (public.hibcw_can_district(district))
  with check (public.hibcw_can_district(district));

-- captain_notifications: Captains only their district
drop policy if exists hibcw_staff_all on public.captain_notifications;
create policy hibcw_staff_all on public.captain_notifications
  for all to authenticated
  using (public.hibcw_can_district(district))
  with check (public.hibcw_can_district(district));

-- ── 2. Public forms: the database sets the staff-only fields ────────
create or replace function public.hibcw_valid_district(p text)
returns text
language sql immutable
as $$
  select case when p in ('hamakua','north-hilo','south-hilo','lower-puna','upper-puna',
                         'kau','south-kona','north-kona','north-kohala') then p end;
$$;

create or replace function public.hibcw_clean_public_insert()
returns trigger
language plpgsql security definer
set search_path = public, private, pg_temp
as $$
begin
  if not private.hibcw_is_limited_caller() then
    return new;     -- staff, the SQL editor and server functions may set anything
  end if;

  if tg_table_name = 'incidents' then
    new.created_at   := now();
    new.status       := 'active';
    new.district     := public.hibcw_valid_district(new.district);
    -- only the report form's incident types, with their matching colors
    new.type_color := case new.type
      when 'Assault' then 'red'      when 'Burglary' then 'red'
      when 'Drug Activity' then 'red' when 'Robbery' then 'red'
      when 'Fraud / Scam' then 'gold' when 'Theft / Shoplifting' then 'gold'
      when 'Vandalism' then 'gold'    when 'Vehicle Break-In' then 'gold'
      when 'Graffiti' then 'teal'     when 'Suspicious Activity' then 'teal'
      when 'Trespassing' then 'teal'  when 'Other' then 'teal'
      else null end;
    if new.type_color is null then
      new.type := 'Other';
      new.type_color := 'teal';
    end if;

  elsif tg_table_name = 'member_applications' then
    new.created_at   := now();
    new.status       := 'pending';
    new.photo_url    := null;
    new.district     := public.hibcw_valid_district(new.district);
    new.captain_name := (select captain_name from public.public_captains
                          where district = new.district limit 1);

  elsif tg_table_name = 'business_registry' then
    new.status          := 'pending';
    new.business_number := null;
    new.approved_at     := null;
    new.approved_by     := null;
    new.packet_sent_at  := null;
    new.submitted_at    := now();
    new.updated_at      := now();
    new.district        := public.hibcw_valid_district(new.district);
    new.captain_name    := (select captain_name from public.public_captains
                             where district = new.district limit 1);
  end if;
  return new;
end;
$$;
revoke all on function public.hibcw_clean_public_insert() from public;

drop trigger if exists hibcw_clean_public_insert on public.incidents;
create trigger hibcw_clean_public_insert before insert on public.incidents
  for each row execute function public.hibcw_clean_public_insert();
drop trigger if exists hibcw_clean_public_insert on public.member_applications;
create trigger hibcw_clean_public_insert before insert on public.member_applications
  for each row execute function public.hibcw_clean_public_insert();
drop trigger if exists hibcw_clean_public_insert on public.business_registry;
create trigger hibcw_clean_public_insert before insert on public.business_registry
  for each row execute function public.hibcw_clean_public_insert();

-- ── 3. Rate limits: use Cloudflare's address first (visitors can't fake it)
create or replace function private.hibcw_client_ip()
returns text
language plpgsql stable
as $$
declare
  h   json;
begin
  begin
    h := nullif(current_setting('request.headers', true), '')::json;
  exception when others then
    return null;
  end;
  if h is null then return null; end if;
  -- cf-connecting-ip is set by Cloudflare in front of Supabase and replaces
  -- anything the visitor sends. Older setups without it keep the old behavior.
  return coalesce(
           nullif(trim(h->>'cf-connecting-ip'), ''),
           nullif(trim(split_part(h->>'x-forwarded-for', ',', 1)), ''));
end;
$$;
revoke all on function private.hibcw_client_ip() from public;

-- ── 4. Photo uploads: real photo and video formats only ─────────────
update storage.buckets
   set allowed_mime_types = array[
         'image/jpeg','image/png','image/webp','image/gif','image/heic','image/heif',
         'video/mp4','video/quicktime','video/webm','video/3gpp']
 where id = 'incident-media';

-- ── 5. Alerts: the public can't read the sender's email ─────────────
revoke select on public.district_alerts from anon;
grant select (id, created_at, district, message, sent_by_name, media_url, media_type,
              updated_at, is_edited, alert_type, archived_at, archived_by)
  on public.district_alerts to anon;
grant select on public.district_alerts to authenticated;

-- ── 6. Business form: "already registered?" check ───────────────────
create or replace function public.hibcw_business_names_in_zip(p_zip text)
returns table (business_name text, status text)
language plpgsql volatile security definer
set search_path = public, private, pg_temp
as $$
begin
  perform private.hibcw_rate_check('member_check');
  return query
    select b.business_name, b.status
      from public.business_registry b
     where b.zip = trim(p_zip) and b.status <> 'rejected'
     limit 50;
end;
$$;
revoke all on function public.hibcw_business_names_in_zip(text) from public;
grant execute on function public.hibcw_business_names_in_zip(text) to anon, authenticated;

-- ── 7. Live updates: an id-only feed instead of whole rows ──────────
create table if not exists public.hibcw_live_events (
  id         bigint generated always as identity primary key,
  kind       text        not null,          -- 'incident' or 'alert'
  ref_id     uuid        not null,
  created_at timestamptz not null default now()
);
alter table public.hibcw_live_events enable row level security;
drop policy if exists hibcw_public_read on public.hibcw_live_events;
create policy hibcw_public_read on public.hibcw_live_events
  for select to anon, authenticated using (true);
revoke insert, update, delete on public.hibcw_live_events from anon, authenticated;
grant select on public.hibcw_live_events to anon, authenticated;

create or replace function public.hibcw_live_event()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  insert into public.hibcw_live_events (kind, ref_id)
  values (case when tg_table_name = 'incidents' then 'incident' else 'alert' end,
          case when tg_op = 'DELETE' then old.id else new.id end);
  delete from public.hibcw_live_events where created_at < now() - interval '1 day';
  return null;
exception when others then
  return null;                        -- never block a report or alert
end;
$$;
revoke all on function public.hibcw_live_event() from public;

drop trigger if exists hibcw_live_event on public.incidents;
create trigger hibcw_live_event after insert or update or delete on public.incidents
  for each row execute function public.hibcw_live_event();
drop trigger if exists hibcw_live_event on public.district_alerts;
create trigger hibcw_live_event after insert or update or delete on public.district_alerts
  for each row execute function public.hibcw_live_event();

-- Stop broadcasting whole report and alert rows; broadcast the id feed instead.
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    if exists (select 1 from pg_publication_tables
                where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'incidents') then
      execute 'alter publication supabase_realtime drop table public.incidents';
    end if;
    if exists (select 1 from pg_publication_tables
                where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'district_alerts') then
      execute 'alter publication supabase_realtime drop table public.district_alerts';
    end if;
    if not exists (select 1 from pg_publication_tables
                    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'hibcw_live_events') then
      execute 'alter publication supabase_realtime add table public.hibcw_live_events';
    end if;
  end if;
end $$;
