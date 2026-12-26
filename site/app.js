const REPO = 'MusaLunar/KisakiGals';
const GH_RELEASE_API = `https://api.github.com/repos/${REPO}/releases/latest`;
const MIRROR_STORAGE_KEY = 'kisaki_download_mirror';

const MIRRORS = {
  'gh-proxy': {
    label: '国内主力 (gh-proxy)',
    buildUrl: (raw) => `https://gh-proxy.com/${raw}`,
    probeUrl: 'https://gh-proxy.com/',
  },
  ghfast: {
    label: '国内备用一 (ghfast)',
    buildUrl: (raw) => `https://ghfast.top/${raw}`,
    probeUrl: 'https://ghfast.top/',
  },
  'ghproxy-net': {
    label: '国内备用二 (ghproxy.net)',
    buildUrl: (raw) => `https://ghproxy.net/${raw}`,
    probeUrl: 'https://ghproxy.net/',
  },
  moeyy: {
    label: '国内备用三 (moeyy)',
    buildUrl: (raw) => `https://moeyy.cn/gh-proxy/${raw}`,
    probeUrl: 'https://moeyy.cn/gh-proxy/',
  },
  direct: {
    label: 'GitHub 官方直连',
    buildUrl: (raw) => raw,
    probeUrl: 'https://github.com/favicon.ico',
  },
};

