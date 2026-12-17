-- ════════════════════════════════════════════════════════════════════
-- HIBCW — Zones and Zone Leads
--
-- Zones are areas inside a district (Downtown Hilo, Kanoelehua Industrial
-- Area, …). Reports are tagged with their zone automatically from their GPS
-- location; members and businesses pick their zone on the Join / Register
-- forms (staff can change it). Alerts can go to a whole district or one zone.
--
-- Zone Leads (role 'zone_lead') see their zone, add notes to its reports
-- and send zone alerts. Approvals, archiving and district-wide alerts stay
-- with the District Captain.
--
-- Run in Supabase → SQL Editor after 20261217_hibcw_security_hardening.sql.
-- Safe to re-run. Deletes no data.
-- ════════════════════════════════════════════════════════════════════

-- ── Zones ───────────────────────────────────────────────────────────
create table if not exists public.hibcw_zones (
  id         text primary key check (id ~ '^[a-z0-9-]{2,40}$'),
  name       text not null,
  district   text not null,
  color      text not null default '#0B7A68' check (color ~ '^#[0-9A-Fa-f]{6}$'),
  ring       jsonb not null,            -- outline: [[lng, lat], [lng, lat], …]
  active     boolean not null default true,
  created_at timestamptz not null default now()
);
-- A zone can cross a district line (Waiākea Houselots sits in Districts 2 and 3).
-- district  = its home district (where its Zone Lead is listed)
-- districts = every district it covers (always includes the home district)
alter table public.hibcw_zones add column if not exists districts text[];
alter table public.hibcw_zones enable row level security;
drop policy if exists hibcw_public_read on public.hibcw_zones;
create policy hibcw_public_read on public.hibcw_zones
  for select to anon, authenticated using (active or public.hibcw_is_staff());
drop policy if exists hibcw_admin_write on public.hibcw_zones;
create policy hibcw_admin_write on public.hibcw_zones
  for all to authenticated using (public.hibcw_is_admin()) with check (public.hibcw_is_admin());
grant select on public.hibcw_zones to anon, authenticated;
grant insert, update, delete on public.hibcw_zones to authenticated;

-- Which zone (if any) a map point falls in
create or replace function public.hibcw_zone_for_point(p_lat double precision, p_lng double precision)
returns text
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
declare
  z record; n int; i int; j int;
  xi double precision; yi double precision; xj double precision; yj double precision;
  inside boolean;
begin
  if p_lat is null or p_lng is null then return null; end if;
  for z in select id, ring from public.hibcw_zones where active order by id loop
    n := jsonb_array_length(z.ring);
    if n < 3 then continue; end if;
    inside := false;
    j := n - 1;
    for i in 0 .. n - 1 loop
      xi := (z.ring->i->>0)::double precision; yi := (z.ring->i->>1)::double precision;
      xj := (z.ring->j->>0)::double precision; yj := (z.ring->j->>1)::double precision;
      if ((yi > p_lat) <> (yj > p_lat))
         and (p_lng < (xj - xi) * (p_lat - yi) / (yj - yi) + xi) then
        inside := not inside;
      end if;
      j := i;
    end loop;
    if inside then return z.id; end if;
  end loop;
  return null;
end;
$$;
grant execute on function public.hibcw_zone_for_point(double precision, double precision) to anon, authenticated;

-- A zone id that really exists and belongs to that district (else null)
create or replace function public.hibcw_valid_zone(p_zone text, p_district text)
returns text
language sql stable security definer set search_path = public
as $$
  select id from public.hibcw_zones
   where id = p_zone and active
     and (p_district is null or p_district = any(coalesce(districts, array[district])));
$$;
grant execute on function public.hibcw_valid_zone(text, text) to anon, authenticated;

-- ── Zone columns ────────────────────────────────────────────────────
alter table public.incidents           add column if not exists zone text;
alter table public.district_alerts     add column if not exists zone text;   -- null = whole district
alter table public.member_applications add column if not exists zone text;
alter table public.business_registry   add column if not exists zone text;
alter table public.admin_roles         add column if not exists zone text;   -- for Zone Leads

create index if not exists incidents_zone_idx           on public.incidents (zone);
create index if not exists member_applications_zone_idx on public.member_applications (zone);
create index if not exists business_registry_zone_idx   on public.business_registry (zone);

-- the public can read a report's and an alert's zone
grant select (zone) on public.incidents       to anon;
grant select (zone) on public.district_alerts to anon;

