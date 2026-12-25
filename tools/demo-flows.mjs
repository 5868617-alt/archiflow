import fs from 'fs';
import { createRequire } from 'module';
const require = createRequire(import.meta.url);
const { chromium } = (() => { try { return require('playwright'); } catch { return require((process.env.NODE_GLOBAL || '/home/claude/.npm-global/lib/node_modules') + '/playwright'); } })();
const browser = await chromium.launch();
const page = await browser.newPage({ viewport: { width: 1366, height: 900 } });
// the first-visit demo tour is tested on its own (demo-flows); elsewhere it would sit over the page
await page.addInitScript(() => { try { if (!sessionStorage.getItem('af-tour-test')) localStorage.setItem('archiflow.demo.tour', JSON.stringify({ staff: true, client: true })); } catch { /* ignore */ } });
const errors = [];
page.on('pageerror', (e) => errors.push(e.message));
page.on('console', (m) => { if (m.type() === 'error' && !m.text().includes('ERR_TUNNEL')) errors.push(m.text()); });
const url = new URL('../dist/test.html', import.meta.url).href;
await page.goto(url);
await page.evaluate(() => localStorage.clear());
await page.reload();
const log = (ok, msg) => console.log((ok ? '✓ ' : '✗ ') + msg);
const getDb = () => page.evaluate(() => JSON.parse(localStorage.getItem('archiflow.demo.v3')));
const go = async (path, user) => { await page.evaluate(([p, u]) => { const v = JSON.parse(localStorage.getItem('archiflow.demo.v3')); v.path = p; if (u) v.userId = u; localStorage.setItem('archiflow.demo.v3', JSON.stringify(v)); }, [path, user]); await page.reload(); await page.waitForTimeout(250); };

// 1 login: the demo opens on the welcome screen; the sample login form is one click away
await page.waitForSelector('text=ברוכים הבאים להדגמה');
await page.click('button:has-text("לראות את מסך ההתחברות")');
await page.waitForSelector('text=כניסה לחשבון');
await page.click('button[type=submit]');
await page.waitForSelector('h1:has-text(", יואב")', { timeout: 3000 }).then(() => log(true, 'login as Yoav')).catch(() => log(false, 'login'));

// 2 create task with validation
await go('/tasks?new=1');
await page.click('.modal-foot .btn.primary');
log(await page.isVisible('text=יש להזין כותרת'), 'task form validation');
await page.fill('#tf-title', 'בדיקת זרימה – משימה חדשה');
await page.click('.modal-foot .btn.primary');
await page.waitForTimeout(200);
log((await getDb()).db.tasks.some((t) => t.title === 'בדיקת זרימה – משימה חדשה'), 'task created & persisted');

// 3 plan annotation
await go('/plans/pl_cohen_floor');
const before = (await getDb()).db.annotations.length;
await page.click('button.tool[title="ממצא"]');
const box = await page.locator('.pv-inner svg').boundingBox();
await page.mouse.click(box.x + box.width * 0.4, box.y + box.height * 0.3);
await page.fill('#an-t', 'ממצא בדיקה');
await page.click('.modal-foot .btn.primary');
await page.waitForTimeout(200);
log((await getDb()).db.annotations.length === before + 1, 'plan issue added');
// measurement
await page.click('button.tool[title="מדידה"]');
await page.mouse.click(box.x + box.width * 0.2, box.y + box.height * 0.5);
await page.mouse.click(box.x + box.width * 0.6, box.y + box.height * 0.5);
const mtext = await page.inputValue('#an-t');
log(/מ׳/.test(mtext), 'measurement computed: ' + mtext);
await page.click('.modal-foot .btn.primary');
// auto check simulation
await page.click('text=בדיקה אוטומטית');
await page.click('text=הרצת בדיקה מדומה');
await page.waitForTimeout(1900);
log((await getDb()).db.annotations.filter((a) => a.simulated).length === 3, 'simulated findings added');

// 4 upload plan DWG sample
await go('/plans?upload=1');
await page.click('text=קובץ DWG לדוגמה');
await page.selectOption('#up-p', 'p_friedman');
await page.fill('#up-n', 'A-103');
await page.click('.modal-foot .btn.primary');
await page.waitForTimeout(1600);
log((await getDb()).db.plans.some((p) => p.number === 'A-103' && p.versions[0].processing === 'תצוגה לא נתמכת'), 'DWG upload stored without preview');

