import { readFileSync, writeFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const DEFAULT_REPO = 'MusaLunar/KisakiGals';
const SHA256_RE = /^[a-f0-9]{64}$/i;

export function parseSha256Sums(text) {
  const map = new Map();
  if (!text) return map;
  for (const line of text.split(/\r?\n/)) {
    const m = line.trim().match(/^([a-fA-F0-9]{64})\s+\*?(.+)$/);
    if (!m) continue;
    const hash = m[1].toLowerCase();
    const rawName = m[2].trim().replace(/^\.\//, '');
    const baseName = rawName.split(/[\\/]/).pop();
    if (baseName) map.set(baseName, hash);
  }
  return map;
}

export function isPluginTag(tag) {
  return /^plugins-/i.test(String(tag || '').trim());
}

export function normalizeVersionFromTag(tag) {
  return String(tag || '').trim().replace(/^v/i, '');
}

export function parseSemver(ver) {
  const clean = normalizeVersionFromTag(ver);
  const m = clean.match(/^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$/);
  if (!m) return null;
  return {
    major: Number(m[1]),
    minor: Number(m[2]),
    patch: Number(m[3]),
    pre: m[4] ? m[4].split('.') : [],
  };
}

export function compareVersions(a, b) {
  const pa = parseSemver(a);
  const pb = parseSemver(b);
  if (!pa || !pb) return 0;
  for (const key of ['major', 'minor', 'patch']) {
    if (pa[key] !== pb[key]) return pa[key] > pb[key] ? 1 : -1;
  }
  const aPre = pa.pre;
  const bPre = pb.pre;
  if (aPre.length === 0 && bPre.length === 0) return 0;
  if (aPre.length === 0) return 1;
  if (bPre.length === 0) return -1;
  const len = Math.max(aPre.length, bPre.length);
  for (let i = 0; i < len; i++) {
    if (i >= aPre.length) return -1;
    if (i >= bPre.length) return 1;
    const ai = aPre[i];
    const bi = bPre[i];
    const aNum = /^\d+$/.test(ai);
    const bNum = /^\d+$/.test(bi);
    if (aNum && bNum) {
      const diff = Number(ai) - Number(bi);
      if (diff !== 0) return diff > 0 ? 1 : -1;
    } else if (aNum !== bNum) {
      return aNum ? -1 : 1;
    } else if (ai !== bi) {
      return ai > bi ? 1 : -1;
    }
  }
  return 0;
}

export function extractPairedAssets(release) {
  if (!release || release.draft === true) return null;
  const tag = String(release.tag_name || '').trim();
  if (!tag || isPluginTag(tag)) return null;
  if (!Array.isArray(release.assets) || release.assets.length === 0) return null;

  const version = normalizeVersionFromTag(tag);
  const expectedSetup = `KisakiGals-${version}-setup.exe`.toLowerCase();
  const expectedPortable = `KisakiGals-${version}-portable.zip`.toLowerCase();

  const setupAsset = release.assets.find(
    (a) => typeof a?.name === 'string' && a.name.toLowerCase() === expectedSetup,
  );
  const portableAsset = release.assets.find(
    (a) => typeof a?.name === 'string' && a.name.toLowerCase() === expectedPortable,
  );

  if (!setupAsset || !portableAsset) return null;
  if (!setupAsset.browser_download_url || !portableAsset.browser_download_url) return null;
  if (!(setupAsset.size > 0) || !(portableAsset.size > 0)) return null;

  const sumsAsset = release.assets.find(
    (a) => typeof a?.name === 'string' && /^SHA256SUMS\.txt$/i.test(a.name),
  );

  return {
    tag,
    version,
    prerelease: Boolean(release.prerelease),
    setupAsset,
    portableAsset,
    sumsAsset: sumsAsset || null,
  };
}

export function extractAssetDigestSha256(asset) {
  const raw = String(asset?.digest || '').trim();
  const m = raw.match(/^sha256:([a-f0-9]{64})$/i);
  return m ? m[1].toLowerCase() : '';
}

export function resolveAssetHash({ asset, sumsMap, manifest, assetKey, tag }) {
  const fromDigest = extractAssetDigestSha256(asset);
  const fromSumsRaw = sumsMap?.get(asset.name);
  const fromSums = fromSumsRaw && SHA256_RE.test(fromSumsRaw) ? fromSumsRaw.toLowerCase() : '';

  if (fromDigest) {
    if (fromSums && fromSums !== fromDigest) {
      console.warn(
        `SHA256 mismatch for ${asset.name}: SHA256SUMS.txt (${fromSums}) != GitHub asset.digest (${fromDigest}); using authoritative asset.digest`,
      );
    }
    return fromDigest;
  }

  if (fromSums) return fromSums;

  const prev = manifest?.assets?.[assetKey];
  const sameTag = String(manifest?.tag || '').trim() === tag;
  const sameName = prev?.name === asset.name;
  const sameSize = Number(prev?.size) > 0 && Number(prev?.size) === Number(asset.size);
  if (sameTag && sameName && sameSize && SHA256_RE.test(String(prev?.sha256 || ''))) {
    return String(prev.sha256).toLowerCase();
  }
  return '';
}

export function buildSyncedManifest(manifest, release, sumsMap, { repo = DEFAULT_REPO, customMirrorBase = '' } = {}) {
  const extracted = extractPairedAssets(release);
  if (!extracted) return null;

  const { tag, version, prerelease, setupAsset, portableAsset, sumsAsset } = extracted;
  const setupSha = resolveAssetHash({ asset: setupAsset, sumsMap, manifest, assetKey: 'setup', tag });
  const portableSha = resolveAssetHash({ asset: portableAsset, sumsMap, manifest, assetKey: 'portable', tag });

  const next = {
    ...manifest,
    version,
    tag,
    prerelease,
    channel: prerelease ? 'early-access' : 'stable',
    date: (release.published_at || '').slice(0, 10) || manifest.date,
    customMirrorBase: customMirrorBase || manifest.customMirrorBase || '',
    releasePage: release.html_url || `https://github.com/${repo}/releases/tag/${encodeURIComponent(tag)}`,
    stableReleasePage: manifest.stableReleasePage || `https://github.com/${repo}/releases/latest`,
    checksumsUrl: sumsAsset
      ? sumsAsset.browser_download_url
      : (String(manifest.tag || '') === tag ? (manifest.checksumsUrl || '') : ''),
    assets: {
      setup: {
        name: setupAsset.name,
        size: setupAsset.size,
        sha256: setupSha,
        url: setupAsset.browser_download_url,
      },
      portable: {
        name: portableAsset.name,
        size: portableAsset.size,
        sha256: portableSha,
        url: portableAsset.browser_download_url,
      },
    },
  };
  return next;
}

export async function syncRelease({
  repo = process.env.GITHUB_REPOSITORY || DEFAULT_REPO,
  token = process.env.GITHUB_TOKEN || '',
  apiBase = (process.env.GITHUB_API_BASE || 'https://api.github.com').replace(/\/+$/, ''),
  customMirrorBase = (process.env.CUSTOM_MIRROR_BASE || '').trim(),
  requestedTag = (process.env.RELEASE_TAG || '').trim(),
  manifestPath = resolve(process.env.MANIFEST_PATH || 'site/release.json'),
  fetchImpl = fetch,
} = {}) {
  let manifest = JSON.parse(readFileSync(manifestPath, 'utf8'));

  if (customMirrorBase) {
    manifest.customMirrorBase = customMirrorBase;
  }

  const fetchJson = async (url) => {
    const headers = {
      Accept: 'application/vnd.github+json',
      'User-Agent': 'KisakiGals-Pages-Sync',
    };
    if (token) headers.Authorization = `Bearer ${token}`;
    const res = await fetchImpl(url, { headers });
    if (!res.ok) return null;
    return res.json();
  };

  const fetchText = async (url) => {
    const headers = { 'User-Agent': 'KisakiGals-Pages-Sync' };
    if (token) headers.Authorization = `Bearer ${token}`;
    const res = await fetchImpl(url, { headers });
    if (!res.ok) return null;
    return res.text();
  };

  const tryFetchValidTag = async (tag, { allowOlderThanManifest = false } = {}) => {
    if (!tag || isPluginTag(tag)) return null;
    const release = await fetchJson(`${apiBase}/repos/${repo}/releases/tags/${encodeURIComponent(tag)}`);
    const extracted = extractPairedAssets(release);
    if (!extracted) return null;
    if (!allowOlderThanManifest && manifest.version && compareVersions(extracted.version, manifest.version) < 0) {
      return null;
    }
    const sums = extracted.sumsAsset
      ? parseSha256Sums(await fetchText(extracted.sumsAsset.browser_download_url))
      : new Map();
    return buildSyncedManifest(manifest, release, sums, { repo, customMirrorBase });
  };

  let synced = null;
  let status = 'kept_bundled';
  try {
    // 1) If an explicit non-plugin RELEASE_TAG was supplied (e.g. GitHub release event or workflow_dispatch),
    //    accept it only when valid, non-draft, complete paired assets, and not older than bundled manifest.
    if (requestedTag && !isPluginTag(requestedTag)) {
      synced = await tryFetchValidTag(requestedTag, { allowOlderThanManifest: false });
      if (synced) status = `synced_requested:${synced.tag}`;
    }

    // 2) Otherwise query the explicit target tag declared in site/release.json (never /releases/latest,
    //    which would overwrite a pre-release with an older stable release).
    if (!synced && manifest.tag) {
      synced = await tryFetchValidTag(manifest.tag, { allowOlderThanManifest: true });
      if (synced) status = `synced_manifest_tag:${synced.tag}`;
    }

    // 3) Also refresh stableTag metadata from /releases/latest without overriding the target pre-release.
    const latestStable = await fetchJson(`${apiBase}/repos/${repo}/releases/latest`);
    const stableExtracted = extractPairedAssets(latestStable);
    if (stableExtracted && !stableExtracted.prerelease) {
      const target = synced || manifest;
      target.stableTag = stableExtracted.tag;
      target.stableReleasePage = latestStable.html_url || `https://github.com/${repo}/releases/latest`;
      // If a future stable release is strictly newer than target, promote to that newer stable release.
      if (compareVersions(stableExtracted.version, target.version) > 0) {
        const sums = stableExtracted.sumsAsset
          ? parseSha256Sums(await fetchText(stableExtracted.sumsAsset.browser_download_url))
          : new Map();
        const promoted = buildSyncedManifest(target, latestStable, sums, { repo, customMirrorBase });
        if (promoted) {
          promoted.stableTag = stableExtracted.tag;
          promoted.stableReleasePage = latestStable.html_url || `https://github.com/${repo}/releases/latest`;
          synced = promoted;
          status = `promoted_newer_stable:${promoted.tag}`;
        }
      }
    }

    if (synced) {
      manifest = synced;
      console.log(`Synced release manifest (${status}) for ${manifest.tag}`);
    } else {
      console.log(`Target GitHub Release ${manifest.tag} unavailable or incomplete; keeping bundled manifest`);
    }
  } catch (err) {
    console.warn(`Release sync skipped (${err.message}); keeping bundled manifest ${manifest.tag}`);
  }

  writeFileSync(manifestPath, `${JSON.stringify(manifest, null, 2)}\n`, 'utf8');
  return { manifest, status };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  await syncRelease();
}
