import { writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const url = 'https://api.github.com/repos/olucasandrade/vulto/releases?per_page=100';
const response = await fetch(url, {
  headers: { Accept: 'application/vnd.github+json', 'User-Agent': 'vulto-website-build' },
});
if (!response.ok) {
  throw new Error('GitHub releases fetch failed: ' + response.status);
}
const target = fileURLToPath(new URL('./releases.json', import.meta.url));
writeFileSync(target, JSON.stringify(await response.json()));
console.log('Wrote ' + target);
