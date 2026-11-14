import type { MetadataRoute } from 'next'

export default function manifest(): MetadataRoute.Manifest {
  return {
    name: 'Muster Wraps',
    short_name: 'Muster Wraps',
    description: 'Sales, stock, costing and accounts for Muster Wraps Limited',
    start_url: '/',
    display: 'standalone',
    background_color: '#0c0c0d',
    theme_color: '#0c0c0d',
    icons: [
      { src: '/icon-192.png', sizes: '192x192', type: 'image/png' },
      { src: '/icon-512.png', sizes: '512x512', type: 'image/png' },
    ],
  }
}