-- Keep every zone value correct, whoever saves the record
create or replace function public.hibcw_set_zone()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  if tg_table_name = 'incidents' then
    new.zone := public.hibcw_zone_for_point(new.lat, new.lng);
  elsif tg_table_name = 'admin_roles' then
    new.zone := case when new.role = 'zone_lead' then public.hibcw_valid_zone(new.zone, null) end;
    if new.role = 'zone_lead' then
      new.district := (select district from public.hibcw_zones where id = new.zone);
    end if;
  else
    new.zone := public.hibcw_valid_zone(new.zone, new.district);
  end if;
  return new;
end;
$$;
revoke all on function public.hibcw_set_zone() from public;

drop trigger if exists hibcw_set_zone on public.incidents;
create trigger hibcw_set_zone before insert or update of lat, lng, zone on public.incidents
  for each row execute function public.hibcw_set_zone();
drop trigger if exists hibcw_set_zone on public.district_alerts;
create trigger hibcw_set_zone before insert or update of zone, district on public.district_alerts
  for each row execute function public.hibcw_set_zone();
drop trigger if exists hibcw_set_zone on public.member_applications;
create trigger hibcw_set_zone before insert or update of zone, district on public.member_applications
  for each row execute function public.hibcw_set_zone();
drop trigger if exists hibcw_set_zone on public.business_registry;
create trigger hibcw_set_zone before insert or update of zone, district on public.business_registry
  for each row execute function public.hibcw_set_zone();
drop trigger if exists hibcw_set_zone on public.admin_roles;
create trigger hibcw_set_zone before insert or update of zone, role on public.admin_roles
  for each row execute function public.hibcw_set_zone();

-- ── Zone Lead helpers ───────────────────────────────────────────────
create or replace function public.hibcw_my_zone()
returns text
language sql stable security definer set search_path = public
as $$
  select zone from public.admin_roles
   where user_id = auth.uid() and role = 'zone_lead' limit 1;
$$;

-- Superadmins, admins and Captains (everyone on staff except Zone Leads)
create or replace function public.hibcw_is_core_staff()
returns boolean
language sql stable security definer set search_path = public
as $$
  select exists (select 1 from public.admin_roles
                  where user_id = auth.uid() and role in ('superadmin', 'admin', 'captain'));
$$;
revoke all on function public.hibcw_my_zone()        from public;
revoke all on function public.hibcw_is_core_staff()  from public;
grant execute on function public.hibcw_my_zone()       to anon, authenticated;
grant execute on function public.hibcw_is_core_staff() to anon, authenticated;

-- Superadmin "Manage Admins" helper, now with Zone Leads
create or replace function public.hibcw_upsert_role(p_email text, p_role text, p_district text, p_zone text)
returns void
language plpgsql security definer set search_path = public, auth
as $$
declare
  v_email text := lower(trim(p_email));
begin
  if not public.hibcw_is_superadmin() then
    raise exception 'Only a superadmin can manage accounts';
  end if;
  if p_role not in ('superadmin', 'admin', 'captain', 'zone_lead') then
    raise exception 'Invalid role: %', p_role;
  end if;
  if p_role = 'zone_lead' and public.hibcw_valid_zone(p_zone, null) is null then
    raise exception 'Choose a zone for this Zone Lead';
  end if;
  insert into public.admin_roles (email, role, district, zone, user_id)
  values (v_email, p_role,
          case when p_role = 'captain' then p_district end,
          case when p_role = 'zone_lead' then p_zone end,
          (select id from auth.users where lower(email) = v_email limit 1))
  on conflict (email) do update
    set role     = excluded.role,
        district = excluded.district,
        zone     = excluded.zone,
        user_id  = coalesce(public.admin_roles.user_id, excluded.user_id);
end;
$$;
revoke execute on function public.hibcw_upsert_role(text, text, text, text) from public, anon;
grant  execute on function public.hibcw_upsert_role(text, text, text, text) to authenticated;

-- ── What Zone Leads can do ──────────────────────────────────────────
-- Notes on their zone's reports
drop policy if exists hibcw_zone_lead_notes on public.incident_notes;
create policy hibcw_zone_lead_notes on public.incident_notes
  for all to authenticated
  using (exists (select 1 from public.incidents i
                  where i.id = incident_notes.incident_id
                    and i.zone is not null and i.zone = public.hibcw_my_zone()))
  with check (exists (select 1 from public.incidents i
                  where i.id = incident_notes.incident_id
                    and i.zone is not null and i.zone = public.hibcw_my_zone()));