const SCREENS = {
  library: {
    src: 'assets/screens/library.png',
    alt: 'KisakiGals 游戏库界面，展示 2:3 封面网格、状态筛选与侧边筛选栏',
    title: '清晰克制的游戏库',
    desc: '2:3 竖版封面网格与紧凑列表随时切换，标题栏搜索与本地库双向同步，支持拖拽可执行程序或游戏目录直接识别入库。',
    points: [
      ['多维筛选', '按游玩状态、开发商、来源与中文标签秒级过滤'],
      ['隐私保护', 'R18 封面支持模糊、占位图或直接显示三种策略'],
      ['批量管理', '单事务批量收藏、改状态与安全移出确认'],
    ],
  },
  detail: {
    src: 'assets/screens/detail_top.png',
    alt: 'KisakiGals 游戏详情页，展示封面、评分、游玩时长、LE 转区与取消游戏置顶入口',
    title: '详情账本与游戏窗控',
    desc: '集中呈现总时长、30 天游玩趋势、多平台评分与 PlayPath 截屏笔记；右上角三点菜单按单作独立控制 LE 转区与取消游戏置顶。',
    points: [
      ['取消游戏置顶', '安全移除全屏游戏 WS_EX_TOPMOST，支持持续守护'],
      ['游玩路径', '游戏内按 F12 截屏留念，按时间线记录分支心得'],
      ['存档快照', '一键备份与恢复存档，恢复前自动创建保护快照'],
    ],
  },
  home: {
    src: 'assets/screens/home.png',
    alt: 'KisakiGals 主页界面，展示最近游玩、统计概览与待玩清单',
    title: '专注当下的桌面主页',
    desc: '打开即见最近游玩、本周与本月时长统计及待玩清单，无干扰信息流，点击卡片立刻继续上次进度。',
    points: [
      ['Spotlight 聚光灯', '高亮展示正在运行或最近游玩的作品'],
      ['实时计时联动', '最小化至托盘后照常精确记录游戏时长'],
      ['轻量聚合', '基于本地覆盖索引瞬间完成主页统计汇总'],
    ],
  },
  stats: {
    src: 'assets/screens/stats_info.png',
    alt: 'KisakiGals 游玩统计页，展示时长分布图、星期热力与偏好标签词云',
    title: '看得见的游玩足迹',
    desc: '按周、月与全部时段汇总游玩小时分布、星期节奏、个人评分墙与偏好标签词云，点击词云标签直接回库筛选同类作品。',
    points: [
      ['多周期切换', '本周、本月与全时段统计即时刷新'],
      ['高分词墙', '按 0.1 分精细记录个人评价与短评'],
      ['标签词云', '根据实际投入时长动态呈现个人口味倾向'],
    ],
  },
  ai: {
    src: 'assets/screens/ai_page.png',
    alt: 'KisakiGals AI 助手页，展示基于真实游玩数据的总结与作品推荐',
    title: '基于真实记录的 AI 助手',
    desc: '可选接入 DeepSeek、OpenAI、通义、智谱或本地 Ollama，结合真实游玩时长与评分生成游玩总结和个性化推荐，切换页面后台继续生成。',
    points: [
      ['自带接口', '零强制绑定，支持本地大模型离线运行'],
      ['一键入库', '推荐卡片支持直达全景百科或直接刮削入库'],
      ['跨页保活', '生成过程中切页不会中断任务，完成后顶部通知提醒'],
    ],
  },
  add: {
    src: 'assets/screens/add_game.png',
    alt: 'KisakiGals 多源入库页，支持拖拽游戏目录或关键词并发检索九大元数据源',
    title: '拖拽即识别的多源入库',
    desc: '把游戏文件夹、快捷方式或可执行程序直接拖入窗口，自动清洗名称并并发搜刮九大站点，合并最全封面、发售日与中文标签。',
    points: [
      ['自动探 exe', '识别汉化补丁与主程序，免去手工逐级翻找'],
      ['去重保护', '入库前按标题与忽略大小写的路径双重防重'],
      ['别名召回', '支持中文简称、日文原名与罗马音跨源匹配'],
    ],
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

function resolveInitialMirror() {
  try {
    const saved = localStorage.getItem(MIRROR_STORAGE_KEY);
    if (saved && Object.hasOwn(MIRRORS, saved)) return saved;
  } catch {}
  const lang = (navigator.language || 'zh-CN').toLowerCase();
  return lang.startsWith('zh') ? 'gh-proxy' : 'direct';
}

function formatBytes(bytes) {
  if (!bytes || bytes <= 0) return 'Windows x64';
  const mb = bytes / (1024 * 1024);
  return `${mb.toFixed(1)} MB`;
}

function resolveDownloadUrl(rawUrl) {
  if (!rawUrl) return `https://github.com/${REPO}/releases`;
  if (releaseData.customMirrorBase && currentMirror !== 'direct') {
    const base = releaseData.customMirrorBase.replace(/\/+$/, '');
    const file = rawUrl.split('/').pop();
    return `${base}/${file}`;
  }
  const route = MIRRORS[currentMirror] || MIRRORS.direct;
  return route.buildUrl(rawUrl);
}

function renderRelease() {
  const tag = releaseData.tag || `v${releaseData.version}`;
  const setup = releaseData.assets.setup;
  const portable = releaseData.assets.portable;

  const setText = (id, text) => {
    const el = document.getElementById(id);
    if (el) el.textContent = text;
  };

  setText('hero-download-label', `下载 ${tag} 安装包`);
  setText('hero-version', `版本 ${tag}`);
  setText('changelog-version', tag);
  if (releaseData.date) setText('changelog-date', releaseData.date);

  setText('setup-filename', setup.name);
  setText('setup-size', formatBytes(setup.size));
  setText(
    'setup-sha256',
    setup.sha256 ? `SHA-256 ${setup.sha256}` : 'SHA-256 发布后自动同步',
  );

  setText('portable-filename', portable.name);
  setText('portable-size', formatBytes(portable.size));
  setText(
    'portable-sha256',
    portable.sha256 ? `SHA-256 ${portable.sha256}` : 'SHA-256 发布后自动同步',
  );

  const setupHref = resolveDownloadUrl(setup.url);
  const portableHref = resolveDownloadUrl(portable.url);

  const heroBtn = document.getElementById('hero-download-btn');
  const setupBtn = document.getElementById('setup-download-link');
  const setupDirect = document.getElementById('setup-direct-link');
  const portableBtn = document.getElementById('portable-download-link');
  const portableDirect = document.getElementById('portable-direct-link');
  const allLink = document.getElementById('all-releases-link');

  if (heroBtn) heroBtn.href = setupHref;
  if (setupBtn) setupBtn.href = setupHref;
  if (setupDirect) setupDirect.href = setup.url;
  if (portableBtn) portableBtn.href = portableHref;
  if (portableDirect) portableDirect.href = portable.url;
  if (allLink) allLink.href = releaseData.releasePage || `https://github.com/${REPO}/releases`;

  const routeName = (MIRRORS[currentMirror] || MIRRORS.direct).label;
  setText('release-sync-note', `当前 ${tag}，线路：${routeName}`);

  document.querySelectorAll('#mirror-picker .mirror-btn').forEach((btn) => {
    btn.setAttribute('aria-pressed', String(btn.dataset.mirror === currentMirror));
  });
}

async function loadBundledRelease() {
  try {
    const res = await fetch('release.json', { cache: 'no-cache' });
    if (res.ok) {
      const json = await res.json();
      if (json && json.assets && json.assets.setup && json.assets.portable) {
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
    if (!rel || !Array.isArray(rel.assets)) return;

    const setupAsset = rel.assets.find((a) => /setup\.exe$/i.test(a.name));
    const portableAsset = rel.assets.find((a) => /portable\.zip$/i.test(a.name));
    if (!setupAsset && !portableAsset) return;

    const tag = rel.tag_name || releaseData.tag;
    const version = tag.replace(/^v/i, '');
    const isSameVersion = version === releaseData.version;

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
              sha256: isSameVersion ? releaseData.assets.setup.sha256 : '',
              url: setupAsset.browser_download_url,
            }
          : releaseData.assets.setup,
        portable: portableAsset
          ? {
              name: portableAsset.name,
              size: portableAsset.size || releaseData.assets.portable.size,
              sha256: isSameVersion ? releaseData.assets.portable.sha256 : '',
              url: portableAsset.browser_download_url,
            }
          : releaseData.assets.portable,
      },
    };
    renderRelease();
  } catch {
    // 离线或限流时静默使用 release.json 静态清单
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
  if (note) note.textContent = '正在并行检测各加速线路延迟…';

  document.querySelectorAll('[data-latency]').forEach((el) => {
    el.textContent = '';
    el.classList.remove('is-slow');
  });

  const keys = Object.keys(MIRRORS);
  const results = await Promise.all(keys.map(probeMirror));
  let best = null;

  for (const r of results) {
    const badge = document.querySelector(`[data-latency="${r.key}"]`);
    if (badge) {
      if (r.ok) {
        badge.textContent = `${r.ms}ms`;
        if (r.ms > 900) badge.classList.add('is-slow');
      } else {
        badge.textContent = '超时';
        badge.classList.add('is-slow');
      }
    }
    if (r.ok && (!best || r.ms < best.ms)) {
      best = r;
    }
  }

  if (best) {
    setMirror(best.key);
    if (note) {
      note.textContent = `已自动切换最快线路：${MIRRORS[best.key].label} (${best.ms}ms)`;
    }
  } else if (note) {
    note.textContent = '当前网络环境受限，可手动尝试其他线路或 GitHub 直连';
  }

  btn.disabled = false;
  btn.textContent = '测速优选线路';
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
  document.getElementById('mirror-picker')?.addEventListener('click', (event) => {
    const btn = event.target.closest('.mirror-btn');
    if (!btn || !btn.dataset.mirror) return;
    setMirror(btn.dataset.mirror);
  });

  document.getElementById('probe-mirrors-btn')?.addEventListener('click', runMirrorProbe);
}

function initCopyButtons() {
  document.querySelectorAll('.copy-btn').forEach((btn) => {
    let resetTimer = null;
    btn.addEventListener('click', async () => {
      const targetId = btn.dataset.copyTarget;
      const assetKey = targetId === 'setup-sha256' ? 'setup' : 'portable';
      const sha = releaseData.assets[assetKey]?.sha256;
      if (!sha) return;

      try {
        await navigator.clipboard.writeText(sha);
        btn.dataset.copied = 'true';
        btn.textContent = '已复制';
        clearTimeout(resetTimer);
        resetTimer = setTimeout(() => {
          delete btn.dataset.copied;
          btn.textContent = '复制校验码';
        }, 2500);
      } catch {}
    });
  });
}

function initScreenTabs() {
  const tabs = Array.from(document.querySelectorAll('.screen-tab'));
  const img = document.getElementById('showcase-img');
  const title = document.getElementById('showcase-title');
  const desc = document.getElementById('showcase-desc');
  const points = document.getElementById('showcase-points');
  const panel = document.getElementById('screen-panel');
  if (!tabs.length || !img || !title || !desc || !points || !panel) return;

  function selectTab(tab, focus = false) {
    const key = tab.dataset.screen;
    const item = SCREENS[key];
    if (!item) return;

    for (const t of tabs) {
      const selected = t === tab;
      t.setAttribute('aria-selected', String(selected));
      t.tabIndex = selected ? 0 : -1;
    }

    img.src = item.src;
    img.alt = item.alt;
    title.textContent = item.title;
    desc.textContent = item.desc;
    panel.setAttribute('aria-labelledby', tab.id);

    points.replaceChildren(
      ...item.points.map(([head, body]) => {
        const li = document.createElement('li');
        const strong = document.createElement('strong');
        strong.textContent = head;
        const span = document.createElement('span');
        span.textContent = body;
        li.append(strong, span);
        return li;
      }),
    );

    if (focus) tab.focus();
  }

  tabs.forEach((tab, idx) => {
    tab.tabIndex = tab.getAttribute('aria-selected') === 'true' ? 0 : -1;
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
}

/* Two-state dark mode toggle following Modern Web Guidance (<meta name="color-scheme"> + OS revert) */
function initThemeToggle() {
  const meta = document.querySelector('meta[name="color-scheme"]');
  const btn = document.getElementById('theme-toggle');
  if (!meta || !btn) return;

  const systemScheme = () =>
    window.matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';

  const currentRenderedScheme = () => {
    if (meta.content === 'dark' || meta.content === 'light') return meta.content;
    return systemScheme();
  };

  btn.addEventListener('click', () => {
    const target = currentRenderedScheme() === 'dark' ? 'light' : 'dark';
    const sys = systemScheme();
    if (target === sys) {
      meta.content = 'light dark';
      try {
        localStorage.removeItem('color-scheme');
      } catch {}
    } else {
      meta.content = target;
      try {
        localStorage.setItem('color-scheme', target);
      } catch {}
    }
  });

  window.addEventListener('storage', (e) => {
    if (e.key !== 'color-scheme') return;
    meta.content =
      e.newValue === 'light' || e.newValue === 'dark' ? e.newValue : 'light dark';
  });
}

function initReveals() {
  const els = document.querySelectorAll('.reveal');
  if (!els.length) return;
  if (
    window.matchMedia('(prefers-reduced-motion: reduce)').matches ||
    !('IntersectionObserver' in window)
  ) {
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
initScreenTabs();
initThemeToggle();
initReveals();
loadBundledRelease().then(refreshFromGitHubRelease);
