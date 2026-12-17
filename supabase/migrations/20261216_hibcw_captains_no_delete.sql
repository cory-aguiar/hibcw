-- HIBCW: District Captains can archive, but not permanently delete.
-- Only KIAA admins and superadmins can delete incidents, photos,
-- district alerts, member applications and registered businesses.
-- Captains keep everything else they have today (view, archive, restore,
-- approve/reject in their district, notes, sending alerts).
--
-- Safe to run more than once. Deletes nothing.

create or replace function public.hibcw_is_admin()
returns boolean
language sql stable security definer set search_path = public
as $$
  select exists (select 1 from public.admin_roles
                 where user_id = auth.uid() and role in ('admin', 'superadmin'));
$$;

revoke all    on function public.hibcw_is_admin() from public;
grant execute on function public.hibcw_is_admin() to anon, authenticated;

-- "Restrictive" rules are added on top of the existing ones:
-- a delete now needs staff access AND admin access.
drop policy if exists hibcw_admin_only_delete on public.incidents;
create policy hibcw_admin_only_delete on public.incidents
  as restrictive for delete to authenticated using (public.hibcw_is_admin());

drop policy if exists hibcw_admin_only_delete on public.incident_media;
create policy hibcw_admin_only_delete on public.incident_media
  as restrictive for delete to authenticated using (public.hibcw_is_admin());

drop policy if exists hibcw_admin_only_delete on public.district_alerts;
create policy hibcw_admin_only_delete on public.district_alerts
  as restrictive for delete to authenticated using (public.hibcw_is_admin());

drop policy if exists hibcw_admin_only_delete on public.member_applications;
create policy hibcw_admin_only_delete on public.member_applications
  as restrictive for delete to authenticated using (public.hibcw_is_admin());

drop policy if exists hibcw_admin_only_delete on public.business_registry;
create policy hibcw_admin_only_delete on public.business_registry
  as restrictive for delete to authenticated using (public.hibcw_is_admin());
