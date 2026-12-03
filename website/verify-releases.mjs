import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const dir = mkdtempSync(join(tmpdir(), 'vulto-release-site-'));
const data = join(dir, 'releases.json');
const output = join(dir, 'dist');
function render(records) {
  writeFileSync(data, JSON.stringify(records));
  execFileSync('npm', ['run', 'build', '--', '--emptyOutDir', '--outDir', output], {
    env: { ...process.env, VULTO_RELEASES_JSON: data },
  });
  return ['index', 'releases'].map(name => readFileSync(join(output, name + '.html'), 'utf8'));
}
const bothArchs = ['arm64', 'x86_64'];

function release(version, day, archs, format = 'dmg') {
  return {
    tag_name: 'v' + version, published_at: '2026-12-' + day, body: '<test>',
    assets: archs.map(arch => ({ name: 'vulto-' + version + '-' + arch + '.' + format, state: 'uploaded' })),
  };
}

try {
  const [emptyHome, emptyHistory] = render([]);
  assert.match(emptyHome, /Downloads for Mac/);
  assert.match(emptyHistory, /No published releases yet/);
  assert.match(emptyHistory, /href="\.\/docs\.html#build"/);
  const legacy = release('0.9.0', '01', bothArchs, 'zip');
  const [legacyHome] = render([legacy]);
  assert.match(legacyHome, /vulto-0\.9\.0-arm64\.zip/);
  const stable = release('1.0.0', '02', bothArchs);
  stable.assets.push(...release('1.0.0', '02', bothArchs, 'zip').assets,
    { name: 'SHA256SUMS', state: 'uploaded' });
  const incomplete = release('1.0.1', '03', ['arm64']);
  incomplete.assets.push(...release('1.0.1', '03', ['x86_64'], 'zip').assets,
    { name: 'vulto-1.0.1-x86_64.dmg', state: 'new' });
  const [home, history] = render([
    legacy,
    stable,
    incomplete,
    { ...release('1.1.0', '04', bothArchs), prerelease: true },
    { ...release('2.0.0', '05', bothArchs), draft: true },
  ]);
  for (const arch of bothArchs) {
    assert.ok(home.includes('releases/download/v1.0.0/vulto-1.0.0-' + arch + '.dmg'));
    assert.ok(history.includes('releases/download/v0.9.0/vulto-0.9.0-' + arch + '.zip'));
  }
  assert.doesNotMatch(home, /releases\/download\/v1\.(0\.1|1\.0)|\.zip"/);
  assert.match(history, /v1.1.0 · Prerelease/);
  assert.match(history, /v1.0.0\/SHA256SUMS/);
  assert.match(history, /&lt;test&gt;/);
  assert.doesNotMatch(history, /v2\.0\.0|vulto-1\.0\.1-x86_64\.dmg/);
  console.log('Verified DMG preference, legacy ZIPs, both architectures, uploaded assets, and prereleases.');
} finally {
  rmSync(dir, { recursive: true, force: true });
}
