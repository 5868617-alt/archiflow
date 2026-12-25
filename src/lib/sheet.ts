// Reads the first sheet of an Excel file (.xlsx) or a CSV file into rows of text, in the browser.
// No library: an .xlsx is a ZIP of XML files, and the browser can inflate ZIP entries itself.

export type Sheet = { headers: string[]; rows: string[][] };

export async function readSheet(file: File): Promise<Sheet> {
  const name = file.name.toLowerCase();
  if (name.endsWith('.xlsx')) return tidy(await readXlsx(await file.arrayBuffer()));
  if (name.endsWith('.xls')) throw new Error('xls');
  return tidy(parseCsv(await file.text()));
}

function tidy(all: string[][]): Sheet {
  const rows = all.map((r) => r.map((c) => (c ?? '').toString().trim())).filter((r) => r.some((c) => c));
  const headers = rows.shift() || [];
  const w = Math.max(headers.length, ...rows.map((r) => r.length));
  return { headers: Array.from({ length: w }, (_, i) => headers[i] || `עמודה ${i + 1}`), rows: rows.map((r) => Array.from({ length: w }, (_, i) => r[i] || '')) };
}

/** CSV with quotes; the delimiter (comma, semicolon or tab) is taken from the first line. */
export function parseCsv(text: string): string[][] {
  text = text.replace(/^\uFEFF/, '');
  const first = text.split(/\r?\n/, 1)[0] || '';
  const d = [',', ';', '\t'].sort((a, b) => first.split(b).length - first.split(a).length)[0];
  const out: string[][] = []; let row: string[] = []; let cell = ''; let q = false;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (q) {
      if (ch === '"') { if (text[i + 1] === '"') { cell += '"'; i++; } else q = false; } else cell += ch;
    } else if (ch === '"') q = true;
    else if (ch === d) { row.push(cell); cell = ''; }
    else if (ch === '\n' || ch === '\r') { if (ch === '\r' && text[i + 1] === '\n') i++; row.push(cell); out.push(row); row = []; cell = ''; }
    else cell += ch;
  }
  if (cell || row.length) { row.push(cell); out.push(row); }
  return out;
}

// ---------------------------------------------------------------- xlsx
async function unzip(buf: ArrayBuffer): Promise<Map<string, Uint8Array | (() => Promise<Uint8Array>)>> {
  const v = new DataView(buf); const u8 = new Uint8Array(buf);
  let eocd = -1;
  for (let i = buf.byteLength - 22; i >= Math.max(0, buf.byteLength - 66000); i--) if (v.getUint32(i, true) === 0x06054b50) { eocd = i; break; }
  if (eocd < 0) throw new Error('zip');
  const count = v.getUint16(eocd + 10, true); let p = v.getUint32(eocd + 16, true);
  const files = new Map<string, any>();
  const dec = new TextDecoder();
  for (let n = 0; n < count; n++) {
    const method = v.getUint16(p + 10, true), csize = v.getUint32(p + 20, true), nlen = v.getUint16(p + 28, true), xlen = v.getUint16(p + 30, true), clen = v.getUint16(p + 32, true), off = v.getUint32(p + 42, true);
    const fname = dec.decode(u8.subarray(p + 46, p + 46 + nlen));
    const start = off + 30 + v.getUint16(off + 26, true) + v.getUint16(off + 28, true);
    const data = u8.subarray(start, start + csize);
    files.set(fname, method === 0 ? data : () => inflate(data));
    p += 46 + nlen + xlen + clen;
  }
  return files;
}
async function inflate(data: Uint8Array): Promise<Uint8Array> {
  const s = new Blob([data as BlobPart]).stream().pipeThrough(new DecompressionStream('deflate-raw'));
  return new Uint8Array(await new Response(s).arrayBuffer());
}
async function text(files: Map<string, any>, name: string): Promise<string | null> {
  const f = files.get(name); if (!f) return null;
  return new TextDecoder().decode(typeof f === 'function' ? await f() : f);
}
const colIndex = (ref: string) => { let n = 0; for (const ch of ref.replace(/\d+/g, '')) n = n * 26 + ch.charCodeAt(0) - 64; return n - 1; };
const textOf = (el: Element) => Array.from(el.getElementsByTagName('t')).map((t) => t.textContent || '').join('');

async function readXlsx(buf: ArrayBuffer): Promise<string[][]> {
  const files = await unzip(buf);
  const xml = (s: string) => new DOMParser().parseFromString(s, 'application/xml');
  const ss = await text(files, 'xl/sharedStrings.xml');
  const shared = ss ? Array.from(xml(ss).getElementsByTagName('si')).map(textOf) : [];
  // first sheet in workbook order
  let sheetPath = 'xl/worksheets/sheet1.xml';
  const wb = await text(files, 'xl/workbook.xml'), rels = await text(files, 'xl/_rels/workbook.xml.rels');
  if (wb && rels) {
    const first = xml(wb).getElementsByTagName('sheet')[0];
    const rid = first?.getAttribute('r:id') || first?.getAttributeNS('http://schemas.openxmlformats.org/officeDocument/2006/relationships', 'id');
    const rel = Array.from(xml(rels).getElementsByTagName('Relationship')).find((r) => r.getAttribute('Id') === rid);
    const t = rel?.getAttribute('Target');
    if (t) sheetPath = t.startsWith('/') ? t.slice(1) : 'xl/' + t.replace(/^\.\//, '');
  }
  const sheet = await text(files, sheetPath);
  if (!sheet) throw new Error('sheet');
  const out: string[][] = [];
  for (const r of Array.from(xml(sheet).getElementsByTagName('row'))) {
    const row: string[] = [];
    for (const c of Array.from(r.getElementsByTagName('c'))) {
      const i = colIndex(c.getAttribute('r') || 'A'); const t = c.getAttribute('t');
      const vv = c.getElementsByTagName('v')[0]?.textContent || '';
      row[i] = t === 's' ? shared[Number(vv)] || '' : t === 'inlineStr' ? textOf(c) : vv;
    }
    out[Number(r.getAttribute('r') || out.length + 1) - 1] = row;
  }
  return Array.from(out, (r) => r || []);
}

/** Excel stores dates as day numbers; accept those, ISO and Israeli DD.MM.YYYY / DD/MM/YYYY. */
export function toISODate(s: string): string {
  s = (s || '').trim(); if (!s) return '';
  if (/^\d{4,5}(\.\d+)?$/.test(s)) { const d = new Date(Date.UTC(1899, 11, 30) + Math.floor(Number(s)) * 86400000); return d.toISOString().slice(0, 10); }
  let m = s.match(/^(\d{4})-(\d{1,2})-(\d{1,2})/); if (m) return `${m[1]}-${m[2].padStart(2, '0')}-${m[3].padStart(2, '0')}`;
  m = s.match(/^(\d{1,2})[./-](\d{1,2})[./-](\d{2,4})$/); if (m) { const y = m[3].length === 2 ? '20' + m[3] : m[3]; return `${y}-${m[2].padStart(2, '0')}-${m[1].padStart(2, '0')}`; }
  return '';
}
export const toNumber = (s: string) => { const n = Number((s || '').replace(/[^\d.-]/g, '')); return Number.isFinite(n) ? n : 0; };
