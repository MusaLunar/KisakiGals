const REPO = 'MusaLunar/KisakiGals';
const GH_RELEASE_API = `https://api.github.com/repos/${REPO}/releases/latest`;
const MIRROR_STORAGE_KEY = 'kisaki_download_mirror';

const MIRRORS = {
  'gh-proxy': {
    label: 'gh-proxy',
    buildUrl: (raw) => `https://gh-proxy.com/${raw}`,
    probeUrl: 'https://gh-proxy.com/',
  },
  ghfast: {
    label: 'ghfast',
    buildUrl: (raw) => `https://ghfast.top/${raw}`,
    probeUrl: 'https://ghfast.top/',
  },
  'ghproxy-net': {
    label: 'ghproxy.net',
    buildUrl: (raw) => `https://ghproxy.net/${raw}`,
    probeUrl: 'https://ghproxy.net/',
  },
  moeyy: {
    label: 'moeyy',
    buildUrl: (raw) => `https://moeyy.cn/gh-proxy/${raw}`,
    probeUrl: 'https://moeyy.cn/gh-proxy/',
  },
  direct: {
    label: 'GitHub 直连',
    buildUrl: (raw) => raw,
    probeUrl: 'https://github.com/favicon.ico',
  },
};

const SCREENS = {
  library: {
    src: 'assets/screens/library.png',
    alt: 'KisakiGals 游戏库界面',
    caption: '2:3 封面网格与紧凑列表切换，多维筛选与 R18 隐私遮罩',
  },
  detail: {
    src: 'assets/screens/detail_top.png',
    alt: 'KisakiGals 作品详情界面',
    caption: '游玩记录、截屏时间线笔记、LE 转区与取消游戏置顶开关',
  },
  stats: {
    src: 'assets/screens/stats_info.png',
    alt: 'KisakiGals 游玩统计界面',
    caption: '按周、月与全时段汇总游玩趋势、评分墙与标签词云',
  },
  ai: {
    src: 'assets/screens/ai_page.png',
    alt: 'KisakiGals AI 助手界面',
    caption: '基于真实游玩数据生成总结与推荐，支持本地或云端模型',
  },
  add: {
    src: 'assets/screens/add_game.png',
    alt: 'KisakiGals 多源入库界面',
    caption: '拖入目录或关键词搜索，并发整合九大站点元数据',
  },
  settings: {
    src: 'assets/screens/settings_system.png',
    alt: 'KisakiGals 设置中心界面',
    caption: '外观材质、低配流畅模式、自动备份与插件市场一站配置',
  },
};

let releaseData = {
  version: '1.2.1',
  tag: 'v1.2.1',
  date: '2026-12-26',
  customMirrorBase: '',
  releasePage: `https://github.com/${REPO}/releases/tag/v1.2.1`,
  assets: {
    setup: {
      name: 'KisakiGals-1.2.1-setup.exe',
      size: 0,
      sha256: '',
      url: `https://github.com/${REPO}/releases/download/v1.2.1/KisakiGals-1.2.1-setup.exe`,
    },
    portable: {
      name: 'KisakiGals-1.2.1-portable.zip',
      size: 0,
      sha256: '',
      url: `https://github.com/${REPO}/releases/download/v1.2.1/KisakiGals-1.2.1-portable.zip`,
    },
  },
};

let currentMirror = resolveInitialMirror();
const reducedMotion = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches;

function resolveInitialMirror() {
  try {
    const saved = localStorage.getItem(MIRROR_STORAGE_KEY);
    if (saved && Object.hasOwn(MIRRORS, saved)) return saved;
  } catch {}
  return (navigator.language || 'zh-CN').toLowerCase().startsWith('zh') ? 'gh-proxy' : 'direct';
}

