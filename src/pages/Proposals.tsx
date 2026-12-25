// Fee proposals: the office writes one (usually from the project's fee milestones), sends it,
// and the client signs it in the portal by typing their name – or asks for a change.
import { useState } from 'react';
import { LuSignature, LuPlus, LuSend, LuTrash2, LuPencil, LuPrinter, LuBan, LuCheck, LuMessageSquare } from 'react-icons/lu';
import { useStore } from '../data/store';
import { A, uid, byId, projectOf, clientOf, userName, VAT } from '../data/api';
import { IS_LIVE, todayISO, D } from '../data/dates';
import { DEFAULT_PROPOSAL_TERMS } from '../data/seed';
import type * as T from '../data/types';
import { Btn, Card, Badge, Empty, Modal, Field, Input, Textarea, Callout, IconBtn, Confirm, Check, DemoTag } from '../ui/core';
import { PrintModal, ProposalDoc } from './PrintDocs';
import { WhatsAppBtn, portalLink } from '../ui/WhatsApp';
import { date, ils } from '../lib/format';

export const PROPOSAL_STATUS: Record<T.ProposalStatus, { label: string; tone: string }> = {
  draft: { label: 'טיוטה', tone: '' }, sent: { label: 'נשלחה – ממתינה לחתימה', tone: 'warn' }, signed: { label: 'נחתמה', tone: 'ok' },
  declined: { label: 'הלקוח ביקש שינוי', tone: 'bad' }, cancelled: { label: 'בוטלה', tone: '' },
};
const withVat = (r: T.Proposal) => (r.vatIncluded ? r.total : r.total * (1 + VAT));

// ---------------------------------------------------------------- office: project tab
export function ProjectProposals({ projectId }: { projectId: string }) {
  const { db } = useStore();
  const list = db.proposals.filter((x) => x.projectId === projectId);
  const [edit, setEdit] = useState<T.Proposal | 'new' | null>(null);
  return (
    <div className="stack-lg">
      <div className="row between wrap g8">
        <p className="soft small" style={{ margin: 0, maxWidth: 640 }}>הצעת מחיר נשלחת ללקוח לפורטל, והוא חותם עליה שם בהקלדת השם המלא ואישור. אחרי השליחה אי אפשר לשנות אותה – אפשר לבטל ולשלוח הצעה מתוקנת.</p>
        <Btn kind="primary" icon={LuPlus} onClick={() => setEdit('new')}>הצעת מחיר חדשה</Btn>
      </div>
      {list.length ? list.map((r) => <ProposalCard key={r.id} r={r} onEdit={() => setEdit(r)} />)
        : <Card><Empty icon={LuSignature} title="אין עדיין הצעות מחיר בפרויקט" action={<Btn icon={LuPlus} onClick={() => setEdit('new')}>יצירת הצעה משלבי שכר הטרחה</Btn>}>ההצעה הראשונה נבנית אוטומטית מאבני הדרך של שכר הטרחה, ואפשר לערוך אותה לפני השליחה.</Empty></Card>}
      {edit ? <ProposalForm projectId={projectId} r={edit === 'new' ? null : edit} onClose={() => setEdit(null)} /> : null}
    </div>
  );
}

