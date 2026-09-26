// Renders an HTML document to an A4 PDF (and PNG previews) with headless Chromium.
// Fonts: Inter and IBM Plex Mono (SIL Open Font License), latin subsets from Google Fonts, in fonts/.
// Usage (from this folder):
//   NODE_PATH=<global node_modules> node build.js [input.html] [output.pdf] [--debug]
// Defaults: technical-overview.html → Frameless-technical-overview.pdf.
// Every `.page` element is one A4 sheet; the script reports how much of each sheet is used.
const path = require('path');
const { chromium } = require('playwright');

(async () => {
  const args = process.argv.slice(2);
  const debug = args.includes('--debug');
  const files = args.filter((a) => !a.startsWith('--'));
  const input = files[0] || 'technical-overview.html';
  const output = files[1] || 'Frameless-technical-overview.pdf';
  const here = __dirname;
  const executablePath = process.env.CHROMIUM_PATH || '/opt/pw-browsers/chromium';
  const browser = await chromium.launch({ executablePath });
  const page = await browser.newPage({ viewport: { width: 794, height: 1123 }, deviceScaleFactor: 2 });
  await page.goto('file://' + path.join(here, input), { waitUntil: 'load' });
  await page.evaluate(() => document.fonts.ready);
  if (debug) await page.addStyleTag({ content: '.half-mark{opacity:1 !important}' });

  // How much of each sheet is used: bottom of the last child (or of `.end`) in mm.
  const usage = await page.evaluate(() => {
    const mm = (px) => (px / 96) * 25.4;
    return [...document.querySelectorAll('.page')].map((sheet, i) => {
      const top = sheet.getBoundingClientRect().top;
      const end = sheet.querySelector('.end');
      const marker = (end && end.previousElementSibling) || sheet.lastElementChild;
      const bottom = marker.getBoundingClientRect().bottom;
      const overflow = sheet.scrollHeight > sheet.clientHeight + 1;
      return { sheet: i + 1, endsAt: mm(bottom - top).toFixed(1), overflow };
    });
  });
  usage.forEach((u) => console.log(`sheet ${u.sheet}: content ends at ${u.endsAt} mm of 297 mm${u.overflow ? '  OVERFLOW' : ''}`));

  await page.pdf({ path: path.join(here, output), format: 'A4', printBackground: true,
    margin: { top: 0, right: 0, bottom: 0, left: 0 }, preferCSSPageSize: true });
  const stem = output.replace(/\.pdf$/i, '');
  for (let i = 0; i < usage.length; i++) {
    await page.screenshot({ path: path.join(here, `${stem}-p${i + 1}${debug ? '-debug' : ''}.png`), fullPage: true,
      clip: { x: 0, y: i * 1123, width: 794, height: 1123 } });
  }
  await browser.close();
})().catch((e) => { console.error(e); process.exit(1); });
