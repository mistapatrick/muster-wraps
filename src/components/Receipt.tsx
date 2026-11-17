'use client'

import { POWERED_BY, SUPPORT_LINE } from '@/lib/brand'
import { dateTime, naira, receiptNo } from '@/lib/format'
import type { SaleReceipt, Settings } from '@/lib/types'

const METHOD = { cash: 'Cash', transfer: 'Bank transfer', pos: 'POS' } as const

/** A receipt sized for 80mm thermal paper (72mm printable width). Black on white only. */
export default function Receipt({ sale, settings }: { sale: SaleReceipt; settings: Pick<Settings, 'business_name' | 'address' | 'phone' | 'receipt_footer'> }) {
  const line = { borderTop: '1px dashed #000', margin: '6px 0' }
  return (
    <div style={{ width: '72mm', margin: '0 auto', padding: '3mm 2mm', fontFamily: 'ui-monospace, Menlo, Consolas, monospace', fontSize: '12px', lineHeight: 1.35, color: '#000', background: '#fff' }}>
      <div style={{ textAlign: 'center' }}>
        <div style={{ fontSize: '17px', fontWeight: 800, letterSpacing: '0.5px' }}>{settings.business_name.toUpperCase()}</div>
        {settings.address ? <div>{settings.address}</div> : null}
        {settings.phone ? <div>Tel: {settings.phone}</div> : null}
      </div>
      <div style={line} />
      <div style={{ display: 'flex', justifyContent: 'space-between' }}><span>Receipt</span><span>{receiptNo(sale.receipt_no)}</span></div>
      <div style={{ display: 'flex', justifyContent: 'space-between' }}><span>Date</span><span>{dateTime(sale.created_at)}</span></div>
      {sale.cashier ? <div style={{ display: 'flex', justifyContent: 'space-between' }}><span>Cashier</span><span>{sale.cashier}</span></div> : null}
      <div style={line} />
      {sale.lines.map((l, i) => (
        <div key={i} style={{ marginBottom: '3px' }}>
          <div style={{ fontWeight: 700 }}>{l.name}</div>
          <div style={{ display: 'flex', justifyContent: 'space-between' }}>
            <span>{l.quantity} x {naira(l.unit_price)}</span><span>{naira(l.line_total)}</span>
          </div>
        </div>
      ))}
      <div style={line} />
      <div style={{ display: 'flex', justifyContent: 'space-between', fontSize: '16px', fontWeight: 800 }}><span>TOTAL</span><span>{naira(sale.total)}</span></div>
      <div style={{ display: 'flex', justifyContent: 'space-between' }}><span>Paid by</span><span>{METHOD[sale.payment_method]}</span></div>
      {sale.payment_method === 'cash' ? (
        <>
          <div style={{ display: 'flex', justifyContent: 'space-between' }}><span>Cash received</span><span>{naira(sale.amount_tendered)}</span></div>
          <div style={{ display: 'flex', justifyContent: 'space-between' }}><span>Change</span><span>{naira(sale.change_due)}</span></div>
        </>
      ) : null}
      {sale.status === 'void' ? <div style={{ textAlign: 'center', fontWeight: 800, marginTop: '6px' }}>*** VOID ***</div> : null}
      <div style={line} />
      <div style={{ textAlign: 'center' }}>{settings.receipt_footer}</div>
      <div style={{ textAlign: 'center', fontSize: '10px', marginTop: '6px', lineHeight: 1.3 }}>
        <div>{POWERED_BY}</div>
        <div>{SUPPORT_LINE}</div>
      </div>
      <div style={{ height: '8mm' }} />
    </div>
  )
}

/** Plain-text version for sharing on WhatsApp. */
export function receiptText(sale: SaleReceipt, s: Pick<Settings, 'business_name' | 'receipt_footer'>) {
  return [
    s.business_name,
    `Receipt ${receiptNo(sale.receipt_no)} · ${dateTime(sale.created_at)}`,
    '',
    ...sale.lines.map((l) => `${l.quantity} x ${l.name}  ${naira(l.line_total)}`),
    '',
    `TOTAL ${naira(sale.total)} (${METHOD[sale.payment_method]})`,
    s.receipt_footer,
    '',
    POWERED_BY,
    SUPPORT_LINE,
  ].join('\n')
}
