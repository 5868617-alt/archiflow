// Settings → "הנתונים שלכם" → import clients or projects from an Excel / CSV file.
// The file is read in the browser; nothing is saved until the preview is confirmed.
import { useMemo, useRef, useState } from 'react';
import { LuFileUp, LuFileSpreadsheet, LuDownload, LuCheck } from 'react-icons/lu';
import { useStore } from '../data/store';
import { A, uid } from '../data/api';
import { IS_LIVE, todayISO, D } from '../data/dates';
import { Btn, Card, Callout, Field, Select, Segmented, DemoTag } from '../ui/core';
import { readSheet, toISODate, toNumber, type Sheet } from '../lib/sheet';
import { downloadBlob } from '../lib/export';
import type * as T from '../data/types';

type Kind = 'clients' | 'projects';
type FieldDef = { key: string; label: string; required?: boolean; words: string[] };
const FIELDS: Record<Kind, FieldDef[]> = {
  clients: [
    { key: 'name', label: 'שם הלקוח', required: true, words: ['שם לקוח', 'לקוח', 'שם', 'name', 'client'] },
    { key: 'type', label: 'פרטי / עסקי', words: ['סוג', 'type'] },
    { key: 'contact', label: 'איש/אשת קשר', words: ['איש קשר', 'אשת קשר', 'contact'] },
    { key: 'phone', label: 'טלפון', words: ['טלפון', 'נייד', 'phone', 'mobile'] },
    { key: 'email', label: 'מייל', words: ['מייל', 'אימייל', 'דוא"ל', 'דואל', 'email', 'mail'] },
    { key: 'city', label: 'עיר', words: ['עיר', 'יישוב', 'city'] },
    { key: 'address', label: 'כתובת', words: ['כתובת', 'רחוב', 'address'] },
    { key: 'source', label: 'מקור הפנייה', words: ['מקור', 'source'] },
    { key: 'notes', label: 'הערות', words: ['הערות', 'הערה', 'notes'] },
  ],
  projects: [
    { key: 'name', label: 'שם הפרויקט', required: true, words: ['שם פרויקט', 'פרויקט', 'project', 'שם'] },
    { key: 'client', label: 'לקוח', required: true, words: ['לקוח', 'שם לקוח', 'client'] },
    { key: 'city', label: 'עיר', required: true, words: ['עיר', 'יישוב', 'city'] },
    { key: 'address', label: 'כתובת', words: ['כתובת', 'address'] },
    { key: 'type', label: 'סוג פרויקט', words: ['סוג', 'type'] },
    { key: 'area', label: 'שטח (מ"ר)', words: ['שטח', 'מ"ר', 'מטר', 'area'] },
    { key: 'start', label: 'תאריך התחלה', words: ['התחלה', 'start'] },
    { key: 'due', label: 'תאריך יעד', words: ['יעד', 'סיום', 'מסירה', 'due', 'end'] },
    { key: 'budget', label: 'תקציב ביצוע (₪)', words: ['תקציב', 'budget'] },
    { key: 'fee', label: 'שכר טרחה (₪)', words: ['שכר טרחה', 'שכ"ט', 'fee'] },
    { key: 'description', label: 'תיאור', words: ['תיאור', 'הערות', 'description'] },
  ],
};
const TEMPLATE: Record<Kind, string[][]> = {
  clients: [['שם הלקוח', 'פרטי / עסקי', 'איש קשר', 'טלפון', 'מייל', 'עיר', 'כתובת', 'מקור', 'הערות'], ['משפחת לוי', 'פרטי', 'רונית לוי', '050-1234567', 'ronit@example.com', 'רעננה', 'האלה 12', 'המלצה', '']],
  projects: [['שם הפרויקט', 'לקוח', 'עיר', 'כתובת', 'סוג', 'שטח', 'תאריך התחלה', 'תאריך יעד', 'תקציב', 'שכר טרחה', 'תיאור'], ['שיפוץ דירה ברעננה', 'משפחת לוי', 'רעננה', 'האלה 12', 'דירת מגורים – שיפוץ מלא', '120', '01.02.2027', '30.09.2027', '450000', '55000', '']],
};

