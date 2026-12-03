import { existsSync, readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { defineConfig, normalizePath, searchForWorkspaceRoot } from 'vite';

const featureGifs = fileURLToPath(new URL('../docs/assets/feature-gifs/', import.meta.url));

const repo = 'https://github.com/olucasandrade/vulto';
// Vercel builds have no workflow-provided file, so fetch-releases.mjs writes this fallback.
const fallback = fileURLToPath(new URL('./releases.json', import.meta.url));
const releaseFile = process.env.VULTO_RELEASES_JSON ?? (existsSync(fallback) ? fallback : undefined);
const releases = releaseFile ? JSON.parse(readFileSync(releaseFile, 'utf8')) : [];
const escape = (text) => String(text).replace(/[&<>"']/g, char =>
  ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[char]);

const published = releases.filter(release => !release.draft)
  .sort((a, b) => b.published_at.localeCompare(a.published_at));

const installerFormats = ['dmg', 'zip'];

function releaseLinks(release) {
  const tag = release.tag_name;
  const base = repo + '/releases/download/' + encodeURIComponent(tag) + '/';
  const assets = new Set(release.assets.filter(asset => asset.state === 'uploaded').map(asset => asset.name));
  const installers = installerFormats.map(format => {
    const buttons = [];
    for (const [arch, label] of [['arm64', 'Apple silicon'], ['x86_64', 'Intel']]) {
      const name = 'vulto-' + tag.replace(/^v/, '') + '-' + arch + '.' + format;
      if (assets.has(name)) {
        buttons.push('<a class="download" href="' + base + encodeURIComponent(name) + '">Download for ' +
          label + ' (' + format.toUpperCase() + ')</a>');
      }
    }
    return buttons;
  });
  return { installers, checksum: assets.has('SHA256SUMS') ? '<a href="' + base + 'SHA256SUMS">SHA-256 checksums</a>' : '' };
}

const stable = published.filter(release => !release.prerelease)
  .map(release => releaseLinks(release).installers.find(buttons => buttons.length === 2))
  .find(Boolean);
const links = buttons => '<div class="download-options">' + buttons.join('') + '</div>';
const downloads = stable ? links(stable)
  : links(['<a class="download" href="./releases.html">Downloads for Mac</a>']);
const history = published.map(release => {
  const { installers, checksum } = releaseLinks(release);
  const tag = escape(release.tag_name);
  return '<article><h2>' + tag + (release.prerelease ? ' · Prerelease' : '') + '</h2><time>' +
    escape(release.published_at.slice(0, 10)) + '</time>' + installers.filter(buttons => buttons.length).map(links).join('') +
    (release.body ? '<details><summary>Release notes</summary><p>' + escape(release.body) + '</p></details>' : '') +
    '<div class="links"><a href="' + repo + '/releases/tag/' + encodeURIComponent(release.tag_name) +
    '">View on GitHub ↗</a>' + checksum + '</div></article>';
}).join('') || '<article><h2>No published releases yet</h2><a href="./docs.html#build">Build Vulto from source</a></article>';

export default defineConfig({
  build: { rollupOptions: { input: ['index.html', 'releases.html', 'docs.html'] } },
  server: { fs: { allow: [searchForWorkspaceRoot(process.cwd()), featureGifs] } },
  plugins: [{
    name: 'vulto-feature-gifs',
    apply: 'serve',
    transformIndexHtml(html) {
      return html.replaceAll('srcset="../docs/assets/feature-gifs/', 'srcset="/@fs' + normalizePath(featureGifs));
    },
  }, {
    name: 'vulto-downloads',
    transformIndexHtml(html) {
      return html.replace('<!-- release-downloads -->', () => downloads)
        .replace('<!-- release-homebrew -->', stable ? '<details class="brew-install"><summary>Install with Homebrew</summary><pre>brew tap olucasandrade/vulto https://github.com/olucasandrade/vulto.git\nbrew install --cask olucasandrade/vulto/vulto</pre></details>' : '')
        .replace('<!-- release-history -->', () => history);
    },
  }],
});