// 5 send for approval & status suggestion
await go('/projects/p_ohayon/approvals');
await page.click('.filters >> text=שליחה לאישור');
await page.fill('#sa-t', 'חלופות תכנון לאישור');
await page.click('.modal-foot .btn.primary');
await page.waitForTimeout(200);
log(await page.isVisible('text=לעדכן את סטטוס הפרויקט?'), 'status change suggested (not forced)');
log((await getDb()).db.projects.find((p) => p.id === 'p_ohayon').status === 'תכנון ראשוני', 'status unchanged until confirmed');
await page.click('text=כן, לעדכן ל"ממתין לאישור"');
await page.waitForTimeout(200);
log((await getDb()).db.projects.find((p) => p.id === 'p_ohayon').status === 'ממתין לאישור', 'status changed after confirm');

// 6 client approves in portal
await go('/portal/approvals', 'cu_dana');
await page.locator('.card.pad', { hasText: 'ברז מטבח נשלף' }).locator('button:has-text("אישור")').click();
await page.click('.modal-foot .btn');
await page.waitForTimeout(200);
const db6 = (await getDb()).db;
log(db6.approvals.find((a) => a.id === 'ap_1').status === 'אושר' && db6.specItems.find((s) => s.id === 's3').status === 'מאושר', 'client approval updates approval + spec');
log(db6.notifications.some((n) => n.userId === 'u_yoav' && n.title.includes('אושר')), 'studio notified of decision');
// change request requires comment
await page.locator('.card.pad', { hasText: 'מנורות תלייה' }).locator('button:has-text("בקשת שינוי")').click();
await page.click('.modal-foot .btn');
log(await page.isVisible('text=נשמח לדעת מה לשנות'), 'change request requires comment');
await page.keyboard.press('Escape');

// 7 portal blocks office route
await go('/budget', 'cu_dana');
log(await page.isVisible('text=אין לך הרשאה'), 'client blocked from office screens');

// 8 member restrictions
await go('/budget', 'u_shira');
log(await page.isVisible('text=אין לך הרשאה'), 'member blocked from budget');

// 9 subscription downgrade + feature lock
await go('/billing/change?plan=starter', 'u_michal');
await page.click('text=המשך לסיכום');
log(await page.isVisible('text=השימוש הנוכחי חורג'), 'downgrade over-limit warning');
await page.click('text=אישור שינוי');
await page.waitForTimeout(200);
await go('/billing');
await page.click('text=סימולציית סוף תקופה');
await page.waitForTimeout(200);
await go('/procurement');
log(await page.isVisible('text=לא כלול במסלול Starter'), 'procurement locked on Starter');
await go('/billing/change?plan=pro');
await page.click('text=המשך לסיכום');
await page.click('text=אישור שדרוג');
await page.waitForTimeout(200);
log((await getDb()).db.officeSubscription.planId === 'pro', 'upgrade back to Pro');

// 10 super admin pricing change logs
await go('/admin/pricing', 'sa_ron');
await page.fill('#pr-m-starter', '159');
await page.locator('.card', { hasText: 'Starter' }).locator('text=שמירת שינויים').click();
await page.click('.modal-foot .btn.primary');
await page.waitForTimeout(200);
const db10 = (await getDb()).db;
log(db10.subscriptionPlans[0].priceMonthly === 159 && db10.pricingChanges[0].to === '₪159', 'pricing change logged');

// 11 expense overrun notification
await go('/expenses?new=1', 'u_yoav');
await page.selectOption('#ef-p', 'p_stern');
await page.fill('#ef-de', 'בדיקת חריגה');
await page.selectOption('#ef-c', 'נגרות');
await page.fill('#ef-a', '60000');
log(await page.isVisible('text=מעבר לתקציב'), 'overrun warning before save');
await page.click('.modal-foot .btn.primary');
await page.waitForTimeout(200);
log((await getDb()).db.notifications.some((n) => n.title.includes('חריגה בסעיף נגרות')), 'budget alert notification');

// 11b architect workflow
await go('/projects/p_ohayon/phases', 'u_yoav');
await page.click('.phase-row.active >> text=סיום שלב');
await page.click('.modal-foot .btn.primary');
await page.waitForTimeout(200);
{ const d = (await getDb()).db; const ph = d.projectPhases.filter((x) => x.projectId === 'p_ohayon');
  log(ph.find((x) => x.idx === 2).status === 'done' && ph.find((x) => x.idx === 3).status === 'active', 'finish phase opens the next one');
  log(d.feeMilestones.some((f) => f.phaseId === 'ph_p_ohayon_2' && f.status === 'נשלחה דרישה'), 'finishing a phase sends its fee request'); }
