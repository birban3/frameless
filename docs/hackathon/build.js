// Renders technical-overview.html to an A4 PDF (and a PNG preview) with headless Chromium.
// Fonts: Inter and IBM Plex Mono (SIL Open Font License), latin subsets from Google Fonts, in fonts/.
// Usage: NODE_PATH=<global node_modules> node build.js [--debug]   (from this folder)
const path = require('path');
const { chromium } = require('playwright');

(async () => {
  const debug = process.argv.includes('--debug');
  const here = __dirname;
  const executablePath = process.env.CHROMIUM_PATH || '/opt/pw-browsers/chromium';
  const browser = await chromium.launch({ executablePath });
  const page = await browser.newPage({ viewport: { width: 794, height: 1123 }, deviceScaleFactor: 2 });
  await page.goto('file://' + path.join(here, 'technical-overview.html'), { waitUntil: 'load' });
  await page.evaluate(() => document.fonts.ready);
  if (debug) await page.addStyleTag({ content: '.half-mark{opacity:1 !important}' });

  // Where does the content end? (bottom of the closing rule, in mm)
  const endMM = await page.evaluate(() => {
    const r = document.querySelector('.end').getBoundingClientRect();
    return (r.bottom / 96) * 25.4;
  });
  console.log(`content ends at ${endMM.toFixed(1)} mm of 297 mm (half page = 148.5 mm)`);

  await page.pdf({ path: path.join(here, 'Frameless-technical-overview.pdf'), format: 'A4', printBackground: true,
    margin: { top: 0, right: 0, bottom: 0, left: 0 }, preferCSSPageSize: true });
  await page.screenshot({ path: path.join(here, debug ? 'preview-debug.png' : 'preview.png'), fullPage: false });
  await browser.close();
})().catch((e) => { console.error(e); process.exit(1); });
