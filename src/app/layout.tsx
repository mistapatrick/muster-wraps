import type { Metadata, Viewport } from 'next'
import { headers } from 'next/headers'
import './globals.css'

export const metadata: Metadata = {
  title: 'Muster Wraps',
  description: 'Sales, stock, costing and accounts for Muster Wraps Limited',
  manifest: '/manifest.webmanifest',
  robots: { index: false, follow: false },
  appleWebApp: { capable: true, title: 'Muster Wraps', statusBarStyle: 'black' },
}
export const viewport: Viewport = { width: 'device-width', initialScale: 1, themeColor: '#0c0c0d' }

export default async function RootLayout({ children }: { children: React.ReactNode }) {
  // Reading the request headers makes every page render per request, which the nonce-based CSP requires.
  await headers()
  return (
    <html lang="en-NG">
      <body className="font-sans antialiased">{children}</body>
    </html>
  )
}
