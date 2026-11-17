import { POWERED_BY, SUPPORT } from '@/lib/brand'

/** "Powered by Business Labs Software and Technology" with tap-to-call and WhatsApp links. */
export default function PoweredBy({ dark }: { dark?: boolean }) {
  const muted = dark ? 'text-neutral-400' : 'text-neutral-500'
  const link = dark ? 'text-brand' : 'text-brand-dark'
  return (
    <div className={`no-print text-center text-xs leading-relaxed ${muted}`}>
      <p>{POWERED_BY}</p>
      <p>
        For support{' '}
        <a href={SUPPORT.whatsapp} target="_blank" rel="noopener noreferrer" className={`font-semibold underline ${link}`}>WhatsApp</a>
        {' / '}
        <a href={SUPPORT.tel} className={`font-semibold underline ${link}`}>call</a>{' '}
        <span className="tabular whitespace-nowrap">{SUPPORT.phone}</span>
      </p>
    </div>
  )
}
