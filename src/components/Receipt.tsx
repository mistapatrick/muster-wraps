'use client'

import { POWERED_BY, SUPPORT_LINE } from '@/lib/brand'
import { dateTime, naira, receiptNo } from '@/lib/format'
import type { SaleReceipt, Settings } from '@/lib/types'

const METHOD = { cash: 'Cash', transfer: 'Bank transfer', pos: 'POS', credit: 'Credit (to pay later)' } as const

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
      {sale.lines.map((l, i) => Number(l.unit_price) === 0 && Number(l.line_total) === 0 && l.name.startsWith(' ') ? (
        // A soup served with the swallow above it: no charge.
        <div key={i} style={{ marginTop: '-2px', marginBottom: '3px' }}>{l.name}</div>
      ) : (
        <div key={i} style={{ marginBottom: '3px' }}>
          <div style={{ fontWeight: 700 }}>{l.name}</div>
          <div style={{ display: 'flex', justifyContent: 'space-between' }}>
            <span>{l.quantity} x {naira(l.unit_price)}</span><span>{naira(Number(l.line_total) + Number(l.discount ?? 0))}</span>
          </div>
          {Number(l.discount ?? 0) > 0 ? (
            <div style={{ display: 'flex', justifyContent: 'space-between' }}><span>  Less</span><span>-{naira(l.discount)}</span></div>
          ) : null}
        </div>
      ))}
      {Number(sale.discount ?? 0) > 0 || sale.staff ? (
        <div style={{ marginTop: '4px' }}>
          {sale.staff ? <div>{sale.staff_meal ? 'Free staff meal' : 'Staff sale'}: {sale.staff}</div> : null}
          {Number(sale.discount ?? 0) > 0 && !sale.staff_meal ? <div>Discount {naira(sale.discount)}{sale.discount_reason && !sale.discount_reason.startsWith('Staff:') ? ` (${sale.discount_reason})` : ''}</div> : null}
        </div>
      ) : null}
      <div style={line} />
      <div style={{ display: 'flex', justifyContent: 'space-between', fontSize: '16px', fontWeight: 800 }}><span>TOTAL</span><span>{naira(sale.total)}</span></div>
      <div style={{ display: 'flex', justifyContent: 'space-between' }}><span>Paid by</span><span>{METHOD[sale.payment_method]}</span></div>
      {sale.payment_method === 'cash' ? (
        <>
          <div style={{ display: 'flex', justifyContent: 'space-between' }}><span>Cash received</span><span>{naira(sale.amount_tendered)}</span></div>
          <div style={{ display: 'flex', justifyContent: 'space-between' }}><span>Change</span><span>{naira(sale.change_due)}</span></div>
        </>
      ) : null}
      {sale.payment_method === 'credit' ? (
        <>
          {sale.debtor ? <div style={{ display: 'flex', justifyContent: 'space-between' }}><span>Customer</span><span>{sale.debtor}</span></div> : null}
          {sale.debtor_balance != null ? <div style={{ display: 'flex', justifyContent: 'space-between', fontWeight: 700 }}><span>Now owes</span><span>{naira(sale.debtor_balance)}</span></div> : null}
          <div style={{ marginTop: '14px' }}>Customer signature</div>
          <div style={{ borderBottom: '1px solid #000', height: '18px' }} />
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
    ...sale.lines.map((l) => (Number(l.unit_price) === 0 && l.name.startsWith(' ') ? l.name : `${l.quantity} x ${l.name}  ${naira(l.line_total)}`)),
    ...(Number(sale.discount ?? 0) > 0 ? [`Discount ${naira(sale.discount)}`] : []),
    '',
    `TOTAL ${naira(sale.total)} (${METHOD[sale.payment_method]})`,
    ...(sale.payment_method === 'credit' && sale.debtor ? [`Customer: ${sale.debtor}`, ...(sale.debtor_balance != null ? [`Now owes: ${naira(sale.debtor_balance)}`] : [])] : []),
    s.receipt_footer,
    '',
    POWERED_BY,
    SUPPORT_LINE,
  ].join('\n')
}
