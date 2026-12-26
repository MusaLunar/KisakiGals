import { readFileSync, writeFileSync } from 'node:fs';
import { resolve } from 'node:path';

const REPO = process.env.GITHUB_REPOSITORY || 'MusaLunar/KisakiGals';
const TOKEN = process.env.GITHUB_TOKEN || '';
const CUSTOM_MIRROR_BASE = (process.env.CUSTOM_MIRROR_BASE || '').trim();
const manifestPath = resolve('site/release.json');

let manifest = JSON.parse(readFileSync(manifestPath, 'utf8'));

if (CUSTOM_MIRROR_BASE) {
  manifest.customMirrorBase = CUSTOM_MIRROR_BASE;
}

async function fetchJson(url) {
  const headers = {
    Accept: 'application/vnd.github+json',
    'User-Agent': 'KisakiGals-Pages-Sync',
  };
  if (TOKEN) headers.Authorization = `Bearer ${TOKEN}`;
  const res = await fetch(url, { headers });
  if (!res.ok) return null;
  return res.json();
}

async function fetchText(url) {
  const headers = { 'User-Agent': 'KisakiGals-Pages-Sync' };
  if (TOKEN) headers.Authorization = `Bearer ${TOKEN}`;
  const res = await fetch(url, { headers });
  if (!res.ok) return null;
  return res.text();
}

function parseSha256Sums(text) {
  const map = new Map();
  if (!text) return map;
  for (const line of text.split(/\r?\n/)) {
    const m = line.trim().match(/^([a-fA-F0-9]{64})\s+\*?(.+)$/);
    if (m) map.set(m[2].trim(), m[1].toLowerCase());
  }
  return map;
}

try {
  const release = await fetchJson(`https://api.github.com/repos/${REPO}/releases/latest`);
  if (release && Array.isArray(release.assets) && release.assets.length > 0) {
    const tag = release.tag_name || manifest.tag;
    const version = tag.replace(/^v/i, '');
    const sumsAsset = release.assets.find((a) => /^SHA256SUMS\.txt$/i.test(a.name));
    const sums = sumsAsset ? parseSha256Sums(await fetchText(sumsAsset.browser_download_url)) : new Map();

    const setupAsset = release.assets.find((a) => /setup\.exe$/i.test(a.name));
    const portableAsset = release.assets.find((a) => /portable\.zip$/i.test(a.name));

    const sameVersion = version === manifest.version;
    manifest = {
      ...manifest,
      version,
      tag,
      date: (release.published_at || '').slice(0, 10) || manifest.date,
      releasePage: release.html_url || manifest.releasePage,
      assets: {
        setup: setupAsset
          ? {
              name: setupAsset.name,
              size: setupAsset.size,
              sha256: sums.get(setupAsset.name) || (sameVersion ? manifest.assets.setup.sha256 : ''),
              url: setupAsset.browser_download_url,
            }
          : manifest.assets.setup,
        portable: portableAsset
          ? {
              name: portableAsset.name,
              size: portableAsset.size,
              sha256: sums.get(portableAsset.name) || (sameVersion ? manifest.assets.portable.sha256 : ''),
              url: portableAsset.browser_download_url,
            }
          : manifest.assets.portable,
      },
    };
    console.log(`Synced release manifest from GitHub Release ${tag}`);
  } else {
    console.log(`No GitHub Release found yet; keeping bundled manifest ${manifest.tag}`);
  }
} catch (err) {
  console.warn(`Release sync skipped (${err.message}); keeping bundled manifest ${manifest.tag}`);
}

writeFileSync(manifestPath, `${JSON.stringify(manifest, null, 2)}\n`, 'utf8');
