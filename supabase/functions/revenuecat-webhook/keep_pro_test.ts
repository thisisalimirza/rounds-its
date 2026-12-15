// deno test supabase/functions/revenuecat-webhook/keep_pro_test.ts
import { keepMirrorInstead, type MirrorPatch } from "./state.ts";

const expired: MirrorPatch = { subscription_status: "expired", subscription_will_renew: false, subscription_product_id: null, subscription_store: null, subscription_period_type: null, subscription_expires_at: null };
const active: MirrorPatch = { ...expired, subscription_status: "active", subscription_store: "app_store" };
const live = { subscription_status: "active", subscription_expires_at: null };
const NOW = Date.parse("2026-12-15T00:00:00Z");

function eq(a: unknown, b: unknown) { if (a !== b) throw new Error(`expected ${b}, got ${a}`); }

Deno.test("keeps a live mirror with a recorded comp when RevenueCat has no Pro", () => {
  eq(keepMirrorInstead({ pro_source: "master", ...live }, expired, NOW), true);
  eq(keepMirrorInstead({ pro_source: "referral", ...live }, expired, NOW), true);
});
Deno.test("writes when RevenueCat has Pro", () => {
  eq(keepMirrorInstead({ pro_source: "master", ...live }, active, NOW), false);
});
Deno.test("writes for a purchase-only account (no comp)", () => {
  eq(keepMirrorInstead({ pro_source: "none", ...live }, expired, NOW), false);
  eq(keepMirrorInstead({ pro_source: null, ...live }, expired, NOW), false);
});
Deno.test("nothing to protect when the mirror is already free or lapsed", () => {
  eq(keepMirrorInstead({ pro_source: "master", subscription_status: "expired", subscription_expires_at: null }, expired, NOW), false);
  eq(keepMirrorInstead({ pro_source: "master", subscription_status: "active", subscription_expires_at: "2026-01-01T00:00:00Z" }, expired, NOW), false);
});
Deno.test("no profile row", () => { eq(keepMirrorInstead(null, expired, NOW), false); });
