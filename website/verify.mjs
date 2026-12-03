import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdir } from 'node:fs/promises';
import { chromium } from 'playwright';

const url = 'http://127.0.0.1:4173/';
const server = spawn('npm', ['run', 'preview', '--', '--host', '127.0.0.1', '--port', '4173', '--strictPort'], {
  detached: true,
  stdio: ['ignore', 'pipe', 'pipe'],
});
let serverLog = '';
server.stdout.on('data', (chunk) => { serverLog += chunk; });
server.stderr.on('data', (chunk) => { serverLog += chunk; });

async function waitForServer() {
  for (let attempt = 0; attempt < 60; attempt += 1) {
    if (server.exitCode !== null) break;
    try {
      if ((await fetch(url)).ok) return;
    } catch {}
    await new Promise((resolve) => setTimeout(resolve, 250));
  }
  throw new Error(`Server did not start: ${serverLog}`);
}

let browser;
try {
  await waitForServer();
  const artifacts = process.env.VULTO_WEBSITE_ARTIFACTS || 'artifacts';
  await mkdir(artifacts, { recursive: true });
  browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 1440, height: 1000 } });
  const errors = [];
  page.on('pageerror', (error) => errors.push(error.message));
  page.on('console', (message) => { if (message.type() === 'error') errors.push(message.text()); });
  page.on('response', (response) => { if (response.status() >= 400) errors.push(response.url()); });

  const mascot = page.locator('#mascot-image');
  const mascotSource = () => mascot.evaluate((image) => new URL(image.currentSrc).pathname);

  for (const width of [1440, 1024, 820, 768, 390, 320]) {
    await page.setViewportSize({ width, height: width === 390 ? 844 : 1000 });
    await page.goto(url, { waitUntil: 'networkidle' });
    const fit = await page.evaluate(() => ({
      width: document.documentElement.clientWidth,
      content: document.documentElement.scrollWidth,
      brokenAnchors: [...document.querySelectorAll('a[href^="#"]')].filter((link) => !document.querySelector(link.hash)).length,
      background: getComputedStyle(document.body).backgroundColor,
    }));
    assert.equal(fit.width, fit.content, `Page overflows at ${width}px`);
    assert.equal(fit.brokenAnchors, 0);
    assert.equal(fit.background, 'rgb(0, 0, 0)');
    await page.locator('.wordmark img, .author img').evaluateAll((images) =>
      Promise.all(images.map((image) => {
        image.loading = 'eager';
        return image.decode();
      })));
    assert.equal(await page.getByRole('link', { name: 'Built by Lucas Andrade' }).getAttribute('href'),
      'https://www.olucasandrade.com/blog');
    assert(await page.getByRole('img', { name: 'Vulto app icon rendered in ASCII' }).isVisible());

    const rows = await page.locator('.feature-row').evaluateAll((elements) => elements.map((row) => {
      const copy = row.querySelector('.feature-copy').getBoundingClientRect();
      const media = row.querySelector('picture.feature-media').getBoundingClientRect();
      return { copyX: copy.x, copyBottom: copy.bottom, mediaX: media.x, mediaTop: media.top };
    }));
    assert.equal(rows.length, 16);
    for (const [index, row] of rows.entries()) {
      if (width <= 720) assert(row.copyBottom < row.mediaTop, 'Text appears above demo on mobile');
      else assert.equal(row.copyX < row.mediaX, index % 2 === 0, 'Feature columns alternate');
    }

    if (width === 1440 || width === 390) {
      const layout = width === 1440 ? 'desktop' : 'mobile';
      await page.screenshot({ path: `${artifacts}/${layout}.png` });
      const featuredRow = page.locator('.feature-row').nth(1);
      await featuredRow.locator('img').evaluate((image) => {
        image.loading = 'eager';
        return image.decode();
      });
      await featuredRow.screenshot({ path: `${artifacts}/features-${layout}.png` });
    }

    console.log(`PASS ${width}px: feature layout, anchors, and page width`);
  }

  const featureImages = page.locator('.feature-media img');
  assert.equal(await featureImages.count(), 16);
  const featureSources = () => featureImages.evaluateAll((images) => images.map((image) => image.currentSrc));
  async function decodeFeatureImages() {
    await featureImages.evaluateAll(async (images) => {
      for (const image of images) image.loading = 'eager';
      await Promise.all(images.map((image) => image.decode()));
    });
  }
  await decodeFeatureImages();
  assert((await featureSources()).every((src) => src.endsWith('.gif')));
  assert.match(await mascotSource(), /vulto-side-eye\.gif$/);
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await page.reload({ waitUntil: 'networkidle' });
  assert.match(await mascotSource(), /vulto-side-eye-still\.png$/);

  await decodeFeatureImages();
  assert((await featureSources()).every((src) => src.endsWith('.webp')));
  assert.equal(await page.locator('#screenshots, #examples').count(), 0);

  async function assertCrossPageHeader() {
    const pageUrl = new URL(page.url());
    const links = await page.locator('header a').evaluateAll((anchors) => anchors.map((link) => link.href));
    for (const href of links) {
      const target = new URL(href);
      assert(target.origin !== pageUrl.origin || target.pathname !== pageUrl.pathname,
        `Header link targets the current page: ${href}`);
    }
  }

  await assertCrossPageHeader();
  await page.getByRole('link', { name: 'Install Vulto' }).click();
  assert(page.url().endsWith('#getting-started'));
  assert(await page.getByRole('heading', { name: 'Install with Homebrew' }).isVisible());
  assert(await page.locator('#getting-started .download').first().isVisible());
  await page.getByRole('link', { name: 'Build from source' }).click();
  assert(page.url().endsWith('docs.html#build'));
  await assertCrossPageHeader();
  await page.getByRole('button', { name: 'Copy', exact: true }).click();
  await page.waitForFunction(() => /(copied|selected)/.test(document.querySelector('#toast').textContent));
  await page.getByRole('link', { name: 'Workflow examples' }).click();
  assert(page.url().endsWith('docs.html#examples'));
  assert.equal(await page.locator('#examples article').count(), 3);
  const topics = await page.locator('.docs-toc a').evaluateAll((links) => links.map((link) => link.hash));
  for (const topic of topics) assert.equal(await page.locator(topic).count(), 1);
  await page.getByRole('link', { name: 'Keyboard shortcuts', exact: true }).click();
  assert(page.url().endsWith('#shortcuts'));
  for (const width of [1440, 1024, 820, 768, 390, 320]) {
    await page.setViewportSize({ width, height: 844 });
    assert(await page.evaluate(() => document.documentElement.scrollWidth === document.documentElement.clientWidth),
      `Docs page overflows at ${width}px`);
    if (width === 1440 || width === 390) {
      await page.evaluate(() => window.scrollTo(0, 0));
      await page.screenshot({ path: `${artifacts}/docs-${width}.png` });
    }
  }
  await page.getByRole('link', { name: 'Releases', exact: true }).click();
  await assertCrossPageHeader();
  assert.deepEqual(errors, []);
  console.log('PASS all 16 GIFs, reduced-motion stills, docs navigation, responsive layouts, and browser errors');
} finally {
  if (browser) await browser.close();
  try { process.kill(-server.pid, 'SIGTERM'); } catch {}
}