function ProposalCard({ r, onEdit }: { r: T.Proposal; onEdit: () => void }) {
  const { db, run, toast } = useStore();
  const [send, setSend] = useState(false); const [del, setDel] = useState(false); const [cancel, setCancel] = useState(false); const [print, setPrint] = useState(false);
  const p = projectOf(db, r.projectId)!; const cl = clientOf(db, p.clientId);
  const portal = cl?.contacts.filter((c) => c.portal === 'פעיל') || [];
  const st = PROPOSAL_STATUS[r.status];
  const expired = r.status === 'sent' && r.validUntil < todayISO;
  return (
    <Card title={r.title} icon={LuSignature} actions={<>
      <Badge tone={st.tone} dot>{st.label}</Badge>
      {r.status === 'draft' ? <><IconBtn icon={LuPencil} label="עריכת ההצעה" onClick={onEdit} /><IconBtn icon={LuTrash2} label="מחיקת הטיוטה" onClick={() => setDel(true)} /></> : null}
    </>}>
      <div className="stack">
        <div className="prop-sum">
          <div><span className="xs muted">סה״כ{r.vatIncluded ? ' כולל מע״מ' : ' לפני מע״מ'}</span><b className="num">{ils(r.total)}</b></div>
          <div><span className="xs muted">בתוקף עד</span><b>{date(r.validUntil)}</b></div>
          <div><span className="xs muted">{r.sentAt ? 'נשלחה' : 'נוצרה'}</span><b>{date(r.sentAt || r.createdAt)}</b></div>
        </div>
        <ul className="prop-items">{r.items.map((i, k) => <li key={k}><span>{i.name}{i.note ? <span className="xs muted"> · {i.note}</span> : null}</span><span className="num">{ils(i.amount)}</span></li>)}</ul>
        {r.status === 'signed' ? <Callout kind="ok" icon={LuCheck} title={`נחתמה על ידי ${r.signerName}`}>{date((r.signedAt || '').slice(0, 10))} בשעה {(r.signedAt || '').slice(11, 16)}, בפורטל הלקוחות.</Callout> : null}
        {r.status === 'declined' ? <Callout kind="warn" icon={LuMessageSquare} title="הלקוח ביקש שינוי">"{r.clientComment}" – אפשר לבטל את ההצעה ולשלוח גרסה מתוקנת.</Callout> : null}
        {expired ? <Callout kind="warn">תוקף ההצעה עבר, והלקוח כבר לא יכול לחתום עליה. אפשר לבטל ולשלוח הצעה חדשה.</Callout> : null}
        <div className="row g8 wrap">
          {r.status === 'draft' ? <Btn kind="primary" icon={LuSend} onClick={() => setSend(true)} disabled={!r.items.length || r.total <= 0}>שליחה ללקוח לחתימה</Btn> : null}
          {r.status === 'sent' && portal[0] ? <WhatsAppBtn size="" phone={portal[0].phone} label="תזכורת בוואטסאפ" text={`שלום ${portal[0].name}, הצעת המחיר "${r.title}" מחכה לחתימתך בפורטל של ${db.office.name}: ${portalLink('/proposals')}`} /> : null}
          <Btn icon={LuPrinter} onClick={() => setPrint(true)}>הדפסה / PDF</Btn>
          {r.status === 'sent' || r.status === 'declined' ? <Btn kind="ghost" icon={LuBan} onClick={() => setCancel(true)}>ביטול ההצעה</Btn> : null}
          <span className="xs muted">נכתבה על ידי {userName(db, r.createdBy)}</span>
        </div>
      </div>
      {send ? (
        <Confirm title="שליחת הצעת המחיר" confirmLabel="שליחה" onClose={() => setSend(false)} onConfirm={() => { run(A.sendProposal, r.id); toast(portal.length ? 'ההצעה נשלחה ללקוח' : 'ההצעה סומנה כנשלחה'); setSend(false); }}>
          <div className="stack small">
            <span>{cl?.name} יראו את ההצעה בפורטל ויוכלו לחתום עליה או לבקש שינוי. אחרי השליחה אי אפשר לערוך אותה.</span>
            {portal.length ? <span>{IS_LIVE ? 'תישלח התראה בפורטל, ומייל ייכנס לתור השליחה.' : 'בהדגמה נרשמת התראה ומייל מדומה – שום מייל לא נשלח.'}</span> : <Callout kind="assume">ללקוח אין עדיין גישה פעילה לפורטל, ולכן הוא לא יראה את ההצעה עד שיוזמן.</Callout>}
          </div>
        </Confirm>
      ) : null}
      {del ? <Confirm title="מחיקת הטיוטה" danger confirmLabel="מחיקה" onClose={() => setDel(false)} onConfirm={() => { run(A.deleteProposal, r.id); toast('הטיוטה נמחקה'); }}>הטיוטה "{r.title}" תימחק.</Confirm> : null}
      {cancel ? <Confirm title="ביטול הצעת המחיר" confirmLabel="ביטול ההצעה" onClose={() => setCancel(false)} onConfirm={() => { run(A.cancelProposal, r.id); toast('ההצעה בוטלה ולא תופיע יותר בפורטל'); setCancel(false); }}>ההצעה תוסר מהפורטל של הלקוח ולא ניתן יהיה לחתום עליה. אפשר ליצור הצעה חדשה במקומה.</Confirm> : null}
      {print ? <PrintModal title="הצעת מחיר" onClose={() => setPrint(false)}><ProposalDoc r={r} /></PrintModal> : null}
    </Card>
  );
}

