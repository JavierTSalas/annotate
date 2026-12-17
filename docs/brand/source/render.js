const { chromium } = require('playwright');
const fs = require('fs');
(async () => {
  const b = await chromium.launch();
  for (const r of JSON.parse(fs.readFileSync('/home/user/gen/renders.json'))) {
    const p = await b.newPage({ viewport: { width: r.w, height: r.h }, deviceScaleFactor: 1 });
    const svg = r.svg.replace(/width="\d+" height="\d+"/, `width="${r.w}" height="${r.h}"`);
    await p.setContent(`<html><body style="margin:0;background:transparent">${svg}</body></html>`);
    await p.screenshot({ path: r.out, omitBackground: true, clip: { x: 0, y: 0, width: r.w, height: r.h } });
    await p.close();
  }
  for (const r of JSON.parse(fs.readFileSync('/home/user/gen/boards.json'))) {
    const p = await b.newPage({ viewport: { width: r.w, height: r.h }, deviceScaleFactor: 2 });
    await p.goto('file://' + r.html); await p.evaluate(() => document.fonts.ready);
    await p.screenshot({ path: r.out, clip: { x: 0, y: 0, width: r.w, height: r.h } });
    await p.close();
  }
  await b.close();
})();