function formatBytes(bytes) {
  if (!bytes || bytes <= 0) return 'Windows x64';
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

function resolveDownloadUrl(rawUrl) {
  if (!rawUrl) return `https://github.com/${REPO}/releases`;
  if (releaseData.customMirrorBase && currentMirror !== 'direct') {
    const base = releaseData.customMirrorBase.replace(/\/+$/, '');
    return `${base}/${rawUrl.split('/').pop()}`;
  }
  return (MIRRORS[currentMirror] || MIRRORS.direct).buildUrl(rawUrl);
}

function renderRelease() {
  const tag = releaseData.tag || `v${releaseData.version}`;
  const { setup, portable } = releaseData.assets;

  const setText = (id, text) => {
    const el = document.getElementById(id);
    if (el) el.textContent = text;
  };

  setText('hero-version', tag);
  setText('hero-download-label', `下载 ${tag} 安装包`);
  setText('setup-filename', setup.name);
  setText('setup-size', formatBytes(setup.size));
  setText('setup-sha256', setup.sha256 ? setup.sha256 : 'SHA-256 同步中');
  setText('portable-filename', portable.name);
  setText('portable-size', formatBytes(portable.size));
  setText('portable-sha256', portable.sha256 ? portable.sha256 : 'SHA-256 同步中');

  const setupHref = resolveDownloadUrl(setup.url);
  const portableHref = resolveDownloadUrl(portable.url);

  const bindHref = (id, href) => {
    const el = document.getElementById(id);
    if (el) el.href = href;
  };

  bindHref('hero-download-btn', setupHref);
  bindHref('setup-download-link', setupHref);
  bindHref('setup-direct-link', setup.url);
  bindHref('portable-download-link', portableHref);
  bindHref('portable-direct-link', portable.url);
  bindHref('all-releases-link', releaseData.releasePage || `https://github.com/${REPO}/releases`);

  const routeName = (MIRRORS[currentMirror] || MIRRORS.direct).label;
  setText('release-sync-note', `${tag} · 当前线路：${routeName} · 内置运行库与思源黑体`);
  setText(
    'hero-mirror-label',
    currentMirror === 'direct'
      ? '当前线路：GitHub 官方直连'
      : `当前线路：${routeName} 国内加速`,
  );

  document.querySelectorAll('#mirror-picker .mirror-btn').forEach((btn) => {
    btn.setAttribute('aria-pressed', String(btn.dataset.mirror === currentMirror));
  });
}

async function loadBundledRelease() {
  try {
    const res = await fetch('release.json', { cache: 'no-cache' });
    if (res.ok) {
      const json = await res.json();
      if (json?.assets?.setup && json?.assets?.portable) {
        releaseData = json;
        renderRelease();
      }
    }
  } catch {}
}

async function refreshFromGitHubRelease() {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 3500);
  try {
    const res = await fetch(GH_RELEASE_API, {
      headers: { Accept: 'application/vnd.github+json' },
      signal: controller.signal,
    });
    if (!res.ok) return;
    const rel = await res.json();
    if (!Array.isArray(rel?.assets)) return;

    const setupAsset = rel.assets.find((a) => /setup\.exe$/i.test(a.name));
    const portableAsset = rel.assets.find((a) => /portable\.zip$/i.test(a.name));
    if (!setupAsset && !portableAsset) return;

    const tag = rel.tag_name || releaseData.tag;
    const version = tag.replace(/^v/i, '');
    const same = version === releaseData.version;

    releaseData = {
      ...releaseData,
      version,
      tag,
      date: (rel.published_at || '').slice(0, 10) || releaseData.date,
      releasePage: rel.html_url || releaseData.releasePage,
      assets: {
        setup: setupAsset
          ? {
              name: setupAsset.name,
              size: setupAsset.size || releaseData.assets.setup.size,
              sha256: same ? releaseData.assets.setup.sha256 : '',
              url: setupAsset.browser_download_url,
            }
          : releaseData.assets.setup,
        portable: portableAsset
          ? {
              name: portableAsset.name,
              size: portableAsset.size || releaseData.assets.portable.size,
              sha256: same ? releaseData.assets.portable.sha256 : '',
              url: portableAsset.browser_download_url,
            }
          : releaseData.assets.portable,
      },
    };
    renderRelease();
  } catch {
  } finally {
    clearTimeout(timer);
  }
}

async function probeMirror(key) {
  const mirror = MIRRORS[key];
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 4000);
  const start = performance.now();
  try {
    await fetch(`${mirror.probeUrl}${mirror.probeUrl.includes('?') ? '&' : '?'}t=${Date.now()}`, {
      mode: 'no-cors',
      cache: 'no-store',
      signal: controller.signal,
    });
    return { key, ok: true, ms: Math.round(performance.now() - start) };
  } catch {
    return { key, ok: false, ms: Infinity };
  } finally {
    clearTimeout(timer);
  }
}