function fromFees(db: any, projectId: string): T.ProposalItem[] {
  const fees = (db.feeMilestones as T.FeeMilestone[]).filter((f) => f.projectId === projectId && f.amount > 0);
  if (fees.length) return fees.map((f) => ({ name: f.title, amount: f.amount }));
  const p = projectOf(db, projectId);
  return [{ name: 'תכנון ועיצוב', amount: p?.feeTotal || 0 }];
}

function ProposalForm({ projectId, r, onClose }: { projectId: string; r: T.Proposal | null; onClose: () => void }) {
  const { db, me, run, toast } = useStore();
  const isNew = !r;
  const p = projectOf(db, projectId)!;
  const [f, setF] = useState<T.Proposal>(() => r ? structuredClone(r) : {
    id: uid('pr'), projectId, title: `הצעת שכר טרחה – ${p.name}`, intro: '', items: fromFees(db, projectId), total: 0, vatIncluded: false,
    terms: DEFAULT_PROPOSAL_TERMS, validUntil: D(30), status: 'draft', createdBy: me.id, createdAt: todayISO,
  });
  const [err, setErr] = useState<Record<string, string>>({});
  const set = (k: keyof T.Proposal, v: any) => setF((x) => ({ ...x, [k]: v }));
  const setItem = (i: number, k: keyof T.ProposalItem, v: any) => setF((x) => { const c = structuredClone(x); (c.items[i] as any)[k] = v; return c; });
  const total = f.items.reduce((n, i) => n + (Number(i.amount) || 0), 0);
  const save = () => {
    const e: Record<string, string> = {};
    if (!f.title.trim()) e.title = 'יש להזין כותרת';
    if (!f.items.length) e.items = 'יש להוסיף לפחות שורה אחת';
    f.items.forEach((i, k) => { if (!i.name.trim()) e['n' + k] = 'שם חובה'; if (!(Number(i.amount) >= 0)) e['a' + k] = 'סכום לא תקין'; });
    if (f.validUntil < todayISO) e.validUntil = 'התאריך כבר עבר';
    setErr(e); if (Object.keys(e).length) return;
    run(A.saveProposal, { ...f, title: f.title.trim(), items: f.items.map((i) => ({ name: i.name.trim(), amount: Number(i.amount) || 0, ...(i.note?.trim() ? { note: i.note.trim() } : {}) })) }, isNew);
    toast(isNew ? 'הטיוטה נשמרה' : 'השינויים נשמרו'); onClose();
  };
  return (
    <Modal title={isNew ? 'הצעת מחיר חדשה' : 'עריכת הצעת מחיר'} size="wide" onClose={onClose} foot={<><Btn kind="primary" onClick={save}>שמירת טיוטה</Btn><Btn kind="ghost" onClick={onClose}>ביטול</Btn></>}>
      <div className="stack">
        <Field label="כותרת" htmlFor="pr-t" error={err.title}><Input id="pr-t" value={f.title} onChange={(e: any) => set('title', e.target.value)} invalid={!!err.title} /></Field>
        <Field label="פתיח ללקוח (לא חובה)" htmlFor="pr-i"><Textarea id="pr-i" rows={3} value={f.intro} onChange={(e: any) => set('intro', e.target.value)} /></Field>
        <fieldset className="prop-edit">
          <legend>שלבים ושירותים</legend>
          {f.items.map((i, k) => (
            <div key={k} className="prop-row">
              <Field label="שם" htmlFor={'pr-n' + k} error={err['n' + k]}><Input id={'pr-n' + k} value={i.name} onChange={(e: any) => setItem(k, 'name', e.target.value)} invalid={!!err['n' + k]} /></Field>
              <Field label="סכום (₪)" htmlFor={'pr-a' + k} error={err['a' + k]}><Input id={'pr-a' + k} type="number" min={0} inputMode="numeric" value={i.amount} onChange={(e: any) => setItem(k, 'amount', e.target.value)} /></Field>
              <Field label="הערה" htmlFor={'pr-x' + k}><Input id={'pr-x' + k} value={i.note || ''} onChange={(e: any) => setItem(k, 'note', e.target.value)} /></Field>
              <IconBtn icon={LuTrash2} label={`הסרת השורה ${i.name || k + 1}`} onClick={() => setF((x) => ({ ...x, items: x.items.filter((_, j) => j !== k) }))} />
            </div>
          ))}
          {err.items ? <span className="xs bad-t">{err.items}</span> : null}
          <div className="row g12 wrap"><Btn size="sm" icon={LuPlus} onClick={() => setF((x) => ({ ...x, items: [...x.items, { name: '', amount: 0 }] }))}>שורה</Btn><span className="grow" /><b>סה״כ {ils(total)}{f.vatIncluded ? ' כולל מע״מ' : ` + מע״מ = ${ils(total * (1 + VAT))}`}</b></div>
        </fieldset>
        <Check id="pr-vat" checked={f.vatIncluded} onChange={(v: boolean) => set('vatIncluded', v)} label="הסכומים כבר כוללים מע״מ" />
        <div className="form-grid">
          <Field label="בתוקף עד" htmlFor="pr-v" error={err.validUntil}><Input id="pr-v" type="date" value={f.validUntil} onChange={(e: any) => set('validUntil', e.target.value)} invalid={!!err.validUntil} /></Field>
        </div>
        <Field label="תנאים" htmlFor="pr-c"><Textarea id="pr-c" rows={4} value={f.terms} onChange={(e: any) => set('terms', e.target.value)} /></Field>
      </div>
    </Modal>
  );
}

