// ─────────────────────────────────────────────────────────────────────────────
// HIBCW — notify-new-submission  (Supabase Edge Function)
//
// Runs automatically when a new member application or business registration
// is saved (called by the database trigger in
// supabase/migrations/20261216_hibcw_notify_new_submission.sql).
//
// Sends two emails:
//   1. "New application to review" → the District Captain(s) for that district
//      and the KIAA inbox.
//   2. "We received your application" → the person or business who submitted.
//
// Secrets (Edge Functions → Secrets in the Supabase dashboard):
//   RESEND_API_KEY         — already set for the other HIBCW emails
//   HIBCW_WEBHOOK_SECRET   — any long random text; must match the SQL trigger
//   HIBCW_NOTIFY_EMAIL     — optional; KIAA inbox (default hibcw@kiaahilo.org)
// SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are provided automatically.
//
// Deploy with JWT verification OFF (the secret header is checked instead):
//   supabase functions deploy notify-new-submission --no-verify-jwt
// ─────────────────────────────────────────────────────────────────────────────

const RESEND_FROM = "HIBCW <noreply@support.kiaahilo.org>";
const SITE        = "https://hibcw.kiaahilo.org";
const DASHBOARD   = `${SITE}/admin.html`;

const DISTRICTS: Record<string, string> = {
  "hamakua":      "District 1 — Hāmākua",
  "north-hilo":   "District 2 — North Hilo",
  "south-hilo":   "District 3 — South Hilo",
  "lower-puna":   "District 4 — Lower Puna",
  "upper-puna":   "District 5 — Upper Puna",
  "kau":          "District 6 — Kaʻū",
  "south-kona":   "District 7 — South Kona",
  "north-kona":   "District 8 — North Kona",
  "north-kohala": "District 9 — Kohala",
};

const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

Deno.serve(async (req: Request): Promise<Response> => {
  if (req.method !== "POST") return json(405, { error: "Method not allowed" });

  // Only the database trigger knows this secret.
  const secret = Deno.env.get("HIBCW_WEBHOOK_SECRET");
  if (!secret || req.headers.get("x-hibcw-secret") !== secret) {
    return json(401, { error: "Unauthorized" });
  }

  let payload: { type?: string; table?: string; record?: Record<string, unknown> };
  try { payload = await req.json(); } catch { return json(400, { error: "Invalid JSON" }); }

  const table  = payload.table;
  const r      = payload.record ?? {};
  if (payload.type !== "INSERT" || (table !== "member_applications" && table !== "business_registry")) {
    return json(200, { skipped: true });
  }
  if (r.status && r.status !== "pending") return json(200, { skipped: true });

  const resendKey = Deno.env.get("RESEND_API_KEY");
  if (!resendKey) return json(500, { error: "RESEND_API_KEY is not set" });

  const isBiz      = table === "business_registry";
  const kind       = isBiz ? "business registration" : "member application";
  const district   = (r.district as string) || "";
  const distLabel  = DISTRICTS[district] || district || "No district selected";
  const person     = str(isBiz ? r.contact_name : r.full_name) || (isBiz ? "Business contact" : "Applicant");
  const business   = str(r.business_name);
  const email      = str(r.email);
  const phone      = str(r.phone);
  const address    = isBiz
    ? str(r.full_address) || [r.street_address, r.city, "HI", r.zip].filter(Boolean).join(", ")
    : [r.business_address, r.business_city, r.business_state, r.business_zip].filter(Boolean).join(", ");

  // ── Who reviews it: the district's Captain(s) + the KIAA inbox ──────────
  const kiaaInbox = Deno.env.get("HIBCW_NOTIFY_EMAIL") || "hibcw@kiaahilo.org";
  const reviewers = new Set<string>([kiaaInbox.toLowerCase()]);
  if (district) {
    try {
      const url = `${Deno.env.get("SUPABASE_URL")}/rest/v1/admin_roles` +
                  `?select=email&role=eq.captain&district=eq.${encodeURIComponent(district)}`;
      const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
      const res = await fetch(url, { headers: { apikey: key, Authorization: `Bearer ${key}` } });
      if (res.ok) {
        for (const row of await res.json() as { email?: string }[]) {
          if (row.email) reviewers.add(row.email.toLowerCase());
        }
      } else {
        console.error("Captain lookup failed:", res.status, await res.text());
      }
    } catch (e) { console.error("Captain lookup error:", e); }
  }

  const results: Record<string, unknown> = {};

  // ── 1. Heads-up to reviewers ─────────────────────────────────────────────
  const rows: [string, string][] = [
    [isBiz ? "Contact" : "Name", person],
    ["Business", business],
    ["Address", address],
    ["District", distLabel],
    ["Email", email],
    ["Phone", phone],
  ].filter(([, v]) => !!v) as [string, string][];

  results.reviewers = await send(resendKey, {
    to: [...reviewers],
    subject: `New HIBCW ${kind}: ${business || person}`,
    html: shell(
      `New ${kind} to review`,
      `<p style="${P}">A new ${kind} was just submitted and is waiting for review.</p>
       ${table_(rows)}
       ${button("Review in the dashboard", DASHBOARD)}
       <p style="${SMALL}">Look under ${isBiz ? "Business Registry" : "Applications"} → Pending.
       You're receiving this because you're a District Captain for ${esc(distLabel)} or on the KIAA team.</p>`,
    ),
    text:
`A new ${kind} was just submitted and is waiting for review.

${rows.map(([k, v]) => `${k}: ${v}`).join("\n")}

Review it in the dashboard: ${DASHBOARD}
(${isBiz ? "Business Registry" : "Applications"} → Pending)`,
  });

  // ── 2. "We got it" to the submitter ─────────────────────────────────────
  if (email && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
    const what = isBiz ? `the registration for ${business || "your business"}` : "your HIBCW member application";
    results.submitter = await send(resendKey, {
      to: [email],
      reply_to: kiaaInbox,
      subject: isBiz ? "We received your HIBCW business registration" : "We received your HIBCW member application",
      html: shell(
        isBiz ? "Registration received" : "Application received",
        `<p style="${P}">Aloha ${esc(person)},</p>
         <p style="${P}">Mahalo for joining the Hawaiʻi Island Business Crime Watch. We received ${esc(what)}.</p>
         <p style="${P}">Your District Captain (${esc(distLabel)}) will review it, usually within a few days.
         You'll get another email as soon as it's approved.</p>
         <p style="${P}">In the meantime, you can already view the map and report incidents at
         <a href="${SITE}" style="color:#00c9a7;">hibcw.kiaahilo.org</a>.</p>
         <p style="${SMALL}">Questions? Just reply to this email or write to ${esc(kiaaInbox)}.
         If you didn't submit this, you can ignore this email.</p>`,
      ),
      text:
`Aloha ${person},

Mahalo for joining the Hawaiʻi Island Business Crime Watch. We received ${what}.

Your District Captain (${distLabel}) will review it, usually within a few days. You'll get another email as soon as it's approved.

In the meantime, you can already view the map and report incidents at ${SITE}

Questions? Reply to this email or write to ${kiaaInbox}.
If you didn't submit this, you can ignore this email.`,
    });
  }

  return json(200, { ok: true, results });
});

