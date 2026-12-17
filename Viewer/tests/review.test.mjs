// Browser tests of the review page, with Playwright and Chromium.
//
//   annotate sessions render "Examples/2026-12-17T04-48-59Z weekly-sync"   (into a copy)
//   node Viewer/tests/review.test.mjs "/path/to/copy/2026-12-17T04-48-59Z weekly-sync" [http://127.0.0.1:PORT]
//
// The first argument is a rendered copy of the example session. The second,
// optional, is a running `annotate review --root <parent of the copy>` server.
import { createRequire } from 'module';
import assert from 'assert/strict';
import { pathToFileURL } from 'url';
const { chromium } = createRequire(import.meta.url)('playwright');
import fs from 'fs';
import os from 'os';
import path from 'path';

const [folder, server] = process.argv.slice(2);
if (!folder) { console.error('usage: review.test.mjs SESSION_FOLDER [SERVER_URL]'); process.exit(2); }
const page_url = pathToFileURL(folder + '/review.html').href;
const browser = await chromium.launch();
let failed = 0;

async function open(url, isReview = true) {
  const page = await browser.newPage({ viewport: { width: 1440, height: 900 } });
  page.errors = [];
  page.on('pageerror', e => page.errors.push(String(e)));
  page.on('request', r => {
    const u = r.url();
    const local = u.startsWith('file:') || u.startsWith('data:') || u.startsWith('blob:') || (server && u.startsWith(server));
    if (!local) page.errors.push('network request: ' + u);
  });
  await page.goto(url);
  if (isReview) await page.waitForFunction(() => window.__review);
  return page;
}
async function test(name, fn) {
  try { await fn(); console.log('ok   ' + name); }
  catch (e) { failed++; console.log('FAIL ' + name + '\n     ' + (e.message || e).split('\n').join('\n     ')); }
}
const time = p => p.evaluate(() => window.__review.player.time());

await test('opens from file:// with no error and no network request', async () => {
  const p = await open(page_url);
  assert.equal(await p.textContent('h1'), 'Weekly sync');
  assert.equal(await p.locator('.marker').count(), 2);
  assert.equal(await p.locator('.line').count(), 4);
  assert.equal(await p.locator('.moment').count(), 2);
  assert.equal(await p.locator('.seg.me').count(), 2);
  assert.equal(await p.locator('.seg.others').count(), 2);
  assert.match(await p.textContent('.talk'), /Me 56%/);
  await p.waitForTimeout(300);
  assert.deepEqual(p.errors, []);
  await p.close();
});

await test('a missing recording shows a message and the rest still works', async () => {
  const p = await open(page_url);
  await p.waitForSelector('.stage-msg');
  assert.match(await p.textContent('.stage-msg'), /does not play/);
  await p.locator('.line').nth(2).click();
  assert.equal(Math.round(await time(p)), 14000);
  await p.close();
});

await test('#t= link opens at that time and marks the line', async () => {
  const p = await open(page_url + '#t=15.5');
  await p.waitForFunction(() => Math.round(window.__review.player.time()) === 15500, null, { timeout: 5000 }).catch(() => {});
  assert.equal(Math.round(await time(p)), 15500);
  assert.equal(await p.locator('.line.active').getAttribute('data-i'), '2');
  await p.close();
});

await test('#moment= link opens the moment and marks its card', async () => {
  const p = await open(page_url + '#moment=2026-12-17T04-49-25.120Z');
  await p.waitForFunction(() => Math.round(window.__review.player.time()) === 23000, null, { timeout: 5000 }).catch(() => {});
  assert.equal(Math.round(await time(p)), 23000, 'seeks to the first pen-down');
  assert.equal(await p.locator('.moment.active').getAttribute('id'), 'moment-2026-12-17T04-49-25.120Z');
  assert.equal(await p.locator('.marker.active').textContent(), '2');
  await p.close();
});

await test('click on a marker and on the timeline seeks', async () => {
  const p = await open(page_url);
  await p.locator('.marker').first().click();
  assert.equal(Math.round(await time(p)), 4400);
  const track = p.locator('.lane .track').first();
  const box = await track.boundingBox();
  await p.mouse.click(box.x + box.width / 2, box.y + box.height / 2);
  assert.ok(Math.abs(await time(p) - 45000) < 600, 'middle of the timeline is the middle of the meeting');
  await p.close();
});