await go('/time?log=1', 'u_yoav');
await page.selectOption('#te-p', 'p_cohen');
await page.fill('#te-h', '2.5');
await page.fill('#te-n', 'בדיקת זרימה – שעות');
await page.click('.modal-foot .btn.primary');
await page.waitForTimeout(200);
log((await getDb()).db.timeEntries.some((e) => e.note === 'בדיקת זרימה – שעות' && e.hours === 2.5 && e.userId === 'u_yoav' && e.phaseIdx === 5), 'time logged on the active phase');
await go('/time?tab=rates', 'u_yoav');
await page.fill('#rate-u_shira', '120');
await page.click('text=שמירה (1)');
await page.waitForTimeout(200);
log((await getDb()).db.memberRates.some((r) => r.userId === 'u_shira' && r.hourlyCost === 120), 'cost rate saved');
await go('/time?tab=rates', 'u_shira');
log(!(await page.isVisible('text=תעריף עלות לשעה')), 'members do not see cost rates');
await go('/projects/p_cohen/site', 'u_yoav');
await page.click('.li.click >> nth=0');
await page.getByRole('button', { name: 'ממצא', exact: true }).click();
await page.fill('#ff-t', 'בדיקת זרימה – ממצא');
await page.click('.modal-foot .btn.primary');
await page.waitForTimeout(150);
await page.click('text=שליחה ללקוח');
await page.click('.modal-foot >> text=שליחה');
await page.waitForTimeout(200);
{ const d = (await getDb()).db; log(d.siteFindings.some((f) => f.title === 'בדיקת זרימה – ממצא' && f.visitId === 'sv_c2') && d.siteVisits.find((v) => v.id === 'sv_c2').status === 'sent' && d.emailLog.some((e) => e.template === 'site_report'), 'site finding added and report sent (simulated e-mail)'); }
await go('/portal/site', 'cu_dana');
log(await page.isVisible('text=בדיקת זרימה – ממצא'), 'client sees the sent site report');
await go('/portal/inspiration', 'cu_dana');
await page.locator('.mood', { hasText: 'פליז מוברש' }).locator('.react-btn.love').click();
await page.waitForTimeout(150);
log((await getDb()).db.moodItems.find((m) => m.id === 'mi4').reaction === 'love', 'client reacts to the mood board');
log(!(await page.isVisible('text=רעיון פנימי')), 'client does not see private mood items');
await go('/portal/brief', 'cu_nurit');
await page.fill('#bq-routine', 'בדיקת זרימה – שגרה');
await page.click('.brief-q >> text=ים תיכוני');
await page.click('text=שליחה למשרד');
await page.click('.modal-foot >> text=שליחה');
await page.waitForTimeout(200);
{ const b = (await getDb()).db.clientBriefs.find((x) => x.id === 'cb_stern'); log(b.status === 'submitted' && b.answers.routine === 'בדיקת זרימה – שגרה' && b.answers.style.includes('ים תיכוני'), 'client submits the brief'); }
await go('/library', 'u_yoav');
await page.click('.lib-card >> nth=0 >> text=למפרט של פרויקט');
await page.selectOption('#ts-p', 'p_cohen');
await page.fill('#ts-r', 'בדיקת זרימה');
await page.click('.modal-foot .btn.primary');
await page.waitForTimeout(200);
log((await getDb()).db.specItems.some((x) => x.projectId === 'p_cohen' && x.room === 'בדיקת זרימה' && x.status === 'טיוטה' && x.unitPrice === 289), 'library item added to a spec as draft');
await go('/settings', 'u_yoav');
await page.click('button[aria-label="צבע #1F3A5F"]');
await page.click('text=שמירת הצבע');
await page.waitForTimeout(150);
log((await getDb()).db.branding.color === '#1F3A5F', 'brand color saved');