async function runMirrorProbe() {
  const btn = document.getElementById('probe-mirrors-btn');
  const note = document.getElementById('release-sync-note');
  if (!btn) return;
  btn.disabled = true;
  btn.textContent = '测速中…';

  document.querySelectorAll('[data-latency]').forEach((el) => {
    el.textContent = '';
    el.classList.remove('is-slow');
  });

  const results = await Promise.all(Object.keys(MIRRORS).map(probeMirror));
  let best = null;

  for (const r of results) {
    const badge = document.querySelector(`[data-latency="${r.key}"]`);
    if (badge) {
      badge.textContent = r.ok ? `${r.ms}ms` : '超时';
      if (!r.ok || r.ms > 900) badge.classList.add('is-slow');
    }
    if (r.ok && (!best || r.ms < best.ms)) best = r;
  }

  if (best) {
    setMirror(best.key);
    if (note) note.textContent = `已切至最快线路：${MIRRORS[best.key].label} (${best.ms}ms)`;
  } else if (note) {
    note.textContent = '测速受限，可手动切换其他线路';
  }

  btn.disabled = false;
  btn.textContent = '测速优选';
}

function setMirror(key) {
  if (!Object.hasOwn(MIRRORS, key)) return;
  currentMirror = key;
  try {
    localStorage.setItem(MIRROR_STORAGE_KEY, key);
  } catch {}
  renderRelease();
}

function initMirrorControls() {
  document.getElementById('mirror-picker')?.addEventListener('click', (e) => {
    const btn = e.target.closest('.mirror-btn');
    if (btn?.dataset.mirror) setMirror(btn.dataset.mirror);
  });
  document.getElementById('probe-mirrors-btn')?.addEventListener('click', runMirrorProbe);
}

function initCopyButtons() {
  document.querySelectorAll('.copy-btn').forEach((btn) => {
    let timer = null;
    btn.addEventListener('click', async () => {
      const key = btn.dataset.copyTarget === 'setup-sha256' ? 'setup' : 'portable';
      const sha = releaseData.assets[key]?.sha256;
      if (!sha) return;
      try {
        await navigator.clipboard.writeText(sha);
        btn.dataset.copied = 'true';
        btn.textContent = '已复制';
        clearTimeout(timer);
        timer = setTimeout(() => {
          delete btn.dataset.copied;
          btn.textContent = '复制 SHA-256';
        }, 2200);
      } catch {}
    });
  });
}

/* ---------- Interactive Mouse-Connected Particle Constellation Background ---------- */
let refreshConstellationPalette = null;