-- Zone alerts for their own zone only (sending and editing; not deleting)
drop policy if exists hibcw_zone_lead_alert_insert on public.district_alerts;
create policy hibcw_zone_lead_alert_insert on public.district_alerts
  for insert to authenticated
  with check (zone is not null and zone = public.hibcw_my_zone());
drop policy if exists hibcw_zone_lead_alert_update on public.district_alerts;
create policy hibcw_zone_lead_alert_update on public.district_alerts
  for update to authenticated
  using (zone is not null and zone = public.hibcw_my_zone())
  with check (zone is not null and zone = public.hibcw_my_zone());

-- Read-only: members and businesses in their zone (for counts and contact)
drop policy if exists hibcw_zone_lead_read on public.member_applications;
create policy hibcw_zone_lead_read on public.member_applications
  for select to authenticated
  using (zone is not null and zone = public.hibcw_my_zone() and status = 'approved');
drop policy if exists hibcw_zone_lead_read on public.business_registry;
create policy hibcw_zone_lead_read on public.business_registry
  for select to authenticated
  using (zone is not null and zone = public.hibcw_my_zone() and status = 'approved');

-- KIAA's growth tracker stays with core staff
do $$
declare t text;
begin
  foreach t in array array['tracker_milestones', 'tracker_monthly', 'tracker_quarterly'] loop
    if to_regclass('public.' || t) is not null then
      execute format('drop policy if exists hibcw_staff_all on public.%I', t);
      execute format('create policy hibcw_staff_all on public.%I for all to authenticated
                        using (public.hibcw_is_core_staff()) with check (public.hibcw_is_core_staff())', t);
    end if;
  end loop;
end $$;

-- ── Public-form cleanup now also applies to Zone Leads ──────────────
create or replace function public.hibcw_clean_public_insert()
returns trigger
language plpgsql security definer
set search_path = public, private, pg_temp
as $$
begin
  -- Only superadmins, admins and Captains (and the SQL editor / server
  -- functions) may set these fields; Zone Leads and the public may not.
  if coalesce(nullif(current_setting('role', true), ''), 'none') not in ('anon', 'authenticated')
     or public.hibcw_is_core_staff() then
    return new;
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

-- ── Stored photos: only core staff can replace or remove them ───────
drop policy if exists hibcw_media_update on storage.objects;
create policy hibcw_media_update on storage.objects
  for update to authenticated
  using (bucket_id = 'incident-media' and public.hibcw_is_core_staff())
  with check (bucket_id = 'incident-media' and public.hibcw_is_core_staff());
drop policy if exists hibcw_media_delete on storage.objects;
create policy hibcw_media_delete on storage.objects
  for delete to authenticated
  using (bucket_id = 'incident-media' and public.hibcw_is_core_staff());

-- ── Zone Lead contact cards on the public map ───────────────────────
create or replace view public.public_zone_leads
with (security_invoker = false) as
  select r.zone, r.full_name, r.email
    from public.admin_roles r
    join public.hibcw_zones z on z.id = r.zone and z.active
   where r.role = 'zone_lead' and r.zone is not null;
revoke all on public.public_zone_leads from public;
grant select on public.public_zone_leads to anon, authenticated;

-- ── The four zones drawn December 2026 ──────────────────────────────
insert into public.hibcw_zones (id, name, district, districts, color, ring) values
('downtown-hilo', 'Downtown Hilo', 'north-hilo', array['north-hilo'], '#0B7A68',
 '[[-155.083767,19.723256],[-155.085613,19.724791],[-155.086772,19.72673],[-155.087373,19.727618],[-155.089734,19.726124],[-155.091322,19.725639],[-155.092524,19.724468],[-155.091923,19.723539],[-155.091408,19.723781],[-155.088188,19.719177],[-155.086257,19.720752],[-155.084883,19.721762]]'),
('kanoelehua-industrial', 'Kanoelehua Industrial Area', 'south-hilo', array['south-hilo'], '#C42F3A',
 '[[-155.070133,19.705284],[-155.07014,19.707104],[-155.064559,19.707225],[-155.064216,19.707265],[-155.064216,19.709487],[-155.064259,19.710052],[-155.062156,19.710133],[-155.062284,19.710739],[-155.060911,19.71086],[-155.060435,19.710703],[-155.060328,19.710541],[-155.059781,19.710663],[-155.059502,19.710673],[-155.058643,19.710491],[-155.057484,19.710249],[-155.056937,19.710244],[-155.056572,19.71039],[-155.055059,19.711491],[-155.054383,19.711133],[-155.053911,19.710486],[-155.053589,19.709517],[-155.053418,19.709234],[-155.050992,19.707469],[-155.048288,19.699108],[-155.057516,19.696401],[-155.061337,19.695391],[-155.066743,19.695122],[-155.067452,19.695059],[-155.06757,19.695968],[-155.066239,19.696089],[-155.066303,19.696826],[-155.067677,19.698967],[-155.068654,19.700552],[-155.071185,19.704577]]'),
('waiakea-houselots', 'Waiākea Houselots', 'north-hilo', array['north-hilo', 'south-hilo'], '#1F4FAE',
 '[[-155.083605,19.723166],[-155.084828,19.721712],[-155.086203,19.720679],[-155.083263,19.716125],[-155.080513,19.711838],[-155.0768,19.706183],[-155.075191,19.707112],[-155.070083,19.707153],[-155.064297,19.707243],[-155.064254,19.711243],[-155.064297,19.715364],[-155.064211,19.722514],[-155.069275,19.722595],[-155.074195,19.722004],[-155.078702,19.722125]]'),
('keaau-shipman', 'Keaʻau Shipman', 'upper-puna', array['upper-puna'], '#C98A1B',
 '[[-155.046606,19.642092],[-155.049932,19.640051],[-155.049396,19.639263],[-155.054482,19.636233],[-155.053452,19.634899],[-155.056264,19.633747],[-155.057315,19.632879],[-155.056457,19.63199],[-155.05562,19.631606],[-155.054826,19.631464],[-155.054096,19.631484],[-155.052851,19.632091],[-155.051757,19.632636],[-155.051306,19.633182],[-155.050748,19.633828],[-155.048215,19.635],[-155.047786,19.635162],[-155.045983,19.635384],[-155.044567,19.635627],[-155.04227,19.635748]]')
on conflict (id) do update
  set name = excluded.name, district = excluded.district, districts = excluded.districts,
      color = excluded.color, ring = excluded.ring;

-- Every zone covers at least its home district
update public.hibcw_zones
   set districts = array_append(coalesce(districts, '{}'), district)
 where districts is null or not (district = any(districts));

-- Tag existing reports with their zone
update public.incidents set zone = public.hibcw_zone_for_point(lat, lng)
 where lat is not null and lng is not null;

-- ── Staff accounts: a Zone Lead can't move themselves to another zone,
--    and only core staff (Admins, Superadmins, Captains) can see the staff list.
create or replace function public.hibcw_guard_admin_roles()
returns trigger
language plpgsql security definer set search_path = public
as $$
begin
  if auth.uid() is null or public.hibcw_is_superadmin() then
    return new;   -- service role / SQL editor, or a superadmin
  end if;
  if new.role      is distinct from old.role
  or new.district  is distinct from old.district
  or new.zone      is distinct from old.zone
  or new.email     is distinct from old.email
  or new.user_id   is distinct from old.user_id
  or new.full_name is distinct from old.full_name
  or new.id        is distinct from old.id then
    raise exception 'Only a superadmin can change account details';
  end if;
  return new;
end;
$$;

drop policy if exists hibcw_staff_read on public.admin_roles;
create policy hibcw_staff_read on public.admin_roles
  for select to authenticated using (public.hibcw_is_core_staff());

-- ── Zone Leads only read their own zone's reports and alerts ────────
-- (Admins, Superadmins and Captains keep reading every report.)
drop policy if exists hibcw_staff_read_all on public.incidents;
create policy hibcw_staff_read_all on public.incidents
  for select to authenticated
  using (public.hibcw_is_core_staff() or (zone is not null and zone = public.hibcw_my_zone()));

drop policy if exists hibcw_staff_read on public.district_alerts;
create policy hibcw_staff_read on public.district_alerts
  for select to authenticated
  using (public.hibcw_is_core_staff() or (zone is not null and zone = public.hibcw_my_zone()));

-- Removing a report's photos/videos is for Admins only (as with reports)
drop policy if exists hibcw_staff_delete on public.incident_media;
create policy hibcw_staff_delete on public.incident_media
  for delete to authenticated using (public.hibcw_is_admin());