const norm = (s: string) => s.replace(/["'׳״\s_-]/g, '').toLowerCase();
function guess(headers: string[], kind: Kind): Record<string, number> {
  const m: Record<string, number> = {}; const used = new Set<number>();
  for (const f of FIELDS[kind]) {
    // exact match first, then "contains"
    let i = headers.findIndex((h, k) => !used.has(k) && f.words.some((w) => norm(h) === norm(w)));
    if (i < 0) i = headers.findIndex((h, k) => !used.has(k) && f.words.some((w) => norm(h).includes(norm(w))));
    if (i >= 0) { m[f.key] = i; used.add(i); }
  }
  return m;
}

export function ImportCard({ owner }: { owner: boolean }) {
  const { db, me, run, toast, nav } = useStore();
  const [kind, setKind] = useState<Kind>('clients');
  const [sheet, setSheet] = useState<Sheet | null>(null);
  const [fileName, setFileName] = useState('');
  const [map, setMap] = useState<Record<string, number>>({});
  const [err, setErr] = useState('');
  const [done, setDone] = useState<{ clients: number; projects: number } | null>(null);
  const input = useRef<HTMLInputElement>(null);
  const canWrite = owner || me.role === 'admin';

  const pick = async (f?: File) => {
    if (!f) return;
    setErr(''); setDone(null);
    try {
      const s = await readSheet(f);
      if (!s.rows.length) { setErr('לא מצאנו שורות בקובץ. בדקו שהשורה הראשונה היא כותרות העמודות ומתחתיה הנתונים.'); return; }
      if (s.rows.length > 2000) { setErr('אפשר לייבא עד 2,000 שורות בפעם אחת. חלקו את הקובץ לכמה קבצים.'); return; }
      setSheet(s); setFileName(f.name); setMap(guess(s.headers, kind));
    } catch (e: any) {
      setErr(e?.message === 'xls' ? 'קובץ xls ישן לא נתמך. באקסל: קובץ ← שמירה בשם ← "חוברת עבודה של Excel (‎.xlsx)" או CSV.' : 'לא הצלחנו לקרוא את הקובץ. נסו לשמור אותו מחדש כ-xlsx או כ-CSV.');
    }
  };
  const changeKind = (k: Kind) => { setKind(k); if (sheet) setMap(guess(sheet.headers, k)); setDone(null); };
  const reset = () => { setSheet(null); setFileName(''); setMap({}); setErr(''); if (input.current) input.current.value = ''; };

  // build the records and the problems per row
  const plan = useMemo(() => {
    if (!sheet) return null;
    const get = (r: string[], k: string) => (map[k] !== undefined && map[k] >= 0 ? r[map[k]] || '' : '').trim();
    const byName = new Map(db.clients.map((c) => [c.name.trim(), c]));
    const clients: T.Client[] = []; const projects: T.Project[] = []; const problems: string[] = []; let skipped = 0;
    const newClient = (name: string, r?: string[]): T.Client => ({
      id: uid('cl'), officeId: db.office.id, name, type: r && /עסק/.test(get(r, 'type')) ? 'עסקי' : 'פרטי', city: r ? get(r, 'city') : '', address: r ? get(r, 'address') : '',
      source: (r && get(r, 'source')) || 'ייבוא מקובץ', createdAt: todayISO, notes: r ? get(r, 'notes') : '',
      contacts: [{ id: uid('cc'), name: (r && get(r, 'contact')) || name, role: 'איש קשר ראשי', phone: r ? get(r, 'phone') : '', email: r ? get(r, 'email') : '', portal: 'ללא גישה' }],
    });
    const year = String(new Date().getFullYear()).slice(2);
    let seq = db.projects.length;
    sheet.rows.forEach((r, i) => {
      const line = i + 2;
      if (kind === 'clients') {
        const name = get(r, 'name');
        if (!name) { problems.push(`שורה ${line}: אין שם לקוח – השורה תדלג`); skipped++; return; }
        if (byName.has(name)) { problems.push(`שורה ${line}: "${name}" כבר קיים במשרד – השורה תדלג`); skipped++; return; }
        const email = get(r, 'email');
        if (email && !/^\S+@\S+\.\S+$/.test(email)) problems.push(`שורה ${line}: המייל "${email}" לא תקין – יישמר בלי מייל`);
        const c = newClient(name, r); if (email && !/^\S+@\S+\.\S+$/.test(email)) c.contacts[0].email = '';
        byName.set(name, c); clients.push(c);
      } else {
        const name = get(r, 'name'), cname = get(r, 'client'), city = get(r, 'city');
        if (!name || !cname || !city) { problems.push(`שורה ${line}: חסר ${!name ? 'שם פרויקט' : !cname ? 'לקוח' : 'עיר'} – השורה תדלג`); skipped++; return; }
        let cl = byName.get(cname);
        if (!cl) { cl = newClient(cname); cl.city = city; byName.set(cname, cl); clients.push(cl); }
        const start = toISODate(get(r, 'start')) || todayISO; let due = toISODate(get(r, 'due')) || D(240);
        if (due < start) { problems.push(`שורה ${line}: תאריך היעד לפני ההתחלה – נקבע 8 חודשים מההתחלה`); due = new Date(new Date(start).getTime() + 240 * 86400000).toISOString().slice(0, 10); }
        seq++;
        projects.push({
          id: uid('p'), officeId: db.office.id, clientId: cl.id, code: `IM-${year}-${String(seq).padStart(3, '0')}`, name, type: get(r, 'type') || 'דירת מגורים – שיפוץ מלא',
          address: get(r, 'address'), city, areaSqm: toNumber(get(r, 'area')), status: 'ליד חדש', leadId: me.id, startDate: start, dueDate: due, progress: 0, phase: 0,
          execBudget: toNumber(get(r, 'budget')), feeTotal: toNumber(get(r, 'fee')), feeType: 'סכום קבוע', description: get(r, 'description'), tags: ['יובא מקובץ'], milestones: [], cover: 'apartment', updatedAt: todayISO,
        });
      }
    });
    return { clients, projects, problems, skipped };
  }, [sheet, map, kind, db.clients, db.projects.length]); // eslint-disable-line

  const missing = FIELDS[kind].filter((f) => f.required && !(map[f.key] >= 0));
  const total = plan ? (kind === 'clients' ? plan.clients.length : plan.projects.length) : 0;
  const doImport = () => {
    if (!plan || !total) return;
    run(A.importData, plan.clients, plan.projects);
    setDone({ clients: plan.clients.length, projects: plan.projects.length });
    toast(kind === 'clients' ? `יובאו ${plan.clients.length} לקוחות` : `יובאו ${plan.projects.length} פרויקטים${plan.clients.length ? ` ו-${plan.clients.length} לקוחות חדשים` : ''}`);
    setSheet(null); setFileName(''); if (input.current) input.current.value = '';
  };
  const template = () => {
    const csv = '\uFEFF' + TEMPLATE[kind].map((r) => r.map((c) => (/[",\n]/.test(c) ? `"${c.replace(/"/g, '""')}"` : c)).join(',')).join('\r\n');
    downloadBlob(new Blob([csv], { type: 'text/csv;charset=utf-8' }), kind === 'clients' ? 'תבנית-לקוחות.csv' : 'תבנית-פרויקטים.csv');
  };

  return (
    <Card title="ייבוא מאקסל" icon={LuFileSpreadsheet} actions={IS_LIVE ? undefined : <DemoTag>נשמר רק בדפדפן</DemoTag>}>
      <div className="stack">
        <p className="soft" style={{ margin: 0 }}>יש לך רשימת לקוחות או פרויקטים באקסל? מעלים את הקובץ, בודקים איך העמודות הותאמו, ומאשרים. אפשר קובץ xlsx או CSV, עד 2,000 שורות.</p>
        {!canWrite ? <Callout kind="info">ייבוא זמין לבעלת המשרד ולמנהלי משרד.</Callout> : (
          <>
            <div className="row g12 wrap"><span className="small">מה מייבאים:</span><Segmented value={kind} onChange={(v: Kind) => changeKind(v)} options={[{ value: 'clients', label: 'לקוחות' }, { value: 'projects', label: 'פרויקטים' }]} /></div>
            {done ? <Callout kind="ok" icon={LuCheck} title="הייבוא הסתיים">
              {done.projects ? `${done.projects} פרויקטים נוספו בסטטוס "ליד חדש"${done.clients ? `, וגם ${done.clients} לקוחות חדשים` : ''}.` : `${done.clients} לקוחות נוספו.`}{' '}
              <button type="button" className="linkish" onClick={() => nav(done.projects ? '/projects' : '/clients')}>{done.projects ? 'לרשימת הפרויקטים' : 'לרשימת הלקוחות'}</button>
            </Callout> : null}
            {!sheet ? (
              <div className="row g12 wrap">
                <input ref={input} id="imp-file" type="file" accept=".xlsx,.csv,text/csv" className="sr-only" tabIndex={-1} aria-label="קובץ לייבוא (xlsx או CSV)" onChange={(e) => pick(e.target.files?.[0])} />
                <Btn kind="primary" icon={LuFileUp} onClick={() => input.current?.click()}>בחירת קובץ</Btn>
                <Btn kind="ghost" icon={LuDownload} onClick={template}>הורדת תבנית לדוגמה</Btn>
              </div>
            ) : null}
            {err ? <Callout kind="bad">{err}</Callout> : null}
            {sheet && plan ? (
              <div className="stack">
                <div className="row g8 wrap"><b>{fileName}</b><span className="soft small">{sheet.rows.length} שורות</span><span className="grow" /><Btn kind="ghost" onClick={reset}>קובץ אחר</Btn></div>
                <div>
                  <h3 className="imp-h">התאמת עמודות</h3>
                  <div className="imp-map">
                    {FIELDS[kind].map((f) => (
                      <Field key={f.key} label={f.label + (f.required ? ' *' : '')} htmlFor={'imp-' + f.key}>
                        <Select id={'imp-' + f.key} value={map[f.key] ?? -1} invalid={f.required && !(map[f.key] >= 0)}
                          onChange={(e: any) => setMap({ ...map, [f.key]: Number(e.target.value) })}
                          options={[{ value: -1, label: '— לא לייבא —' }, ...sheet.headers.map((h, i) => ({ value: i, label: h }))]} />
                      </Field>
                    ))}
                  </div>
                </div>
                {missing.length ? <Callout kind="warn">חסרה התאמה ל: {missing.map((f) => f.label).join(', ')}.</Callout> : (
                  <>
                    <h3 className="imp-h">תצוגה מקדימה</h3>
                    <div className="imp-preview" role="region" aria-label="תצוגה מקדימה של הייבוא" tabIndex={0}>
                      <table className="tbl">
                        <thead><tr>{FIELDS[kind].filter((f) => map[f.key] >= 0).map((f) => <th key={f.key} scope="col">{f.label}</th>)}</tr></thead>
                        <tbody>{sheet.rows.slice(0, 5).map((r, i) => <tr key={i}>{FIELDS[kind].filter((f) => map[f.key] >= 0).map((f) => <td key={f.key}>{r[map[f.key]]}</td>)}</tr>)}</tbody>
                      </table>
                    </div>
                    {plan.problems.length ? <Callout kind="warn" title={`${plan.problems.length} הערות`}><ul className="imp-problems">{plan.problems.slice(0, 8).map((p) => <li key={p}>{p}</li>)}{plan.problems.length > 8 ? <li>ועוד {plan.problems.length - 8}…</li> : null}</ul></Callout> : null}
                    <div className="row g12 wrap">
                      <Btn kind="primary" icon={LuCheck} disabled={!total} onClick={doImport}>{kind === 'clients' ? `ייבוא ${total} לקוחות` : `ייבוא ${total} פרויקטים`}</Btn>
                      {kind === 'projects' && plan.clients.length ? <span className="small soft">ייווצרו גם {plan.clients.length} לקוחות חדשים שלא היו במשרד.</span> : null}
                    </div>
                    {kind === 'projects' ? <span className="xs muted">פרויקטים מיובאים נפתחים בסטטוס "ליד חדש", ואת/ה אחראי/ת עליהם. אפשר לשנות את שניהם מתוך הפרויקט.</span> : null}
                  </>
                )}
              </div>
            ) : null}
          </>
        )}
      </div>
    </Card>
  );
}