function initConstellationCanvas() {
  const canvas = document.getElementById('constellation-bg');
  if (!canvas) return;
  const ctx = canvas.getContext('2d');
  if (!ctx) return;

  const meta = document.querySelector('meta[name="color-scheme"]');
  const toggleBtn = document.getElementById('motion-toggle');

  const isDarkTheme = () => {
    if (meta?.content === 'dark') return true;
    if (meta?.content === 'light') return false;
    return window.matchMedia('(prefers-color-scheme: dark)').matches;
  };

  let palette = {};
  const syncPalette = () => {
    const dark = isDarkTheme();
    palette = dark
      ? {
          dotPrimary: [121, 184, 255],
          dotSecondary: [230, 127, 161],
          dotAlpha: 0.44,
          linkColor: [130, 175, 235],
          linkAlpha: 0.16,
          mouseColor: [121, 184, 255],
          mouseAlpha: 0.5,
          cursorHalo: 'rgba(121, 184, 255, 0.12)',
        }
      : {
          dotPrimary: [15, 108, 189],
          dotSecondary: [198, 92, 134],
          dotAlpha: 0.34,
          linkColor: [15, 108, 189],
          linkAlpha: 0.13,
          mouseColor: [15, 108, 189],
          mouseAlpha: 0.42,
          cursorHalo: 'rgba(15, 108, 189, 0.08)',
        };
  };
  syncPalette();
  refreshConstellationPalette = () => {
    syncPalette();
    drawFrame(false);
  };

  let width = 0;
  let height = 0;
  let dpr = 1;
  let particles = [];
  let rafId = 0;
  let paused = reducedMotion();

  const pointer = { x: -9999, y: -9999, active: false };
  const LINK_DIST = 132;
  const MOUSE_DIST = 188;

  const createParticles = () => {
    const area = width * height;
    const count = Math.max(36, Math.min(86, Math.round(area / 21000)));
    particles = Array.from({ length: count }, (_, i) => {
      const speed = 0.22 + Math.random() * 0.34;
      const angle = Math.random() * Math.PI * 2;
      return {
        x: Math.random() * width,
        y: Math.random() * height,
        vx: Math.cos(angle) * speed,
        vy: Math.sin(angle) * speed,
        baseVx: Math.cos(angle) * speed,
        baseVy: Math.sin(angle) * speed,
        r: 1.35 + Math.random() * 1.45,
        accent: i % 5 === 0,
      };
    });
  };

  const resize = () => {
    width = window.innerWidth;
    height = window.innerHeight;
    dpr = Math.min(window.devicePixelRatio || 1, 2);
    canvas.width = Math.round(width * dpr);
    canvas.height = Math.round(height * dpr);
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    createParticles();
    drawFrame(false);
  };

  const drawFrame = (advance) => {
    ctx.clearRect(0, 0, width, height);

    if (advance) {
      for (const p of particles) {
        if (pointer.active) {
          const dx = pointer.x - p.x;
          const dy = pointer.y - p.y;
          const distSq = dx * dx + dy * dy;
          if (distSq > 900 && distSq < MOUSE_DIST * MOUSE_DIST) {
            const dist = Math.sqrt(distSq);
            const pull = (1 - dist / MOUSE_DIST) * 0.018;
            p.vx += (dx / dist) * pull;
            p.vy += (dy / dist) * pull;
          }
        }
        // Gently damp back toward calm drift speed
        p.vx += (p.baseVx - p.vx) * 0.025;
        p.vy += (p.baseVy - p.vy) * 0.025;
        p.x += p.vx;
        p.y += p.vy;

        if (p.x < -12) p.x = width + 12;
        else if (p.x > width + 12) p.x = -12;
        if (p.y < -12) p.y = height + 12;
        else if (p.y > height + 12) p.y = -12;
      }
    }

    const [lr, lg, lb] = palette.linkColor;
    const linkDistSq = LINK_DIST * LINK_DIST;

    // 1. Particle-to-particle links
    ctx.lineWidth = 1;
    for (let i = 0; i < particles.length; i++) {
      const a = particles[i];
      for (let j = i + 1; j < particles.length; j++) {
        const b = particles[j];
        const dx = a.x - b.x;
        const dy = a.y - b.y;
        const d2 = dx * dx + dy * dy;
        if (d2 < linkDistSq) {
          const alpha = (1 - Math.sqrt(d2) / LINK_DIST) * palette.linkAlpha;
          ctx.strokeStyle = `rgba(${lr}, ${lg}, ${lb}, ${alpha.toFixed(3)})`;
          ctx.beginPath();
          ctx.moveTo(a.x, a.y);
          ctx.lineTo(b.x, b.y);
          ctx.stroke();
        }
      }
    }

    // 2. Mouse-to-particle constellation links & subtle cursor halo
    const [mr, mg, mb] = palette.mouseColor;
    const mouseDistSq = MOUSE_DIST * MOUSE_DIST;

    if (pointer.active) {
      const grad = ctx.createRadialGradient(
        pointer.x,
        pointer.y,
        0,
        pointer.x,
        pointer.y,
        110,
      );
      grad.addColorStop(0, palette.cursorHalo);
      grad.addColorStop(1, 'transparent');
      ctx.fillStyle = grad;
      ctx.beginPath();
      ctx.arc(pointer.x, pointer.y, 110, 0, Math.PI * 2);
      ctx.fill();

      ctx.lineWidth = 1.15;
      for (const p of particles) {
        const dx = pointer.x - p.x;
        const dy = pointer.y - p.y;
        const d2 = dx * dx + dy * dy;
        if (d2 < mouseDistSq) {
          const ratio = 1 - Math.sqrt(d2) / MOUSE_DIST;
          const alpha = ratio * palette.mouseAlpha;
          ctx.strokeStyle = `rgba(${mr}, ${mg}, ${mb}, ${alpha.toFixed(3)})`;
          ctx.beginPath();
          ctx.moveTo(p.x, p.y);
          ctx.lineTo(pointer.x, pointer.y);
          ctx.stroke();
        }
      }
    }

    // 3. Draw nodes (brighten & gently grow nodes linked to cursor)
    for (const p of particles) {
      let boost = 0;
      if (pointer.active) {
        const dx = pointer.x - p.x;
        const dy = pointer.y - p.y;
        const d2 = dx * dx + dy * dy;
        if (d2 < mouseDistSq) {
          boost = 1 - Math.sqrt(d2) / MOUSE_DIST;
        }
      }
      const [dr, dg, db] = p.accent ? palette.dotSecondary : palette.dotPrimary;
      const alpha = Math.min(0.92, palette.dotAlpha + boost * 0.48);
      ctx.fillStyle = `rgba(${dr}, ${dg}, ${db}, ${alpha.toFixed(3)})`;
      ctx.beginPath();
      ctx.arc(p.x, p.y, p.r + boost * 1.15, 0, Math.PI * 2);
      ctx.fill();
    }
  };

  const tick = () => {
    if (paused || document.hidden) {
      rafId = 0;
      return;
    }
    drawFrame(true);
    rafId = requestAnimationFrame(tick);
  };

  const start = () => {
    if (!paused && !document.hidden && !rafId) {
      rafId = requestAnimationFrame(tick);
    }
  };

  const stop = () => {
    if (rafId) {
      cancelAnimationFrame(rafId);
      rafId = 0;
    }
  };

  const syncToggleUi = () => {
    if (!toggleBtn) return;
    toggleBtn.dataset.paused = String(paused);
    toggleBtn.setAttribute('aria-label', paused ? '开启背景粒子连线' : '暂停背景粒子连线');
    toggleBtn.title = paused ? '开启背景粒子连线' : '暂停背景粒子连线';
  };

  toggleBtn?.addEventListener('click', () => {
    paused = !paused;
    syncToggleUi();
    if (paused) {
      stop();
      drawFrame(false);
    } else {
      start();
    }
  });

  window.addEventListener(
    'pointermove',
    (e) => {
      if (e.pointerType === 'touch') return;
      pointer.x = e.clientX;
      pointer.y = e.clientY;
      pointer.active = true;
      if (paused) drawFrame(false);
    },
    { passive: true },
  );

  window.addEventListener(
    'pointerdown',
    (e) => {
      if (paused || e.pointerType === 'touch') return;
      const cx = e.clientX;
      const cy = e.clientY;
      for (const p of particles) {
        const dx = p.x - cx;
        const dy = p.y - cy;
        const d2 = dx * dx + dy * dy;
        if (d2 > 1 && d2 < 210 * 210) {
          const d = Math.sqrt(d2);
          const push = (1 - d / 210) * 2.2;
          p.vx += (dx / d) * push;
          p.vy += (dy / d) * push;
        }
      }
    },
    { passive: true },
  );

  document.addEventListener('pointerleave', () => {
    pointer.active = false;
    if (paused) drawFrame(false);
  });

  window.addEventListener('blur', () => {
    pointer.active = false;
  });

  document.addEventListener('visibilitychange', () => {
    if (document.hidden) stop();
    else start();
  });

  window.matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => {
    syncPalette();
    if (paused) drawFrame(false);
  });

  let resizeTimer = 0;
  window.addEventListener('resize', () => {
    clearTimeout(resizeTimer);
    resizeTimer = setTimeout(resize, 120);
  });

  syncToggleUi();
  resize();
  start();
}

