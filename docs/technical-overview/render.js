// Renders frameless-technical.html to docs/Frameless-Technical-Overview.pdf (A4, one page).
// Usage, from this folder: NODE_PATH=$(npm root -g) node render.js
const path = require('path');
const { chromium } = require('playwright');

(async () => {
  const browser = await chromium.launch();
  const page = await browser.newPage();
  await page.goto('file://' + path.join(__dirname, 'frameless-technical.html'));
  await page.evaluate(() => document.fonts.ready);
  await page.pdf({ path: path.join(__dirname, '..', 'Frameless-Technical-Overview.pdf'),
                   format: 'A4', printBackground: true, preferCSSPageSize: true });
  await browser.close();
})();
