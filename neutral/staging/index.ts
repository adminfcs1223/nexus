// Hosts the Nexus integration service for the TEST environment (Supabase project "nexus-test"). Same handler.js as the live
// service; the database address is this project's own platform secret, so it can only ever reach the test database.
// The website view (/site/v1/…) is off here unless a sign-in service is configured for it; the live staff login is never used.
import postgres from "npm:postgres@3.4.5";
import { makeHandler } from "./handler.js";
import { makeSite } from "./site.js";
const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, { max: 4, prepare: false, idle_timeout: 20, connect_timeout: 10 });
const query = (q: string, p: (string | null)[]) => sql.unsafe(q, p);
const handle = makeHandler(query, (m: string) => console.error("nexus-test:", m));
const authUrl = Deno.env.get("NEXUS_SITE_AUTH_URL"), anonKey = Deno.env.get("NEXUS_SITE_AUTH_KEY");
const site = authUrl && anonKey ? makeSite(query, { authUrl, anonKey, floor: "HILLSBOROUGH-TEST", roles: ["shipbay_admin", "shipbay_staff", "wms_employee"], onError: (m: string) => console.error("nexus-test site:", m) }) : null;
Deno.serve(async (req: Request) => {
  const u = new URL(req.url); u.pathname = u.pathname.replace(/^.*?\/nexus(?=\/|$)/, "") || "/";
  const r = new Request(u, req);
  const res = u.pathname.startsWith("/site/") && !site ? new Response(JSON.stringify({ ok: false, error: "not_found", message: "the website view is not enabled in the test environment" }), { status: 404, headers: { "content-type": "application/json; charset=utf-8" } }) : (site && (await site(r))) ?? (await handle(r));
  const h = new Headers(res.headers); h.set("x-nexus-environment", "test");
  return new Response(res.body, { status: res.status, headers: h });
});