// 11b printable documents: purchase order, meeting summary, fee request (only the document is printed)
const printed = async () => { await page.emulateMedia({ media: 'print' }); const r = await page.evaluate(() => { const el = document.querySelector('.print-root'); const others = [...document.body.children].filter((c) => c !== el && getComputedStyle(c).display !== 'none').length; return el ? { text: el.innerText, top: el.getBoundingClientRect().top, others } : null; }); await page.emulateMedia({ media: 'screen' }); return r; };
await go('/procurement/po_1', 'u_yoav'); await page.getByRole('button', { name: 'PDF', exact: true }).click(); await page.waitForTimeout(200);
let pr = await printed(); log(!!pr && pr.text.includes('הזמנת רכש') && pr.text.includes('PO-2026-0112') && pr.text.includes('סה״כ לתשלום') && pr.top === 0 && pr.others === 0, 'purchase order prints alone, with totals');
await go('/meetings/mt_9'); await page.getByRole('button', { name: 'סיכום ב-PDF' }).click(); await page.waitForTimeout(200);
pr = await printed(); log(!!pr && pr.text.includes('סיכום פגישה') && pr.text.includes('מה סוכם'), 'meeting summary prints');
await go('/fees', 'u_michal'); await page.locator('button[title="דרישת תשלום ב-PDF"]').first().click(); await page.waitForTimeout(200);
pr = await printed(); log(!!pr && pr.text.includes('דרישת תשלום') && pr.text.includes('ולא חשבונית מס'), 'fee request prints and says it is not a tax invoice');
await page.keyboard.press('Escape'); await page.waitForTimeout(100);
log(!(await page.evaluate(() => !!document.querySelector('.print-root'))), 'closing the document removes the print copy');

// 11c the office's data: export and deletion request (owner)
await go('/settings/data', 'u_michal');
const [zipDl] = await Promise.all([page.waitForEvent('download'), page.getByRole('button', { name: 'הורדת הנתונים' }).click()]);
log(/archiflow-export-.*\.zip$/.test(zipDl.suggestedFilename()), 'owner downloads the data export');
await page.getByRole('button', { name: 'בקשה למחיקת המשרד' }).click();
log(await page.getByRole('button', { name: 'מחיקה בעוד 30 ימים' }).isDisabled(), 'deletion needs the office name typed');
await page.fill('#del-name', 'לוי ברק אדריכלות ועיצוב פנים'); await page.getByRole('button', { name: 'מחיקה בעוד 30 ימים' }).click(); await page.waitForTimeout(200);
log(!!(await getDb()).db.office.deletionDueAt, 'deletion request scheduled');
await go('/dashboard', 'u_shira'); log(await page.isVisible('text=המשרד מתוכנן למחיקה'), 'the team sees the scheduled deletion');
await go('/settings/data', 'u_michal'); await page.getByRole('button', { name: 'ביטול המחיקה' }).click(); await page.waitForTimeout(200);
log(!(await getDb()).db.office.deletionDueAt, 'owner cancels the deletion');
await go('/admin/offices/off_7', 'sa_ron'); await page.getByRole('button', { name: 'מחיקת המשרד לצמיתות' }).click();
await page.fill('#adm-del', 'בית ספר לעיצוב – סטודיו קהילתי'); await page.getByRole('button', { name: 'מחיקה סופית' }).click(); await page.waitForTimeout(200);
log(!(await getDb()).db.platformOffices.some((o) => o.id === 'off_7'), 'Super Admin deletes an office after its grace period');
await go('/admin/offices/off_9'); log(await page.getByRole('button', { name: 'מחיקת המשרד לצמיתות' }).isDisabled(), 'no deletion during the grace period');

// 11d demo entrance and the first-visit tour (a fresh visitor, own browser storage)
{
  const v = await browser.newPage({ viewport: { width: 1366, height: 900 } });
  await v.goto(url); await v.evaluate(() => localStorage.clear()); await v.reload(); await v.waitForTimeout(500);
  log(await v.isVisible('text=ברוכים הבאים להדגמה') && (await v.$$('.demo-entry')).length === 4, 'a new visitor sees the demo welcome with 4 ways in');
  await v.getByRole('button', { name: /בעלת המשרד/ }).click(); await v.waitForTimeout(1000);
  log(await v.isVisible('.tour-card') && (await v.textContent('.tour-card h2')) === 'היום שלי', 'entering as the owner starts the short tour');
  let n = 1; while (await v.isVisible('.tour-card') && n < 8) { await v.getByRole('button', { name: /^(הבא|סיום)$/ }).click(); await v.waitForTimeout(250); n++; }
  log(n === 6 && !(await v.isVisible('.tour-card')), 'the tour has 5 steps and closes at the end');
  await v.reload(); await v.waitForTimeout(1000);
  log(!(await v.isVisible('.tour-card')), 'the tour does not come back by itself');
  await v.getByRole('button', { name: 'סיור קצר' }).click(); await v.waitForTimeout(500);
  log(await v.isVisible('.tour-card'), 'the demo bar replays the tour');
  await v.keyboard.press('Escape'); await v.waitForTimeout(200);
  log(!(await v.isVisible('.tour-card')), 'Escape closes the tour');
  await v.evaluate(() => { const s = JSON.parse(localStorage.getItem('archiflow.demo.v3')); s.userId = 'cu_dana'; s.path = '/portal'; localStorage.setItem('archiflow.demo.v3', JSON.stringify(s)); }); await v.reload(); await v.waitForTimeout(1200);
  log(await v.isVisible('.tour-card') && (await v.textContent('.tour-card h2')) === 'הפרויקט של הלקוחה', 'the client portal has its own short tour');
  await v.close();
}

