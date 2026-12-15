// PROPOSED, NOT DEPLOYED. Destination: rounds-web `app/api/hospital/app-session/route.ts`.
// It only changes anything once the owner approves it and it ships on the web.
// See docs/HOSPITAL_IOS_PLAN.md (Phase 1).
//
// The iPhone app opens Rounds Hospital in a web view. The web game reads the
// player from a Supabase cookie session; the app holds its own Supabase session
// (access + refresh token). Copying the app's tokens into web cookies would put
// one refresh token in two clients, and with refresh-token rotation the first
// to refresh can revoke the other. So this route gives the web view its OWN
// session for the same player:
//
//   GET /api/hospital/app-session?next=/hospital
//   Authorization: Bearer <the app's access token>     (a header, never the URL)
//
//   1. Verify the token with the auth server (as getSessionUser does).
//   2. Refuse tokens older than 5 minutes: the app refreshes right before it
//      calls, so a leaked old access token can't be turned into a long-lived
//      web session.
//   3. Refuse accounts without an email: the web game refuses anonymous
//      sessions (canPlayHospital), and an email is what a magic link needs.
//   4. If the web view's cookie already belongs to this player, just redirect.
//   5. Otherwise mint a one-time magic-link token server-side (generateLink
//      sends no email) and verify it on a cookie client, exactly as
//      app/auth/confirm/route.ts does with an emailed token. Its Set-Cookie
//      rides on the 303 to /hospital.
//
// Who may play is still decided by /hospital itself (canPlayHospital); this
// route only refuses when the admin has closed the game, so the app can say so.

import { createServerClient } from '@supabase/ssr'
import { NextResponse, type NextRequest } from 'next/server'
import { getSupabaseAdmin } from '@/lib/supabase/server'
import { syncContent } from '@/lib/hospital/content'

export const dynamic = 'force-dynamic'
// Next 14 caches fetch() in GET routes even when force-dynamic (scripts/route-fetch-cache.test.ts).
export const fetchCache = 'force-no-store'

const MAX_TOKEN_AGE_SECONDS = 300

/** Only the hospital: anything else falls back to the game. */
function hospitalNext(raw: string | null): string {
  if (raw && /^\/hospital(\/[\w\-/]*)?(\?[\w=&%-]*)?$/.test(raw)) return raw
  return '/hospital'
}

function bearer(header: string | null): string | null {
  const match = header?.match(/^Bearer\s+([\w\-.]+)$/)
  return match ? match[1] : null
}

/** Seconds since the token was issued, from its (already verified) payload. */
function tokenAge(jwt: string): number | null {
  const part = jwt.split('.')[1]
  if (!part) return null
  try {
    const payload: unknown = JSON.parse(Buffer.from(part, 'base64url').toString('utf8'))
    if (typeof payload !== 'object' || payload === null || !('iat' in payload)) return null
    const iat = payload.iat
    return typeof iat === 'number' ? Math.floor(Date.now() / 1000) - iat : null
  } catch {
    return null
  }
}

function refuse(status: number, error: string) {
  return NextResponse.json({ error }, { status, headers: { 'Cache-Control': 'no-store' } })
}

export async function GET(request: NextRequest) {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL
  const anon = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY
  if (!url || !anon) return refuse(503, 'not_configured')

  const jwt = bearer(request.headers.get('authorization'))
  if (!jwt) return refuse(401, 'missing_token')

  const admin = getSupabaseAdmin()
  const { data: verified, error: verifyError } = await admin.auth.getUser(jwt)
  const player = verified?.user
  if (verifyError || !player) return refuse(401, 'invalid_token')
  const age = tokenAge(jwt)
  if (age === null || age > MAX_TOKEN_AGE_SECONDS) return refuse(401, 'stale_token')
  if (!player.email) return refuse(403, 'needs_email')

  const settings = await syncContent()
  if (settings.access === 'off') return refuse(403, 'closed')

  const response = NextResponse.redirect(new URL(hospitalNext(request.nextUrl.searchParams.get('next')), request.nextUrl.origin), 303)
  response.headers.set('Cache-Control', 'no-store')
  const supabase = createServerClient(url, anon, {
    cookies: {
      getAll() {
        return request.cookies.getAll()
      },
      setAll(cookiesToSet) {
        cookiesToSet.forEach(({ name, value, options }) => response.cookies.set(name, value, options))
      },
    },
  })

  // Already this player's web session (the usual case after the first visit): no new session.
  const { data: current } = await supabase.auth.getUser()
  if (current.user?.id === player.id) return response

  const { data: link, error: linkError } = await admin.auth.admin.generateLink({ type: 'magiclink', email: player.email })
  const tokenHash = link?.properties?.hashed_token
  if (linkError || !tokenHash) return refuse(502, 'link_failed')
  const { error: otpError } = await supabase.auth.verifyOtp({ type: 'magiclink', token_hash: tokenHash })
  if (otpError) return refuse(502, 'verify_failed')
  return response
}
