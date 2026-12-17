-- HIBCW: email the District Captain + KIAA when a new member application
-- or business registration comes in, and send the submitter a
-- "we received it" email. The emails themselves are sent by the
-- notify-new-submission Edge Function; this file just calls it.
--
-- BEFORE RUNNING: replace the two values in step 3 (your project URL and
-- the same secret you saved as HIBCW_WEBHOOK_SECRET in Edge Functions → Secrets).
-- Safe to run more than once. Deletes no data.

-- 1. Supabase's built-in tool for calling web addresses from the database
create extension if not exists pg_net;

-- 2. Private settings (not reachable from the website)
create schema if not exists private;
create table if not exists private.hibcw_notify_settings (
  id           int primary key default 1 check (id = 1),
  function_url text not null,
  secret       text not null,
  enabled      boolean not null default true
);
revoke all on private.hibcw_notify_settings from public;

-- 3. ▼▼ Replace YOUR-PROJECT-REF and PASTE-YOUR-SECRET-HERE ▼▼
insert into private.hibcw_notify_settings (id, function_url, secret)
values (1,
  'https://YOUR-PROJECT-REF.supabase.co/functions/v1/notify-new-submission',
  'PASTE-YOUR-SECRET-HERE')
on conflict (id) do update
  set function_url = excluded.function_url,
      secret       = excluded.secret;

-- 4. What runs after each new submission. If anything goes wrong here,
--    the application/registration is still saved; only the email is skipped.
create or replace function private.hibcw_notify_new_submission()
returns trigger
language plpgsql security definer
set search_path = private, public, extensions, pg_temp
as $$
declare
  s private.hibcw_notify_settings;
begin
  select * into s from private.hibcw_notify_settings where id = 1;
  if not found or not s.enabled or s.secret like 'PASTE-%' then
    return new;
  end if;

  perform net.http_post(
    url     := s.function_url,
    headers := jsonb_build_object(
                 'Content-Type',  'application/json',
                 'x-hibcw-secret', s.secret),
    body    := jsonb_build_object(
                 'type',   'INSERT',
                 'table',  TG_TABLE_NAME,
                 'record', to_jsonb(new))
  );
  return new;
exception when others then
  raise warning 'HIBCW notify skipped: %', sqlerrm;
  return new;
end;
$$;

revoke all on function private.hibcw_notify_new_submission() from public;

-- 5. Hook it up to both forms
drop trigger if exists hibcw_notify_new on public.member_applications;
create trigger hibcw_notify_new
  after insert on public.member_applications
  for each row when (new.status = 'pending')
  execute function private.hibcw_notify_new_submission();

drop trigger if exists hibcw_notify_new on public.business_registry;
create trigger hibcw_notify_new
  after insert on public.business_registry
  for each row when (new.status = 'pending')
  execute function private.hibcw_notify_new_submission();

-- To pause these emails later without removing anything:
--   update private.hibcw_notify_settings set enabled = false;