// 13 December additions: proposal signed in the portal, import from CSV, WhatsApp links, no Super Admin in the menu
{
  await go('/projects/p_cohen/proposals', 'u_yoav');
  log(await page.isVisible('text=הצעת שכר טרחה – תכנון ופיקוח') && await page.isVisible('text=נחתמה על ידי דנה כהן'), 'proposals tab shows the signed proposal');
  await page.click('button:has-text("הצעת מחיר חדשה")');
  log((await page.$$('.prop-row')).length > 0, 'a new proposal starts from the fee milestones');
  await page.fill('#pr-t', 'הצעה מבדיקת הדגמה'); await page.click('.modal-foot .btn.primary'); await page.waitForTimeout(200);
  await page.locator('.card', { hasText: 'הצעה מבדיקת הדגמה' }).locator('button:has-text("שליחה ללקוח לחתימה")').click();
  await page.click('.modal-foot .btn.primary'); await page.waitForTimeout(200);
  log((await getDb()).db.proposals.find((x) => x.title === 'הצעה מבדיקת הדגמה')?.status === 'sent', 'the proposal is sent');
  const wa = await page.locator('.card', { hasText: 'הצעה מבדיקת הדגמה' }).locator('a[href^="https://wa.me/972525550201"]').count();
  log(wa === 1, 'WhatsApp reminder opens a chat with the client (Israeli number converted)');
  await go('/portal/proposals', 'cu_dana');
  const card = page.locator('.card', { hasText: 'הצעה מבדיקת הדגמה' });
  await card.locator('.prop-sign .btn.primary').click();
  log(await card.locator('text=יש להקליד את השם המלא').isVisible(), 'signing without a name is stopped');
  await card.locator('.prop-sign input').first().fill('דנה כהן');
  await card.locator('.prop-sign .check').click();
  await card.locator('.prop-sign .btn.primary').click(); await page.waitForTimeout(200);
  const pr = (await getDb()).db.proposals.find((x) => x.title === 'הצעה מבדיקת הדגמה');
  log(pr?.status === 'signed' && pr.signerName === 'דנה כהן', 'the client signs the proposal in the portal');
  await go('/settings/data', 'u_yoav');
  fs.writeFileSync('/tmp/claude-0/demo-import.csv', '\uFEFFשם הלקוח,טלפון,עיר\r\nלקוח הדגמה מיובא,054-0000000,עכו\r\n');
  await page.setInputFiles('#imp-file', '/tmp/claude-0/demo-import.csv'); await page.waitForTimeout(300);
  await page.click('button:has-text("ייבוא 1 לקוחות")'); await page.waitForTimeout(200);
  log((await getDb()).db.clients.some((c) => c.name === 'לקוח הדגמה מיובא' && c.contacts[0].phone === '054-0000000'), 'import a client list from CSV in the demo');
  await page.click('.role-pill'); await page.waitForTimeout(200);
  log(!(await page.isVisible('.menu-item:has-text("רון")')), 'the role menu has no Super Admin');
  await page.keyboard.press('Escape');
}

// 12 reset
await go('/dashboard', 'u_yoav');
await page.click('text=איפוס נתוני הדגמה');
await page.click('.demo-strip >> text=כן, אפס');
await page.waitForTimeout(300);
log(!(await getDb()).db.tasks.some((t) => t.title.startsWith('בדיקת זרימה')), 'demo reset');

console.log(errors.length ? 'ERRORS:\n' + errors.join('\n') : 'no runtime errors');
await browser.close();