/* ---------- 3D Perspective Tilt + Specular Highlight on Hero ---------- */
function initHeroTilt() {
  const stage = document.getElementById('hero-stage');
  if (!stage || reducedMotion()) return;
  if (!window.matchMedia('(hover: hover) and (pointer: fine)').matches) return;

  let raf = 0;
  let rx = 0;
  let ry = 0;
  let gx = 50;
  let gy = 50;

  const paint = () => {
    raf = 0;
    stage.style.transform = `rotateX(${rx.toFixed(2)}deg) rotateY(${ry.toFixed(2)}deg)`;
    stage.style.setProperty('--gx', `${gx.toFixed(1)}%`);
    stage.style.setProperty('--gy', `${gy.toFixed(1)}%`);
  };

  stage.addEventListener('pointerenter', () => stage.classList.add('is-tilting'));
  stage.addEventListener('pointermove', (e) => {
    const rect = stage.getBoundingClientRect();
    const px = (e.clientX - rect.left) / rect.width;
    const py = (e.clientY - rect.top) / rect.height;
    ry = (px - 0.5) * 7.5;
    rx = (0.5 - py) * 5.5;
    gx = px * 100;
    gy = py * 100;
    if (!raf) raf = requestAnimationFrame(paint);
  });
  stage.addEventListener('pointerleave', () => {
    if (raf) {
      cancelAnimationFrame(raf);
      raf = 0;
    }
    stage.classList.remove('is-tilting');
    stage.style.transform = '';
  });
}

