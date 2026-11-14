// Called by the browser while the user is active, so the server-side idle timer in the middleware stays current.
export async function GET() {
  return new Response(null, { status: 204, headers: { 'Cache-Control': 'no-store' } })
}
