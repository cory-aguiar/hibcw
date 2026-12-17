// ─────────────────────────────────────────────────────────────────────────────
// HIBCW — invite-staff  (Supabase Edge Function)
//
// Called by "Manage Admins → Send Invite" in admin.html. Superadmins only.
// Creates or updates the person's HIBCW role and emails them a link to set
// their password. Accounts are never created from the browser, so public
// sign-ups can stay turned off in Supabase → Authentication.
//
// Deploy with JWT verification OFF (the staff check below does the work):
//   supabase functions deploy invite-staff --no-verify-jwt
// Optional secret: HIBCW_SITE_URL (default https://hibcw.kiaahilo.org)
// ─────────────────────────────────────────────────────────────────────────────

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

// ── Staff check (same as _shared/require-staff.ts, inlined for the dashboard editor) ──

type Staff = {
  user_id: string;
  email: string;
  role: string;            // superadmin | admin | captain
  district: string | null; // set for captains
  zone: string | null;     // set for Zone Leads
};

type Result = { staff: Staff; denied?: undefined } | { staff?: undefined; denied: Response };

async function requireStaff(
  req: Request,
  cors: Record<string, string>,
): Promise<Result> {
  const deny = (status: number, error: string): Result => ({
    denied: new Response(JSON.stringify({ error }), {
      status,
      headers: { ...cors, "Content-Type": "application/json" },
    }),
  });

  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "").trim();
  const url = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !serviceKey) return deny(500, "Server configuration missing");
  if (!token) return deny(401, "Sign in to the HIBCW admin to do this.");

  const admin = createClient(url, serviceKey, { auth: { persistSession: false } });

  // Validates the token's signature and expiry; the public anon key fails here.
  const { data: userData, error: userErr } = await admin.auth.getUser(token);
  if (userErr || !userData?.user) return deny(401, "Your session has expired. Please sign in again.");

  const { data: role, error: roleErr } = await admin
    .from("admin_roles")
    .select("email, role, district, zone")
    .eq("user_id", userData.user.id)
    .maybeSingle();
  if (roleErr) return deny(500, "Could not check staff access");
  if (!role) return deny(403, "Only HIBCW staff can do this.");

  return {
    staff: {
      user_id: userData.user.id,
      email: role.email,
      role: role.role,
      district: role.district ?? null,
      zone: role.zone ?? null,
    },
  };
}


const CORS = {
  "Access-Control-Allow-Origin":  "*",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type, Authorization",
};

const DISTRICTS = ["hamakua", "north-hilo", "south-hilo", "lower-puna", "upper-puna",
                   "kau", "south-kona", "north-kona", "north-kohala"];

const reply = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json" } });

Deno.serve(async (req: Request): Promise<Response> => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });
  if (req.method !== "POST") return reply(405, { error: "Method not allowed" });

  const access = await requireStaff(req, CORS);
  if (access.denied) return access.denied;
  if (access.staff.role !== "superadmin") return reply(403, { error: "Only a superadmin can invite staff." });

  let body: { email?: string; role?: string; district?: string | null; zone?: string | null; redirectTo?: string };
  try { body = await req.json(); } catch { return reply(400, { error: "Invalid JSON body" }); }

  const email = String(body.email ?? "").trim().toLowerCase();
  const role = String(body.role ?? "");
  const district = role === "captain" ? String(body.district ?? "") : null;
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) return reply(400, { error: "Enter a valid email address." });
  if (!["superadmin", "admin", "captain", "zone_lead"].includes(role)) return reply(400, { error: "Invalid role." });
  if (role === "captain" && !DISTRICTS.includes(district!)) return reply(400, { error: "Choose a district for this captain." });

  // Only send people back to HIBCW's own site
  const site = (Deno.env.get("HIBCW_SITE_URL") || "https://hibcw.kiaahilo.org").replace(/\/$/, "");
  let redirectTo = `${site}/admin.html`;
  try {
    const r = new URL(String(body.redirectTo ?? ""));
    if (r.origin === new URL(site).origin) redirectTo = r.origin + r.pathname;
  } catch { /* keep the default */ }

  const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
                          { auth: { persistSession: false } });

  // Zone Leads: the zone must exist (its district is filled in by the database)
  let zone: string | null = null;
  if (role === "zone_lead") {
    zone = String(body.zone ?? "");
    const { data: z } = await db.from("hibcw_zones").select("id").eq("id", zone).maybeSingle();
    if (!z) return reply(400, { error: "Choose a zone for this Zone Lead." });
  }

  // 1. Role record first, so the new login is linked to it automatically
  const { error: roleErr } = await db.from("admin_roles")
    .upsert({ email, role, district, zone }, { onConflict: "email" });
  if (roleErr) return reply(500, { error: "Could not save the role: " + roleErr.message });

  // 2. Invite email (new person) …
  const { data: invited, error: invErr } = await db.auth.admin.inviteUserByEmail(email, { redirectTo });
  if (!invErr) {
    if (invited?.user?.id) {
      await db.from("admin_roles").update({ user_id: invited.user.id }).eq("email", email).is("user_id", null);
    }
    return reply(200, { ok: true, invited: true });
  }

  // … or, if they already have a login, link it and send a set-password email instead
  const exists = /already|registered|exists/i.test(invErr.message ?? "");
  if (!exists) return reply(502, { error: "Invite email failed: " + invErr.message });

  for (let page = 1; page <= 20; page++) {
    const { data, error } = await db.auth.admin.listUsers({ page, perPage: 200 });
    if (error) break;
    const u = data.users.find((x) => (x.email ?? "").toLowerCase() === email);
    if (u) { await db.from("admin_roles").update({ user_id: u.id }).eq("email", email); break; }
    if (data.users.length < 200) break;
  }
  const { error: resetErr } = await db.auth.resetPasswordForEmail(email, { redirectTo });
  if (resetErr) return reply(502, { error: "Role saved, but the email failed: " + resetErr.message });
  return reply(200, { ok: true, invited: false, existing: true });
});