// ---------------------------------------------------------------- client portal
export function PortalProposals({ project }: { project: T.Project }) {
  const { db } = useStore();
  const list = db.proposals.filter((x) => x.projectId === project.id && ['sent', 'signed', 'declined'].includes(x.status));
  return (
    <div className="stack-lg">
      <div><h1 className="display" style={{ fontSize: 'var(--fs-2xl)' }}>הצעות מחיר</h1><p className="soft">הצעות שהמשרד שלח לך. אפשר לחתום כאן או לבקש שינוי.</p></div>
      {list.length ? list.map((r) => <PortalProposal key={r.id} r={r} />) : <Card><Empty icon={LuSignature} title="אין הצעות מחיר כרגע">כשהמשרד ישלח הצעת מחיר, היא תופיע כאן ותוכלו לחתום עליה.</Empty></Card>}
    </div>
  );
}

function PortalProposal({ r }: { r: T.Proposal }) {
  const { db, me, run, toast } = useStore();
  const [name, setName] = useState(''); const [agree, setAgree] = useState(false); const [err, setErr] = useState('');
  const [ask, setAsk] = useState(false); const [comment, setComment] = useState(''); const [print, setPrint] = useState(false);
  const st = PROPOSAL_STATUS[r.status];
  const expired = r.validUntil < todayISO;
  const canSign = r.status === 'sent' && !expired;
  const sign = () => {
    if (name.trim().length < 2) { setErr('יש להקליד את השם המלא'); return; }
    if (!agree) { setErr('יש לסמן שקראת ואת/ה מאשר/ת את ההצעה'); return; }
    setErr(''); run(A.signProposal, r.id, name.trim()); toast('ההצעה נחתמה. המשרד קיבל הודעה.');
  };
  const vat = r.vatIncluded ? 0 : r.total * VAT;
  return (
    <Card title={r.title} icon={LuSignature} actions={<Badge tone={st.tone} dot>{r.status === 'sent' ? 'מחכה לחתימתך' : st.label}</Badge>}>
      <div className="stack">
        {r.intro ? <p className="pre-wrap" style={{ margin: 0 }}>{r.intro}</p> : null}
        <table className="tbl prop-tbl">
          <thead><tr><th scope="col">שלב / שירות</th><th scope="col" className="num">סכום</th></tr></thead>
          <tbody>{r.items.map((i, k) => <tr key={k}><td>{i.name}{i.note ? <div className="xs muted">{i.note}</div> : null}</td><td className="num">{ils(i.amount)}</td></tr>)}</tbody>
          <tfoot>
            {r.vatIncluded ? null : <tr><td>מע״מ {Math.round(VAT * 100)}%</td><td className="num">{ils(vat)}</td></tr>}
            <tr className="prop-total"><td>סה״כ{r.vatIncluded ? ' (כולל מע״מ)' : ''}</td><td className="num">{ils(withVat(r))}</td></tr>
          </tfoot>
        </table>
        {r.terms ? <details className="prop-terms"><summary>תנאים</summary><p className="pre-wrap small">{r.terms}</p></details> : null}
        <span className="small soft">בתוקף עד {date(r.validUntil)}</span>
        {r.status === 'signed' ? <Callout kind="ok" icon={LuCheck} title="חתמת על ההצעה">{r.signerName} · {date((r.signedAt || '').slice(0, 10))} בשעה {(r.signedAt || '').slice(11, 16)}</Callout> : null}
        {r.status === 'declined' ? <Callout kind="info" title="ביקשת שינוי">"{r.clientComment}" – המשרד יעדכן את ההצעה.</Callout> : null}
        {r.status === 'sent' && expired ? <Callout kind="warn">תוקף ההצעה עבר. אפשר לכתוב למשרד ולבקש הצעה מעודכנת.</Callout> : null}
        {canSign ? (
          <div className="prop-sign">
            <h2 className="prop-sign-h">חתימה</h2>
            <Field label="השם המלא שלך" htmlFor={'sg-' + r.id} hint={`כך תיחתם ההצעה בשם ${me.name}`}><Input id={'sg-' + r.id} value={name} autoComplete="name" onChange={(e: any) => setName(e.target.value)} invalid={!!err && name.trim().length < 2} /></Field>
            <Check id={'sga-' + r.id} checked={agree} onChange={setAgree} label={`קראתי את ההצעה ואני מאשר/ת אותה, כולל התנאים, בסך ${ils(withVat(r))}`} />
            {err ? <Callout kind="bad">{err}</Callout> : null}
            <div className="row g8 wrap"><Btn kind="primary" icon={LuSignature} onClick={sign}>חתימה על ההצעה</Btn><Btn kind="ghost" icon={LuMessageSquare} onClick={() => setAsk(true)}>בקשת שינוי</Btn></div>
            <span className="xs muted">{IS_LIVE ? 'החתימה נשמרת עם השם, החשבון שלך, התאריך והשעה, וטביעה דיגיטלית של נוסח ההצעה – כך שאפשר להוכיח בדיוק על מה נחתם.' : 'בהדגמה החתימה נשמרת רק בדפדפן הזה.'}</span>
          </div>
        ) : null}
        <div><Btn size="sm" icon={LuPrinter} onClick={() => setPrint(true)}>הדפסה / PDF</Btn></div>
      </div>
      {ask ? (
        <Modal title="בקשת שינוי בהצעה" size="narrow" onClose={() => setAsk(false)} foot={<><Btn kind="primary" disabled={!comment.trim()} onClick={() => { run(A.declineProposal, r.id, comment.trim()); toast('הבקשה נשלחה למשרד'); setAsk(false); }}>שליחה למשרד</Btn><Btn kind="ghost" onClick={() => setAsk(false)}>ביטול</Btn></>}>
          <Field label="מה תרצו לשנות?" htmlFor={'dc-' + r.id}><Textarea id={'dc-' + r.id} rows={4} value={comment} onChange={(e: any) => setComment(e.target.value)} /></Field>
        </Modal>
      ) : null}
      {print ? <PrintModal title="הצעת מחיר" onClose={() => setPrint(false)}><ProposalDoc r={r} /></PrintModal> : null}
    </Card>
  );
}