/* ---------- Cursor-Tracking Spotlight Border on Bento & Download Cards ---------- */
function initSpotlightCards() {
  if (!window.matchMedia('(hover: hover) and (pointer: fine)').matches) return;
  const cards = document.querySelectorAll('.spot-card');
  cards.forEach((card) => {
    card.addEventListener('pointermove', (e) => {
      const r = card.getBoundingClientRect();
      card.style.setProperty('--mx', `${e.clientX - r.left}px`);
      card.style.setProperty('--my', `${e.clientY - r.top}px`);
    });
    card.addEventListener('pointerleave', () => {
      card.style.setProperty('--mx', '-999px');
      card.style.setProperty('--my', '-999px');
    });
  });
}

/* ---------- Sliding Pill Tabs + Smooth Screenshot Crossfade ---------- */
function initScreenTabs() {
  const container = document.getElementById('screen-tabs');
  const thumb = document.getElementById('screen-pill-thumb');
  const tabs = Array.from(document.querySelectorAll('.screen-tab'));
  const media = document.getElementById('showcase-media');
  const img = document.getElementById('showcase-img');
  const caption = document.getElementById('showcase-caption');
  const panel = document.getElementById('screen-panel');
  if (!container || !thumb || !tabs.length || !media || !img || !caption || !panel) return;

  const moveThumb = (tab) => {
    thumb.style.setProperty('--pill-x', `${tab.offsetLeft}px`);
    thumb.style.setProperty('--pill-w', `${tab.offsetWidth}px`);
    thumb.style.setProperty('--pill-o', '1');
  };

  let switchToken = 0;

  function selectTab(tab, focus = false) {
    const item = SCREENS[tab.dataset.screen];
    if (!item) return;

    for (const t of tabs) {
      const active = t === tab;
      t.setAttribute('aria-selected', String(active));
      t.tabIndex = active ? 0 : -1;
    }
    moveThumb(tab);
    panel.setAttribute('aria-labelledby', tab.id);
    if (focus) tab.focus();

    if (img.getAttribute('src') === item.src) return;

    const token = ++switchToken;
    if (reducedMotion()) {
      img.src = item.src;
      img.alt = item.alt;
      caption.textContent = item.caption;
      return;
    }

    media.classList.add('is-switching');
    const pre = new Image();
    pre.src = item.src;
    const apply = () => {
      if (token !== switchToken) return;
      img.src = item.src;
      img.alt = item.alt;
      caption.textContent = item.caption;
      requestAnimationFrame(() => media.classList.remove('is-switching'));
    };
    setTimeout(() => {
      if (pre.complete) apply();
      else {
        pre.onload = apply;
        pre.onerror = apply;
      }
    }, 110);
  }

  tabs.forEach((tab, idx) => {
    const selected = tab.getAttribute('aria-selected') === 'true';
    tab.tabIndex = selected ? 0 : -1;
    if (selected) requestAnimationFrame(() => moveThumb(tab));

    tab.addEventListener('click', () => selectTab(tab));
    tab.addEventListener('keydown', (e) => {
      if (e.key === 'ArrowRight') {
        e.preventDefault();
        selectTab(tabs[(idx + 1) % tabs.length], true);
      } else if (e.key === 'ArrowLeft') {
        e.preventDefault();
        selectTab(tabs[(idx - 1 + tabs.length) % tabs.length], true);
      } else if (e.key === 'Home') {
        e.preventDefault();
        selectTab(tabs[0], true);
      } else if (e.key === 'End') {
        e.preventDefault();
        selectTab(tabs[tabs.length - 1], true);
      }
    });
  });

  window.addEventListener('resize', () => {
    const active = tabs.find((t) => t.getAttribute('aria-selected') === 'true');
    if (active) moveThumb(active);
  });
}