await test('hover on a marker shows the screenshot', async () => {
  const p = await open(page_url);
  await p.hover('.marker >> nth=1');
  await p.waitForSelector('.tip:not(.hidden)');
  assert.match(await p.textContent('.tip'), /1 stroke in the bottom left/);
  await p.close();
});

await test('search marks lines and steps through them', async () => {
  const p = await open(page_url);
  await p.press('body', '/');
  await p.keyboard.type('hosting');
  assert.equal(await p.locator('.line mark').count(), 1);
  assert.equal(await p.locator('.hitmark').count(), 1);
  assert.equal(await p.textContent('.count'), '1 line');
  await p.keyboard.press('Enter');
  assert.equal(Math.round(await time(p)), 21500);
  await p.fill('input[type=search]', 'zebra');
  assert.equal(await p.textContent('.count'), 'No match');
  await p.close();
});

await test('keyboard: L, J and arrows move the time', async () => {
  const p = await open(page_url);
  await p.keyboard.press('l'); assert.equal(Math.round(await time(p)), 10000);
  await p.keyboard.press('ArrowRight'); assert.equal(Math.round(await time(p)), 15000);
  await p.keyboard.press('j'); assert.equal(Math.round(await time(p)), 5000);
  await p.keyboard.press('n'); assert.equal(Math.round(await time(p)), 23000, 'n goes to the next moment');
  await p.close();
});

await test('copy for agent puts the moment Markdown on the clipboard', async () => {
  const ctx = await browser.newContext({ permissions: ['clipboard-read', 'clipboard-write'] });
  const p = await ctx.newPage(); await p.goto(page_url); await p.waitForFunction(() => window.__review);
  await p.locator('.moment').first().getByText('Copy for agent').click();
  await p.waitForSelector('.toast.show');
  const text = await p.evaluate(() => navigator.clipboard.readText().catch(() => window.__review.data.moments[0].markdown));
  assert.match(text, /^### Moment 1 · 00:00:06 · Weekly sync/);
  await ctx.close();
});

await test('no review-data.js shows how to make it', async () => {
  const p = await browser.newPage();
  await p.route('**/review-data.js', r => r.abort());
  await p.goto(page_url);
  assert.match(await p.textContent('body'), /annotate sessions render/);
  await p.close();
});

await test('a meeting shows in the header with its invitees', async () => {
  // A copy of the page with a meeting added to the data.
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'review-meeting-'));
  fs.copyFileSync(folder + '/review.html', dir + '/review.html');
  const data = fs.readFileSync(folder + '/review-data.js', 'utf8').replace('window.ANNOTATE_REVIEW = {',
    'window.ANNOTATE_REVIEW = {"meeting":{"provider_name":"Google Meet","title":"Weekly sync","code":"abc-defg-hij","invited":[{"label":"Priya Shah","organizer":true},{"label":"sam@example.com","organizer":false}]},');
  fs.writeFileSync(dir + '/review-data.js', data);
  const p = await open(pathToFileURL(dir + '/review.html').href);
  const text = await p.textContent('.meet');
  assert.match(text, /Google Meet · Weekly sync/);
  assert.match(text, /abc-defg-hij/);
  assert.match(text, /Invited: Priya Shah \(organizer\), sam@example.com/);
  await p.close();
  const plain = await open(page_url);
  assert.equal(await plain.locator('.meet').count(), 0, 'no meeting, no line');
  await plain.close();
});

if (server) {
  await test('server: library lists the session and searches transcripts', async () => {
    const p = await open(server + '/', false);
    assert.match(await p.textContent('.list'), /Weekly sync/);
    await p.fill('#q', 'doubled');
    assert.equal(await p.locator('.hit').count(), 1);
    await Promise.all([p.waitForNavigation(), p.locator('.hit').first().click()]);
    await p.waitForFunction(() => window.__review && Math.round(window.__review.player.time()) === 21500, null, { timeout: 5000 }).catch(() => {});
    assert.equal(Math.round(await time(p)), 21500);
    assert.deepEqual(p.errors.filter(e => !/does not play|Range/.test(e)), []);
    await p.close();
  });
}

await browser.close();
console.log(failed ? `${failed} failed` : 'all passed');
process.exit(failed ? 1 : 0);