// ── helpers ─────────────────────────────────────────────────────────────────
async function send(key: string, body: Record<string, unknown>) {
  try {
    const res = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { "Content-Type": "application/json", Authorization: `Bearer ${key}` },
      body: JSON.stringify({ from: RESEND_FROM, ...body }),
    });
    const out = await res.json().catch(() => ({}));
    if (!res.ok) console.error("Resend error:", out);
    return { ok: res.ok, ...out };
  } catch (e) {
    console.error("Resend request failed:", e);
    return { ok: false };
  }
}

function str(v: unknown): string { return v == null ? "" : String(v).trim(); }

function esc(s: string): string {
  return String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
}

const P     = "margin:0 0 14px;color:#eef3f8;font-size:15px;line-height:1.6;";
const SMALL = "margin:18px 0 0;color:#7a8fa6;font-size:12px;line-height:1.6;";

function table_(rows: [string, string][]): string {
  return `<table width="100%" cellpadding="0" cellspacing="0" style="background:#18293f;border:1px solid rgba(0,201,167,.2);border-radius:8px;margin:6px 0 20px;">
    <tr><td style="padding:14px 18px;">
      <table width="100%" cellpadding="0" cellspacing="0">
        ${rows.map(([k, v]) => `<tr>
          <td style="color:#7a8fa6;font-size:12px;padding:5px 0;width:30%;font-family:'Courier New',monospace;letter-spacing:.04em;vertical-align:top;">${esc(k.toUpperCase())}</td>
          <td style="color:#eef3f8;font-size:13px;padding:5px 0;">${esc(v)}</td>
        </tr>`).join("")}
      </table>
    </td></tr>
  </table>`;
}

function button(label: string, href: string): string {
  return `<table cellpadding="0" cellspacing="0"><tr>
    <td style="background:#00c9a7;border-radius:6px;">
      <a href="${href}" style="display:inline-block;padding:12px 24px;color:#0b1524;font-size:14px;font-weight:700;text-decoration:none;">${esc(label)}</a>
    </td></tr></table>`;
}

function shell(title: string, inner: string): string {
  const year = new Date().getFullYear();
  return `<!DOCTYPE html><html lang="en"><head><meta charset="UTF-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>${esc(title)}</title></head>
<body style="margin:0;padding:0;background:#0b1524;font-family:'Helvetica Neue',Helvetica,Arial,sans-serif;">
<table width="100%" cellpadding="0" cellspacing="0" style="background:#0b1524;padding:32px 0;"><tr><td align="center">
  <table width="600" cellpadding="0" cellspacing="0" style="max-width:600px;width:100%;border-radius:12px;overflow:hidden;border:1px solid rgba(0,201,167,.18);">
    <tr><td style="background:#111e30;padding:28px 32px 18px;text-align:center;border-bottom:1px solid rgba(0,201,167,.15);">
      <p style="margin:0 0 6px;color:#00c9a7;font-size:10px;letter-spacing:3px;text-transform:uppercase;font-weight:700;">Hawaiʻi Island Business Crime Watch</p>
      <h1 style="margin:0;color:#eef3f8;font-size:22px;font-weight:700;">${esc(title)}</h1>
    </td></tr>
    <tr><td style="background:#111e30;padding:26px 32px 30px;">${inner}</td></tr>
    <tr><td style="background:#0b1524;padding:16px 32px;text-align:center;">
      <p style="margin:0;color:#4a5d73;font-size:11px;">&copy; ${year} Hawaiʻi Island Business Crime Watch &middot; A Program of KIAA &middot; kiaahilo.org</p>
    </td></tr>
  </table>
</td></tr></table></body></html>`;
}