/* ---------- Theme Toggle with View Transitions Circular Spread ---------- */
function initThemeToggle() {
  const meta = document.querySelector('meta[name="color-scheme"]');
  const btn = document.getElementById('theme-toggle');
  if (!meta || !btn) return;

  const systemScheme = () =>
    window.matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';

  const renderedScheme = () =>
    meta.content === 'dark' || meta.content === 'light' ? meta.content : systemScheme();

  const commitScheme = (target) => {
    if (target === systemScheme()) {
      meta.content = 'light dark';
      try { localStorage.removeItem('color-scheme'); } catch {}
    } else {
      meta.content = target;
      try { localStorage.setItem('color-scheme', target); } catch {}
    }
    if (refreshConstellationPalette) refreshConstellationPalette();
  };

  btn.addEventListener('click', () => {
    const target = renderedScheme() === 'dark' ? 'light' : 'dark';
    if (!document.startViewTransition || reducedMotion()) {
      commitScheme(target);
      return;
    }

    const r = btn.getBoundingClientRect();
    const x = r.left + r.width / 2;
    const y = r.top + r.height / 2;
    const maxRadius = Math.hypot(
      Math.max(x, window.innerWidth - x),
      Math.max(y, window.innerHeight - y),
    );

    document.documentElement.classList.add('theme-transitioning');
    const transition = document.startViewTransition(() => commitScheme(target));
    transition.ready.then(() => {
      document.documentElement.animate(
        {
          clipPath: [
            `circle(0px at ${x}px ${y}px)`,
            `circle(${maxRadius}px at ${x}px ${y}px)`,
          ],
        },
        {
          duration: 480,
          easing: 'cubic-bezier(0.22, 1, 0.36, 1)',
          pseudoElement: '::view-transition-new(root)',
        },
      );
    }).catch(() => {});
    transition.finished.finally(() => {
      document.documentElement.classList.remove('theme-transitioning');
    });
  });

  window.addEventListener('storage', (e) => {
    if (e.key !== 'color-scheme') return;
    meta.content =
      e.newValue === 'light' || e.newValue === 'dark' ? e.newValue : 'light dark';
    if (refreshConstellationPalette) refreshConstellationPalette();
  });
}

/* ---------- Scroll Progress Fallback (when CSS scroll() not supported) ---------- */
function initScrollProgressFallback() {
  const bar = document.getElementById('scroll-progress');
  if (!bar || reducedMotion()) return;
  if (CSS.supports && CSS.supports('animation-timeline', 'scroll()')) return;

  const update = () => {
    const max = document.documentElement.scrollHeight - window.innerHeight;
    const p = max > 0 ? Math.min(1, Math.max(0, window.scrollY / max)) : 0;
    bar.style.transform = `scaleX(${p})`;
  };
  window.addEventListener('scroll', update, { passive: true });
  update();
}

/* ---------- Progressive Scroll Reveal ---------- */
function initReveals() {
  const els = document.querySelectorAll('.reveal');
  if (!els.length) return;
  if (reducedMotion() || !('IntersectionObserver' in window)) {
    els.forEach((el) => el.classList.add('is-visible'));
    return;
  }

  const io = new IntersectionObserver(
    (entries) => {
      for (const entry of entries) {
        if (entry.isIntersecting) {
          entry.target.classList.add('is-visible');
          io.unobserve(entry.target);
        }
      }
    },
    { threshold: 0.08, rootMargin: '0px 0px -24px 0px' },
  );

  els.forEach((el) => io.observe(el));
}

renderRelease();
initMirrorControls();
initCopyButtons();
initConstellationCanvas();
initHeroTilt();
initSpotlightCards();
initScreenTabs();
initThemeToggle();
initScrollProgressFallback();
initReveals();
loadBundledRelease().then(refreshFromGitHubRelease);
