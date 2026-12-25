// "Send on WhatsApp": opens WhatsApp (app or web) with a ready Hebrew message and a link to the portal.
// Nothing is sent automatically – the person sending presses send in WhatsApp themselves.
import { LuMessageCircle } from 'react-icons/lu';
import { cx } from './core';

/** Israeli numbers: 050-1234567 → 972501234567. Returns '' when the number cannot be used. */
export function waNumber(phone?: string): string {
  let d = (phone || '').replace(/\D/g, '');
  if (d.startsWith('00')) d = d.slice(2);
  if (d.startsWith('0')) d = '972' + d.slice(1);
  return d.length >= 11 && d.length <= 15 ? d : '';
}
/** a link into this site's client portal, from wherever the site is served */
export const portalLink = (sub = '') => `${location.href.split('#')[0]}#/portal${sub}`;

export function WhatsAppBtn({ phone, text, label = 'שליחה בוואטסאפ', size = 'sm', className }: { phone?: string; text: string; label?: string; size?: string; className?: string }) {
  const n = waNumber(phone);
  if (!n) return <button type="button" className={cx('btn', size, className)} disabled title="אין מספר טלפון תקין לאיש הקשר"><LuMessageCircle aria-hidden />{label}</button>;
  return (
    <a className={cx('btn', size, className)} href={`https://wa.me/${n}?text=${encodeURIComponent(text)}`} target="_blank" rel="noopener noreferrer" aria-label={`${label} (נפתח בחלון חדש)`}>
      <LuMessageCircle aria-hidden />{label}
    </a>
  );
}
