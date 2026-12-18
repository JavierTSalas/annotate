// Takes a picture of each frame of the film: node render.cjs <outdir> [workers] [from] [to]
const { chromium } = require('playwright');
const fs = require('fs');
(async () => {
  const out = process.argv[2]; const W = +(process.argv[3] || 4);
  fs.mkdirSync(out, { recursive: true });
  const b = await chromium.launch();
  const first = await b.newPage({ viewport: { width: 1920, height: 1080 }, deviceScaleFactor: 1 });
  await first.goto('file://' + __dirname + '/index.html');
  const { fps, duration } = await first.evaluate(() => window.TL);
  const from = +(process.argv[4] || 0), to = +(process.argv[5] || duration);
  const f0 = Math.round(from * fps), f1 = Math.round(to * fps);
  await first.close();
  let next = f0; const t0 = Date.now();
  await Promise.all([...Array(W)].map(async () => {
    const p = await b.newPage({ viewport: { width: 1920, height: 1080 }, deviceScaleFactor: 1 });
    p.on('pageerror', e => { console.error('pageerror', e.message); process.exit(1); });
    await p.goto('file://' + __dirname + '/index.html');
    await p.evaluate(() => window.assetsReady);
    for (;;) {
      const i = next++; if (i >= f1) break;
      await p.evaluate(t => window.render(t), i / fps);
      await p.screenshot({ path: `${out}/f${String(i).padStart(5, '0')}.jpg`, type: 'jpeg', quality: 95 });
      if (i % 300 === 0) console.log(i, ((Date.now() - t0) / 1000).toFixed(0) + 's');
    }
  }));
  await b.close();
  console.log('done', f1 - f0, 'frames', ((Date.now() - t0) / 1000).toFixed(0) + 's');
})();
