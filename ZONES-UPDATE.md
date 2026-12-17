# Zones and Zone Leads (December 2026)

Zones are areas inside a district (for example, Kanoelehua Industrial Area inside District 3).
Each zone can have a **Zone Lead** who helps the District Captain.

## Zones in this release

| Zone | District | Color |
|---|---|---|
| Downtown Hilo | District 2 — North Hilo | teal |
| Kanoelehua Industrial Area | District 3 — South Hilo | red |
| Waiākea Houselots | Districts 2 and 3 (crosses the line) | blue |
| Keaʻau Shipman | District 5 — Upper Puna | gold |

A zone can cross a district line. Waiākea Houselots sits in Districts 2 and 3: businesses on
either side belong to it, its zone alerts reach both sides, and both District Captains get a copy.
Each business is still approved by its own district's Captain.

Reports get their zone automatically from the map pin. Members and businesses get it from
their address when they join (they can also pick it). Admins and Captains can change it.

## What a Zone Lead can do

- Sign in at `/zone.html` (they're sent there automatically from the admin sign-in)
- See their zone: reports, map, member count, alerts
- Add notes to reports in their zone
- Send zone-only alerts (the District Captain gets a copy) and archive them
- Download this month's zone reports as a spreadsheet

They **can't** approve or deny members or businesses, archive reports, send district-wide
alerts, see other zones, or see the Growth Tracker. District alerts still reach everyone in
the district, including people in its zones.

## Install order

1. **Supabase → SQL Editor:** run `supabase/migrations/20261218_hibcw_zones.sql`.
   Do this first. The new pages ask for the `zone` column and will show errors without it.
2. **Supabase → Edge Functions:** redeploy from `supabase/dashboard-paste/`:
   `send-district-alert-email`, `invite-staff`, `send-approval-email`, `send-denial-email`,
   `send-member-approval-email`, `send-member-denial-email`.
3. **GitHub:** upload the pages (`index.html`, `index-mobile.html`, `admin.html`,
   `admin-mobile.html`, `apply.html`, `register-business.html`, the new `zone.html`) and `vercel.json`.
4. **Invite a Zone Lead:** Manage Accounts → role **Zone Lead** → pick the zone → Send Invite.

## Changing a zone's shape later

Draw it in the zone drawing tool and send the coordinates to be turned into an update for
`public.hibcw_zones` (`ring` column). Downtown Hilo's shape can be swapped in once the
Downtown Hilo Association shares its official boundary.
