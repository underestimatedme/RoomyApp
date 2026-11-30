(function(){
const l10n=(parts,...values)=>globalThis.RoomyI18n ? globalThis.RoomyI18n.msg(parts,...values) : Array.isArray(parts) ? parts.map((part,index)=>part+(index<values.length?String(values[index]):'')).join('') : parts;
// 方块主页：把清理条目按档位或按文件夹画成方块拼图，或按档位排成看板（拖卡片换档）。
// 勾选状态不归这里管：页面每次通过 update 传进来，点选的结果通过 onSelectionChange 交回页面
// （方块和看板共用同一份）。换档也不在这里做：拖放只通过 onMove 交回页面。
// 这里只记自己的视图状态：homeView、arrange、zoom；homeView 和 arrange 记在 localStorage。
(function (root, factory) {
  const api = factory(root);
  if (typeof module === 'object' && module.exports) module.exports = api;
  if (root) root.HomeUI = api;
})(typeof window !== 'undefined' ? window : globalThis, function (root) {
  'use strict';

  const TIER_ORDER = ['obsolete', 'rebuildable', 'review', 'locked'];
  // tierTiles 与 childTiles 必须用同一个值："其余"的成员是按它重新算出来的
  const MIN_FRACTION = 0.004;
  const LOCK = '<svg class="lock" viewBox="0 0 16 16" aria-hidden="true"><rect x="3" y="7" width="10" height="7" rx="2"/><path d="M5.5 7V5a2.5 2.5 0 0 1 5 0v2" fill="none" stroke="currentColor" stroke-width="1.6"/></svg>';
  const ICONS = { obsolete: '✓', rebuildable: '＋', review: '！', locked: LOCK, unreadable: '⊘' };
  // 扫描阶段：状态词不超过 6 个字，详细的阶段文字放在悬停提示里
  const STEPS = ['discover', 'measure', 'assemble'];
  const svg = body => `<svg viewBox="0 0 16 16" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round">${body}</svg>`;
  const STAGE_LOOK = {
    discover: [l10n('发现'), svg('<circle cx="7" cy="7" r="4.5"/><path d="m10.5 10.5 3.5 3.5"/>')],
    measure: [l10n('统计'), svg('<path d="M3 13V8M8 13V3M13 13V6"/>')],
    assemble: [l10n('组装'), svg('<rect x="2.5" y="2.5" width="4.5" height="4.5" rx="1"/><rect x="9" y="2.5" width="4.5" height="4.5" rx="1"/><rect x="2.5" y="9" width="4.5" height="4.5" rx="1"/><rect x="9" y="9" width="4.5" height="4.5" rx="1"/>')],
  };
  const STORE_KEY = 'roomy.home';
  // 扫描进度下面的一句话：每个阶段在做什么
  const STAGE_DOING = { discover: l10n('查找缓存、构建产物和 worktree'), measure: l10n('统计每一项占多大'), assemble: l10n('核对哪些能放心删') };
  // 上一次完整扫描各阶段用了几秒（tail：组装完到清单出来），用来估还要多久；只存在这台机器的这个页面里
  const TIMES_KEY = 'roomy.scanTimes';
  // 执行结果的短状态在主页停留的时间
  const FLASH_MS = 4000;
  const FLASH_ICONS = {
    ok: svg('<path d="m3.5 8.5 3 3 6-7"/>'),
    warn: svg('<path d="M8 2.2 14.3 13H1.7z"/><path d="M8 6.4v3.2"/>'),
  };
  // 许可、试用一类的报错和权限无关，浮层里不引去开权限
  const LICENSE_ERROR = /许可|试用|license|trial/i;
  const PERMISSION_GUIDE = l10n('系统设置 → 隐私与安全性 → 完全磁盘访问权限');
  // 读不到的方块悬停时说明原因（点击才打开去开权限的浮层）
  const UNREADABLE_WHY = l10n('可能缺少完全磁盘访问权限');
  const stageDone = (stages, k) => !!(stages && stages[k] && stages[k].state === 'done');
  // 看板列里的小分组：清单条目的 category（CleanupCategories 的 key）→ 组名
  const CATEGORY_LABELS = { devcache: l10n('开发缓存'), deps: l10n('项目依赖与构建产物'), xcode: l10n('Xcode 与模拟器'), worktree: 'worktree',
    ai: l10n('AI 会话与模型'), docker: 'Docker', leftover: l10n('应用缓存与残留'), notice: l10n('需要留意'), other: l10n('其他') };
  // 详情里一次最多列多少项（锁住的依赖可能有几百个）
  const DETAIL_LIMIT = 200;
  function currentStage(stages) {
    return STEPS.find(k => stages && stages[k] && stages[k].state === 'running') || STEPS.find(k => !stageDone(stages, k)) || 'assemble';
  }
  // 环的长度跟着阶段走：发现、统计、组装各占三分之一，没有进度时也留一小段让它转起来
  function scanFraction(stages) {
    const done = STEPS.filter(k => stageDone(stages, k)).length;
    const running = STEPS.some(k => stages && stages[k] && stages[k].state === 'running');
    return Math.min(0.95, Math.max(0.12, (done + (running ? 0.5 : 0)) / STEPS.length));
  }
  function ringHtml(fraction, inner = '') {
    const c = 2 * Math.PI * 20;
    return `<svg class="ring" viewBox="0 0 48 48" aria-hidden="true"><circle class="ring-track" cx="24" cy="24" r="20"/>`
      + `<circle class="ring-arc" cx="24" cy="24" r="20" stroke-dasharray="${(c * fraction).toFixed(1)} ${c.toFixed(1)}"/></svg>${inner}`;
  }
  const esc = s => String(s ?? '').replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
  const px = n => `${Math.round(n * 10) / 10}px`;

  // 剩余时间的文字：没有上次的耗时就只说已经过了多久
  function etaText(remaining, elapsed) {
    if (remaining == null) return l10n`已用 ${Math.max(0, Math.round(elapsed))} 秒`;
    if (remaining <= 3) return l10n('马上就好');
    return remaining < 60 ? l10n`还要约 ${Math.ceil(remaining / 5) * 5} 秒` : l10n`还要约 ${Math.round(remaining / 60)} 分钟`;
  }

  function create({ document, native = null, core, tiles, onSelectionChange, onMove, layout, openPermissions, onScan = () => {}, storage, timers,
    clock = () => Date.now() } = {}) {
    const $ = id => document.getElementById(id);
    const layoutTreemap = layout || (root && root.RoomyCore && root.RoomyCore.layoutTreemap);
    const fmt = n => core.formatBytes(n);
    const tierName = key => (core.CLEANUP_TIERS.find(t => t.key === key) || {}).title || '';
    const tierPlain = key => (core.CLEANUP_TIERS.find(t => t.key === key) || {}).plain || '';
    // 记住的视图和排列：读不到、内容坏了、自相矛盾（看板只按档位排）都回到默认。localStorage 随时可能抛错
    function loadPrefs() {
      try {
        const saved = JSON.parse(storage.getItem(STORE_KEY));
        const arrange = saved && ['tier', 'folder'].includes(saved.arrange) ? saved.arrange : 'tier';
        const homeView = saved && ['tiles', 'board'].includes(saved.homeView) && arrange === 'tier' ? saved.homeView : 'tiles';
        return { homeView, arrange };
      } catch (err) { return { homeView: 'tiles', arrange: 'tier' }; }
    }
    function savePrefs() {
      try { storage.setItem(STORE_KEY, JSON.stringify({ homeView: state.homeView, arrange: state.arrange })); } catch (err) { /* 记不住也不影响使用 */ }
    }
    const state = { ...loadPrefs(), zoom: [], entries: [], checked: new Set(), frozen: false, movable: false,
      folder: null, request: 0, layer: new Map(), cards: new Map(), drag: null, status: {}, alertSource: null, flashTimer: null,
      // 看板详情：打开的那张卡片，和展开过的条目内容（id → { pending | error | children… }）
      detail: null, contents: new Map(), finderMenu: null,
      // 这次扫描的计时：开始时间、各阶段开始和组装完成的时间（毫秒）；scanTick 是每秒刷新文字的定时器
      scanClock: null, scanTick: null };
    const setTimer = (fn, ms) => (timers && timers.set ? timers.set(fn, ms) : root.setTimeout(fn, ms));
    const clearTimer = id => { if (timers && timers.clear) timers.clear(id); else root.clearTimeout(id); };
    const select = onSelectionChange || (next => { state.checked = next; render(); });
    const byId = () => new Map(state.entries.map(e => [e.id, e]));

    // Finder 入口只认真实绝对路径；子项名来自磁盘，拼之前再挡一次分隔符和 . / ..
    function validAbsPath(p) { return typeof p === 'string' && p.startsWith('/') && p.indexOf('\0') < 0; }
    function childPath(parent, name) {
      if (!validAbsPath(parent) || typeof name !== 'string' || !name || name === '.' || name === '..' || /[\/\0]/.test(name)) return null;
      return parent.endsWith('/') ? parent + name : parent + '/' + name;
    }
    function closeFinderMenu(focus) {
      if (!state.finderMenu) return;
      const returnPath = focus ? state.finderMenu.path : null;
      state.finderMenu = null;
      render();
      if (!returnPath) return;
      // 焦点回到同一路径的 Finder 按钮：不把路径拼进选择器，只比 dataset
      const box = $('homeDetail');
      if (!box || typeof box.querySelectorAll !== 'function') return;
      const buttons = box.querySelectorAll('[data-finder-reveal]');
      for (let i = 0; i < buttons.length; i++) {
        const b = buttons[i];
        if (b && b.dataset && b.dataset.finderReveal === returnPath && typeof b.focus === 'function') { b.focus(); return; }
      }
    }
    // 菜单是 position:fixed：先按鼠标位置画，再按实际尺寸把它推回视口内
    function clampFinderMenu() {
      const m = state.finderMenu;
      if (!m) return;
      const box = $('homeDetail');
      const menu = box && typeof box.querySelector === 'function' ? box.querySelector('[data-finder-menu]') : null;
      if (!menu) return;
      const el = document.documentElement;
      const vw = (el && el.clientWidth) || root.innerWidth || 0;
      const vh = (el && el.clientHeight) || root.innerHeight || 0;
      if (!vw || !vh) return;
      m.x = Math.max(0, Math.min(m.x, vw - (menu.offsetWidth || 0)));
      m.y = Math.max(0, Math.min(m.y, vh - (menu.offsetHeight || 0)));
      if (menu.style) { menu.style.left = `${m.x}px`; menu.style.top = `${m.y}px`; }
    }
    function openFinderMenu(path, ev) {
      if (!native || !validAbsPath(path)) return;
      const x = ev && Number.isFinite(ev.clientX) ? ev.clientX : 0, y = ev && Number.isFinite(ev.clientY) ? ev.clientY : 0;
      state.finderMenu = { path, x, y };
      render();
      clampFinderMenu();
      const box = $('homeDetail');
      const item = box && box.querySelector && box.querySelector('[data-finder-menu] [data-finder-reveal]');
      if (item && typeof item.focus === 'function') item.focus();
    }
    async function revealInFinder(path) {
      closeFinderMenu();
      if (!native || !validAbsPath(path)) return;
      try { await native.call('reveal', { path }); }
      catch (err) { flash('warn', l10n`在 Finder 中显示失败：${err && err.message ? err.message : l10n('位置可能已不存在')}`); }
    }
    function finderButton(path, label) {
      if (!native || !validAbsPath(path)) return '';
      return l10n`<button type="button" class="link dfinder" data-finder-reveal="${esc(path)}" aria-label="${esc(l10n`在 Finder 中显示 ${label || ''}`.trim())}" title="在 Finder 中显示">Finder</button>`;
    }
    function finderMenuHtml() {
      const m = state.finderMenu;
      if (!m) return '';
      return `<div class="finder-menu" data-finder-menu role="menu" style="left:${Math.max(0, m.x)}px;top:${Math.max(0, m.y)}px">`
        + l10n`<button type="button" role="menuitem" data-finder-reveal="${esc(m.path)}">在 Finder 中显示</button></div>`;
    }

    // 档位视图里 item/group/rest 用自己的档位色；文件夹视图里不认识的目录是中性灰，读不到的是带斜纹的灰
    function look(t) {
      if (t.kind === 'unreadable') return 'unreadable';
      if (t.kind === 'folder' || (t.kind === 'rest' && state.arrange === 'folder')) return 'folder';
      return TIER_ORDER.includes(t.tier) ? t.tier : 'locked';
    }
    function kindName(t) {
      if (t.kind === 'unreadable') return l10n('读不到');
      if (t.kind === 'folder' || (t.kind === 'rest' && state.arrange === 'folder')) return l10n('文件夹');
      return tierName(look(t));
    }

    // 文件夹视图的条目方块以当前清单为准（和档位视图一致）：条目不在了、受保护、不能选或不能删的画成灰色锁，
    // 其余用清单里的档位（换过档的以清单为准）；能不能选只看 CleanupCore.canPick（安全降级的也能单独点选）
    function checkFolderTile(t, entries) {
      if (t.kind !== 'item') return t;
      const e = entries.get(t.entryIds[0]);
      const tier = !e || e.userProtected || !e.selectable ? 'locked' : core.entryTier(e);
      const ok = !!e && core.canPick(e);
      return { ...t, tier, selectable: ok, selectableIds: ok ? t.entryIds.slice() : [],
        groupIds: e && core.canGroupPick(e) ? t.entryIds.slice() : [] };
    }

    // 点了有反应的方块：可选的条目；档位视图里非灰色的组和"其余"（放大）；文件夹视图里读不到的块和能进去的文件夹
    function active(t) {
      if (t.kind === 'item') return t.selectable;
      if (state.arrange === 'tier') return look(t) !== 'locked';
      return t.kind === 'unreadable' || (t.kind === 'folder' && t.drillable);
    }

    function currentPath() { return state.zoom.length ? state.zoom[state.zoom.length - 1] : '/'; }

    async function loadFolder() {
      const path = currentPath(), request = ++state.request;
      // 换了目录先转圈；同一目录刷新时旧方块留着，直到新的一层取回来
      if (!state.folder || state.folder.path !== path) state.folder = { path, pending: true, nodes: [] };
      render();
      let next;
      try {
        // 没有原生桥接（浏览器里看演示）：用内置的演示层级，保证文件夹视图有东西可看
        const r = native ? await native.call('cleanupFolders', { path }) : core.demoFolders(path);
        // 目录统计是按需的：pending 时带上这一代深度统计处在哪一步，页面据此说清楚在等什么。
        // "没有可统计的扫描"要用 outcome/hint 判断：作废和"还没扫描"的 phase 可能都是 expired
        const o = (r && r.overview) || {};
        const deep = o.outcome === 'noScan' || o.hint === l10n('先完成清理扫描') ? 'noScan' : String(o.phase || '');
        next = !r || r.pending
          ? { path, pending: true, nodes: [], deep, deepMessage: String(o.message || '') }
          : { path, nodes: r.nodes || [], total: r.total, parent: r.parent };
      } catch (err) { next = { path, nodes: [], error: err.message }; }
      if (request !== state.request) return;   // 已经换了目录或排序，丢掉晚到的结果
      state.folder = next;
      render();
    }

    // 等待中的说明：不永远转圈。没有新鲜扫描先说清楚要先扫描；失败或取消可以重试；其余是正在统计
    function folderPendingHtml(f) {
      const deep = (f && f.deep) || '', s = state.status;
      // 扫描中页面中央已经有进度环，这里不重复
      if (s.scanning) return '';
      const idle = s.cancelled || s.stale || s.fromCache;
      // 没有这一代扫描：给一条明确的扫描入口（代理首页那个受范围保护的重扫按钮），不只是干等
      if (deep === 'noScan') {
        return l10n`<div class="home-pending" role="status" aria-label="目录统计"><p class="home-pending-note">还没有这一代的目录统计。先完成清理扫描，再回来看文件夹。</p>${native ? l10n('<button type="button" class="link" data-folder-scan="1">先完成清理扫描</button>') : ''}</div>`;
      }
      // 取消、过期、缓存展示这些状态下原来的空白仍然保留（旧结果不会再有）
      if (idle) return '';
      const note = deep === 'failed' ? l10n('目录统计没有跑完，可以重试；也可以先按档位查看清理项。')
        : deep === 'expired' ? l10n('这次目录统计已取消，可以重试。')
        : l10n('目录统计中，可先按档位查看清理项。');
      const retry = (deep === 'failed' || deep === 'expired') && native
        ? l10n('<button type="button" class="link" data-folder-retry="1">重试统计</button>') : '';
      return l10n`<div class="home-pending" role="status" aria-label="目录统计">${ringHtml(0.28)}<p class="home-pending-note">${esc(note)}${retry}</p></div>`;
    }

    // 同一份清单里每个文件夹只算一次（悬停提示和重画都会再问）
    function folderShareOf(t) {
      if (state.shareFor !== state.entries) { state.shareFor = state.entries; state.shares = new Map(); }
      if (!state.shares.has(t.path)) state.shares.set(t.path, tiles.folderShare(state.entries, t.path));
      return state.shares.get(t.path);
    }

    function selectedOf(t) {
      const ids = new Set(t.entryIds);
      return tiles.selectedBytes(state.entries.filter(e => ids.has(e.id)), state.checked);
    }

    function tileHtml(r) {
      const t = r.node, w = r.width, h = r.height;
      state.layer.set(t.id, t);
      const color = look(t), sel = t.selectable ? tiles.selectionState(t, state.checked) : 'none';
      const size = sizeText(t);
      const inert = !active(t);
      const icon = ICONS[color] || '';
      const parts = [];
      if (icon && w >= 22 && h >= 22) parts.push(`<span class="tile-icon">${icon}</span>`);
      if (w >= 54 && h >= 34) parts.push(`<span class="tile-size">${esc(size)}</span>`);
      if (w >= 110 && h >= 70) parts.push(`<span class="tile-name">${esc(t.label)}</span>`);
      if (sel === 'some' && w >= 54 && h >= 52) parts.push(`<span class="tile-sel">⤓ ${esc(fmt(selectedOf(t)))}</span>`);
      // 文件夹方块：里面能腾出多少（放心清 + 可选清），画成从底部涨起来的水：水深 = 能腾出的占比，
      // 水里下层绿色是放心清、上层蓝色是可选清，水面有波浪
      const share = t.kind === 'folder' ? folderShareOf(t) : null;
      const free = share && share.more > 0 ? l10n`可腾 ${fmt(share.more)}` : '';
      let fill = '';
      if (free) {
        const pct = (n, of) => Math.min(100, Math.max(0, n / of * 100)).toFixed(1);
        fill = `;--free:${pct(share.more, Math.max(t.size, share.more))}%;--safe-in:${pct(share.safe, share.more)}%`;
        parts.unshift(`<span class="tile-water${share.optional > 0 ? '' : ' only-safe'}" aria-hidden="true"></span>`);
        if (w >= 74 && h >= 52) parts.push(`<span class="tile-free">${esc(free)}</span>`);
      }
      return `<button type="button" class="tile c-${color} k-${t.kind} s-${sel}${inert ? ' inert' : ''}${free ? ' has-free' : ''}" data-tile="${esc(t.id)}"`
        + ` aria-label="${esc(t.kind === 'unreadable' ? `${t.label} ${size}` : `${t.label} ${size} ${kindName(t)}${free ? ` ${free}` : ''}`)}"${t.kind === 'item' && t.selectable ? ` aria-pressed="${sel === 'all'}"` : ''}`
        + `${inert ? ' aria-disabled="true"' : ''} style="left:${px(r.x)};top:${px(r.y)};width:${px(w)};height:${px(h)}${fill}">${parts.join('')}</button>`;
    }

    // 读不到的块没有可信的大小：只写"读不到"
    const sizeText = t => (t.kind === 'unreadable' ? l10n('读不到') : fmt(t.size));

    // 读不到的目录原生给的大小是 0，会被布局丢掉：只在布局时给它一个最小面积（本层合计 × MIN_FRACTION）
    function weighUnreadable(list, total) {
      const sum = Math.max(Number(total) || 0, list.reduce((n, t) => n + (t.kind === 'unreadable' ? 0 : t.size), 0));
      const floor = sum > 0 ? sum * MIN_FRACTION : 1;
      return list.map(t => (t.kind === 'unreadable' && !(t.size >= floor) ? { ...t, size: floor } : t));
    }

    // 点了没反应的方块和卡片为什么不能选：已保护；否则依次用不能删的原因、分档原因、依据
    function entryWhy(e) {
      if (!e) return l10n('不在当前清单里');
      if (e.userProtected) return l10n('已保护');
      return e.lockReason || e.tierReason || e.evidence || '';
    }
    function whyNot(t, inert) {
      if (!inert) return '';
      if (t.kind === 'folder') return l10n('不在清单里，只能看大小');
      if (t.kind === 'rest' && state.arrange === 'folder') return l10n('零散的小目录，只能看大小');
      const entries = byId();
      return [...new Set(t.entryIds.map(id => entryWhy(entries.get(id))).filter(Boolean))].slice(0, 2).join(' · ');
    }

    // 一档（一列）的合计：按条目去重，嵌套的子项不重复计
    function tierBytes(list) {
      const ids = new Set(list.flatMap(t => t.entryIds));
      return core.dedupedBytes(state.entries.filter(e => ids.has(e.id)));
    }

    function laidOut(list, bounds, gap) {
      return layoutTreemap(list, bounds, gap).filter(r => r.width >= 1 && r.height >= 1).map(tileHtml).join('');
    }

    function renderTiles() {
      const box = $('homeTiles');
      const bounds = { x: 0, y: 0, width: box.clientWidth || 960, height: box.clientHeight || 540 };
      state.layer = new Map();
      let html = '';
      if (state.arrange === 'tier') {
        const opts = { minFraction: MIN_FRACTION };
        // 放大的那一组在重新扫描后没了：退回到还在的上一层
        while (state.zoom.length && !tiles.childTiles(state.entries, state.zoom[state.zoom.length - 1], opts).length) state.zoom.pop();
        if (state.zoom.length) {
          html = laidOut(tiles.childTiles(state.entries, state.zoom[state.zoom.length - 1], opts), bounds, 4);
        } else {
          // 两层布局：先按档位分区，再在区内排方块，同色的挨在一起
          const all = tiles.tierTiles(state.entries, opts);
          const blocks = TIER_ORDER.map(tier => {
            const items = all.filter(t => t.tier === tier);
            return { tier, items, size: tierBytes(items) };
          });
          html = layoutTreemap(blocks, bounds, 10).map(b => laidOut(b.node.items, b, 4)).join('');
        }
      } else {
        const f = state.folder;
        // 扫描中页面中央已经有进度环；取消或失败后的旧清单遍历不会再有结果，只留变暗的空白，不转圈
        if (!f || f.pending) html = folderPendingHtml(f);
        else if (f.error) html = '';   // 原因在顶栏的警示图标里
        else {
          const entries = byId();
          html = laidOut(weighUnreadable(tiles.folderTiles(f.nodes).map(t => checkFolderTile(t, entries)), f.total), bounds, 4);
        }
      }
      // 重画会换掉所有按钮：键盘焦点在某个方块上时，画完还给同一个方块
      const active = document.activeElement;
      const focused = active && active.dataset && typeof active.dataset.tile === 'string' ? active.dataset.tile : null;
      box.innerHTML = html;
      if (focused && typeof box.querySelector === 'function') {
        const again = box.querySelector(`[data-tile="${focused.replace(/["\\]/g, '\\$&')}"]`);
        if (again) again.focus();
      }
    }

    // ---- 看板：四列按档位，每个方块对应一张卡片（名字和大小），拖到别的列就是换档 ----
    const cardRows = t => { const ids = new Set(t.entryIds); return state.entries.filter(e => ids.has(e.id)); };
    // 能拖：现在允许换档、不在不能删档、里面至少有一项换得了（不能删和安全保留的原生也会拒绝）
    const canDrag = t => !!onMove && state.movable && t.tier !== 'locked' && core.tierMoveTargets(cardRows(t)).movable.length > 0;
    const canDropOn = tier => !!state.drag && state.movable && tier !== 'locked' && tier !== state.drag.tier;

    function cardHtml(t) {
      state.cards.set(t.id, t);
      const sel = t.selectable ? tiles.selectionState(t, state.checked) : 'none';
      const size = fmt(t.size), drag = canDrag(t), name = `${t.label} ${size} ${tierName(t.tier)}`;
      const why = whyNot(t, !t.selectable), title = why ? `${name} · ${why}` : name;
      const check = t.selectable
        ? `<input type="checkbox" data-check="${esc(t.id)}" aria-label="${esc(name)}"${sel === 'all' ? ' checked' : ''}${sel === 'some' ? ' data-mixed' : ''}${state.frozen ? ' disabled' : ''}>`
        : `<span class="kcard-mark" aria-hidden="true">${t.tier === 'locked' ? LOCK : ''}</span>`;
      return `<div class="kcard k-${t.kind} s-${sel}" data-card="${esc(t.id)}" role="group" aria-label="${esc(name)}" title="${esc(title)}" draggable="${drag}">`
        + `${check}<span class="kcard-name">${esc(t.label)}</span><span class="kcard-size">${esc(size)}</span></div>`;
    }

    function renderBoard() {
      if (state.drag) return;   // 拖动中重画会换掉被拖的卡片，等放下再画
      const box = $('homeBoard');
      state.cards = new Map();
      const html = tiles.boardColumns(state.entries, { minFraction: MIN_FRACTION }).map(({ tier, sections }) => {
        const name = tierName(tier), column = sections.flatMap(s => s.tiles);
        const body = sections.map(s => `<div class="bsec" data-section="${esc(s.category)}"><h4>${esc(CATEGORY_LABELS[s.category] || s.category)}</h4>`
          + `${s.tiles.map(cardHtml).join('')}</div>`).join('');
        return `<section class="bcol c-${tier}" data-column="${tier}" aria-label="${esc(name)}">`
          + `<header title="${esc(name)}"><span class="tile-icon">${ICONS[tier]}</span><span class="bcol-name">${esc(name)}</span><span class="bcol-size">${esc(fmt(tierBytes(column)))}</span></header>`
          + `<p class="bcol-why">${esc(tierPlain(tier))}</p>`
          + `<div class="bcol-body">${body}</div></section>`;
      }).join('');
      const active = document.activeElement;
      const focused = active && active.dataset && typeof active.dataset.check === 'string' ? active.dataset.check : null;
      box.innerHTML = html;
      if (typeof box.querySelectorAll === 'function') box.querySelectorAll('input[data-mixed]').forEach(i => { i.indeterminate = true; });
      if (focused && typeof box.querySelector === 'function') {
        const again = box.querySelector(`[data-check="${focused.replace(/["\\]/g, '\\$&')}"]`);
        if (again) again.focus();
      }
    }

    const cardFrom = ev => {
      const el = ev && ev.target && typeof ev.target.closest === 'function' ? ev.target.closest('[data-card]') : null;
      return el ? { el, tile: state.cards.get(el.dataset.card) || null } : { el: null, tile: null };
    };
    const columnFrom = ev => (ev && ev.target && typeof ev.target.closest === 'function' ? ev.target.closest('[data-column]') : null);
    const mark = (el, cls, on) => { if (el && el.classList) el.classList[on ? 'add' : 'remove'](cls); };

    // 勾选框：整张卡片勾上或取消；点卡片其他地方：打开详情，看里面每一项
    function onCardClick(ev) {
      const { tile: t } = cardFrom(ev);
      if (!t) return;
      const onCheck = ev.target && typeof ev.target.closest === 'function' && ev.target.closest('[data-check]');
      if (!onCheck) return openDetail(t);
      if (state.frozen || !t.selectable) return;
      if (t.kind === 'item') return select(tiles.toggleTile(t, state.checked), [t.entryIds[0]]);
      select(tiles.selectGroup(state.entries, t, state.checked, tiles.selectionState(t, state.checked) !== 'all'), t.selectableIds);
    }

    // ── 看板详情：一张卡片里的每一项（主文件夹）可以单独勾选；展开一项只看它下面谁占得多，不能单独勾
    function openDetail(t) {
      hideTip(); closePops();
      state.detail = { id: t.id, label: t.label, tier: t.tier, entryIds: t.entryIds.slice() };
      state.finderMenu = null;
      render();
      const close = $('homeDetail').querySelector && $('homeDetail').querySelector('[data-detail-close]');
      if (close && typeof close.focus === 'function') close.focus();
    }
    function closeDetail() { if (!state.detail) return; state.detail = null; state.finderMenu = null; render(); }
    function detailRows() {
      const ids = new Set(state.detail.entryIds);
      return state.entries.filter(e => ids.has(e.id)).sort((a, b) => (b.size || 0) - (a.size || 0));
    }
    function contentsHtml(e) {
      const c = state.contents.get(e.id);
      if (!c || c.open === false) return '';
      if (c.pending) return l10n('<div class="dkids"><p class="dnote">正在统计…</p></div>');
      if (c.error) return `<div class="dkids"><p class="dnote">${esc(c.error)}</p></div>`;
      const rows = c.children.map(k => {
        const p = childPath(e.path, k.name);
        return `<div class="dkid" data-detail-child="${esc(e.id)}" data-child-name="${esc(k.name)}"><span>${esc(k.name)}${k.isDir ? '/' : ''}</span>`
          + `<span>${esc(fmt(k.size))}</span>${finderButton(p, k.name)}</div>`;
      });
      if (c.moreCount > 0) rows.push(l10n`<div><span>其余 ${c.moreCount} 项</span><span>${esc(fmt(c.moreSize))}</span></div>`);
      return `<div class="dkids">${rows.join('') || l10n('<p class="dnote">空文件夹</p>')}</div>`;
    }
    function detailRowHtml(e) {
      const pick = core.canPick(e), on = state.checked.has(e.id) && pick;
      const check = pick
        ? `<input type="checkbox" data-detail-check="${esc(e.id)}" aria-label="${esc(e.title || e.id)}"${on ? ' checked' : ''}${state.frozen ? ' disabled' : ''}>`
        : `<span class="kcard-mark" aria-hidden="true">${LOCK}</span>`;
      const c = state.contents.get(e.id), open = !!c && c.open !== false;
      const expand = e.path && native
        ? `<button type="button" class="link dexpand" data-detail-open="${esc(e.id)}" aria-expanded="${open}">${open ? l10n('收起') : l10n('看里面')}</button>` : '';
      const why = entryWhy(e);
      return `<div class="drow${pick && !state.frozen ? ' pick' : ''}" data-detail-row="${esc(e.id)}">${check}<div class="dmain"><strong>${esc(e.title || e.id)}</strong>`
        + (e.path ? `<span class="path">${esc(e.path)}</span>` : '') + (why ? `<span class="dwhy">${esc(why)}</span>` : '')
        + `${contentsHtml(e)}</div><div class="dside"><span class="dsize">${esc(fmt(e.size || 0))}</span>${finderButton(e.path, e.title || e.id)}${expand}</div></div>`;
    }
    function renderDetail() {
      const box = $('homeDetail');
      if (state.detail && !state.entries.some(e => state.detail.entryIds.includes(e.id))) { state.detail = null; state.finderMenu = null; }   // 清单换了，这张卡片已经不在
      box.hidden = !state.detail;
      if (!state.detail) { state.finderMenu = null; box.innerHTML = ''; return; }
      const d = state.detail, rows = detailRows(), shown = rows.slice(0, DETAIL_LIMIT);
      box.setAttribute('aria-label', d.label);
      box.className = `home-detail c-${d.tier}`;
      box.innerHTML = `<div class="pop-head"><span class="tile-icon">${ICONS[d.tier] || ''}</span><strong>${esc(d.label)}</strong>`
        + l10n`<span class="dtier">${esc(tierName(d.tier))} · ${rows.length} 项</span><span class="dtotal">${esc(fmt(core.dedupedBytes(rows)))}</span>`
        + l10n`<button type="button" class="icon-btn" data-detail-close aria-label="关闭">✕</button></div>`
        + `<p class="bcol-why">${esc(tierPlain(d.tier))}</p>`
        + `<div class="dlist">${shown.map(detailRowHtml).join('')}`
        + (rows.length > shown.length ? l10n`<p class="dnote">还有 ${rows.length - shown.length} 项</p>` : '') + '</div>'
        + finderMenuHtml();
    }
    async function toggleContents(id) {
      const c = state.contents.get(id);
      if (c && !c.pending) { c.open = c.open === false; render(); return; }
      if (c || !native) return;
      state.contents.set(id, { pending: true });
      render();
      let next;
      try { next = { ...(await native.call('cleanupEntryContents', { id })), open: true }; }
      catch (err) { next = { error: err.message || l10n('统计失败'), open: true }; }
      if (state.contents.get(id) && state.contents.get(id).pending) { state.contents.set(id, next); render(); }
    }
    function onDetailClick(ev) {
      const at = s => (ev.target && typeof ev.target.closest === 'function' ? ev.target.closest(s) : null);
      if (at('[data-detail-close]')) return closeDetail();
      const reveal = at('[data-finder-reveal]');
      if (reveal) return revealInFinder(reveal.dataset.finderReveal);
      if (at('[data-finder-menu]')) return;
      // 菜单打开时，点外面只关菜单，不顺手勾选这一行
      if (state.finderMenu) return closeFinderMenu();
      const open = at('[data-detail-open]');
      if (open) return toggleContents(open.dataset.detailOpen);
      // 点一行的任何地方都等于点它的勾选框；展开的内容只读，选中文字（比如复制路径）也不算点
      const check = at('[data-detail-check]');
      const row = !check && !at('.dkids') && !selectingText() ? at('[data-detail-row]') : null;
      if (!(check || row) || state.frozen) return;
      const id = check ? check.dataset.detailCheck : row.dataset.detailRow, e = state.entries.find(x => x.id === id);
      if (!e || !core.canPick(e)) return;
      const next = new Set(state.checked);
      if (next.has(id)) next.delete(id); else next.add(id);
      select(next, [id]);
    }
    // 右键只弹 Finder 菜单，不切换勾选；子项用真实名字拼绝对路径，拼不出来就不弹
    function onDetailContext(ev) {
      const at = s => (ev.target && typeof ev.target.closest === 'function' ? ev.target.closest(s) : null);
      let path = null;
      const child = at('[data-detail-child]');
      if (child) {
        const e = state.entries.find(x => x.id === child.dataset.detailChild);
        path = e ? childPath(e.path, child.dataset.childName) : null;
      } else {
        const row = at('[data-detail-row]');
        const e = row ? state.entries.find(x => x.id === row.dataset.detailRow) : null;
        path = e && validAbsPath(e.path) ? e.path : null;
      }
      if (!path) return;
      if (typeof ev.preventDefault === 'function') ev.preventDefault();
      if (typeof ev.stopPropagation === 'function') ev.stopPropagation();
      openFinderMenu(path, ev);
    }
    function selectingText() {
      const s = root && typeof root.getSelection === 'function' ? root.getSelection() : null;
      return !!s && !s.isCollapsed;
    }
    function onDragStart(ev) {
      const { el, tile: t } = cardFrom(ev);
      if (!t || !canDrag(t)) { if (ev && typeof ev.preventDefault === 'function') ev.preventDefault(); return; }
      state.drag = { id: t.id, tier: t.tier, rows: cardRows(t) };
      if (ev.dataTransfer) { ev.dataTransfer.effectAllowed = 'move'; try { ev.dataTransfer.setData('text/plain', t.id); } catch (err) { /* 只是让浏览器认这是一次拖动 */ } }
      mark(el, 'dragging', true);
    }
    function endDrag() {
      if (!state.drag) return;
      state.drag = null;
      const box = $('homeBoard');
      if (typeof box.querySelectorAll === 'function') box.querySelectorAll('.drop-ok, .dragging').forEach(el => { mark(el, 'drop-ok', false); mark(el, 'dragging', false); });
      render();
    }
    function onDragOver(ev) {
      const col = columnFrom(ev);
      if (!col || !canDropOn(col.dataset.column)) return;   // 不接受：不取消默认行为，浏览器显示禁止
      ev.preventDefault();
      if (ev.dataTransfer) ev.dataTransfer.dropEffect = 'move';
      mark(col, 'drop-ok', true);
    }
    // 指针只是从列移到列里的卡片上也会触发 dragleave：这时高亮要留着，真的出了这一列才清
    function onDragLeave(ev) {
      const col = columnFrom(ev), to = ev && ev.relatedTarget;
      if (col && to && typeof col.contains === 'function' && col.contains(to)) return;
      mark(col, 'drop-ok', false);
    }
    function onDrop(ev) {
      const col = columnFrom(ev);
      if (!col || !canDropOn(col.dataset.column)) return;
      ev.preventDefault();
      const { rows } = state.drag, tier = col.dataset.column;
      endDrag();
      // 换档出错由页面自己提示；这里只保证拒绝掉的 promise 不变成未处理的错误
      Promise.resolve(onMove(rows, tier)).catch(() => {});
    }

    // 全选当前这一层：只算整组选择会带上的（groupIds，跳过安全降级的）
    function layerGroup() {
      const list = [...state.layer.values()];
      return { entryIds: list.flatMap(t => t.entryIds), selectableIds: list.flatMap(t => t.groupIds || []) };
    }

    function renderBar() {
      // 按钮上的图标由样式画（.home-run::before），文字只放大小
      const board = state.homeView === 'board', run = fmt(tiles.selectedBytes(state.entries, state.checked));
      for (const id of ['homeRun', 'homeRunTop']) { $(id).title = l10n`清理选中项 ${run}`; $(id).setAttribute('aria-label', l10n`清理选中项 ${run}`); }
      const { safe, more } = tiles.headlineBytes(state.entries);
      $('homeAvailable').textContent = fmt(safe);
      $('homeMore').hidden = !(more > 0);
      $('homeMore').textContent = more > 0 ? l10n`(+ 可选清理 ${fmt(more)})` : '';
      $('homeRun').textContent = run;
      $('homeRunTop').hidden = !board;   // 看板占满整个区域，腾出按钮在顶栏也放一个
      $('homeRunTop').textContent = run;
      $('homeBack').hidden = board || !state.zoom.length;
      const all = $('homeSelectAll');
      all.hidden = board || state.arrange !== 'tier' || !state.zoom.length;
      const group = layerGroup();
      const st = group.selectableIds.length ? tiles.selectionState(group, state.checked) : 'none';
      all.disabled = state.frozen || !group.selectableIds.length;
      all.setAttribute('aria-pressed', String(st === 'all'));
      all.className = `icon-btn s-${st}`;
      document.querySelectorAll('[data-arrange]').forEach(b => b.setAttribute('aria-pressed', String(b.dataset.arrange === state.arrange)));
      document.querySelectorAll('[data-home-view]').forEach(b => b.setAttribute('aria-pressed', String(b.dataset.homeView === state.homeView)));
    }

    // 警示图标的内容：扫描出错（errors）、保护规则读不了（protection）、文件夹统计失败、读不到的目录（多半缺完全磁盘访问权限）。
    // 去开权限的入口只给可能是权限问题的：读不到、统计失败、一般的扫描出错；许可类报错和保护规则读不了与权限无关
    function alertInfo() {
      const s = state.status, folderError = state.arrange === 'folder' && state.folder && state.folder.error;
      const scanErrors = s.errors || [], protection = s.protection ? [s.protection] : [];
      const reasons = [...scanErrors, ...protection, ...(folderError ? [folderError] : [])];
      const unreadable = s.unreadable;
      if (unreadable) reasons.push(l10n`有 ${unreadable.count} 处读不到，统计可能偏小`);
      if (!reasons.length) return null;
      const word = scanErrors.length || protection.length ? l10n('扫描出错') : folderError ? l10n('统计出错') : l10n('读不到');
      const permission = !!unreadable || !!folderError || scanErrors.some(e => !LICENSE_ERROR.test(e));
      return { word, reasons, permission, paths: unreadable ? unreadable.paths.slice(0, 5) : [] };
    }

    // 顶栏和方块区的状态：进度环（可取消）、变暗加刷新图标、警示图标、空状态；首屏只有图标和不超过 6 个字的状态词
    function renderStatus() {
      const s = state.status, scanning = !!s.scanning, cached = !!s.fromCache;
      const outdated = cached || (!!s.stale && !scanning), dim = cached || !!s.stale;
      const info = alertInfo(), stage = currentStage(s.stages);
      // 从没扫过（generation 0、清单为空）和"有清单但现在过期"是两回事：前者只是还没扫，不能说已过期
      const never = !scanning && !cached && !s.cancelled && !info && !(Number(s.generation) > 0 || s.scannedAt) && !state.entries.length;
      $('homeTiles').className = `home-tiles${dim ? ' dim' : ''}`;
      $('homeBoard').className = `home-board${dim ? ' dim' : ''}`;
      const scan = $('homeScan');
      scan.hidden = !scanning;
      scan.title = scanning ? core.stageText(s.stages) || l10n('正在扫描') : '';
      $('homeScanRing').innerHTML = scanning ? ringHtml(scanFraction(s.stages), `<span class="scan-icon" data-stage="${stage}">${STAGE_LOOK[stage][1]}</span>`) : '';
      trackScan(s, scanning, stage);
      // 页面上唯一的重新扫描入口：一直在；扫描中、执行中、取消还没返回时点不了
      const refresh = $('homeRefresh');
      refresh.disabled = scanning || !!s.refreshBlocked;
      const ago = cached ? core.cacheBanner(s.scannedAt, new Date()).replace(l10n('正在刷新'), scanning ? l10n('正在刷新') : l10n('仅供参考，请重新扫描')) : '';
      const scanLabel = scanning ? l10n('正在扫描') : never ? l10n('开始扫描') : l10n('重新扫描');
      $('homeRefreshLabel').textContent = scanLabel;
      refresh.title = ago || scanLabel;
      refresh.setAttribute('aria-label', ago ? `${scanLabel} · ${ago}` : scanLabel);
      refresh.setAttribute('aria-busy', String(scanning));
      $('homeStatusWord').textContent = scanning ? STAGE_LOOK[stage][0] : info ? info.word : cached ? l10n('上次结果') : s.cancelled ? l10n('已取消') : never ? l10n('尚未扫描') : outdated ? l10n('已过期') : '';
      const warn = $('homeAlertBtn');
      warn.hidden = !info;
      if (info) { warn.title = info.word; warn.setAttribute('aria-label', info.word); }
      // 没有什么可看的才显示空状态：不在扫描、没有错误、清单不是旧的
      $('homeEmpty').hidden = !(!scanning && !info && !dim && state.arrange === 'tier' && !state.entries.length);
      if (!$('homeAlert').hidden && state.alertSource === 'bar') { if (info) fillAlert(info); else closeAlert(); }
      renderHealth();
    }

    // ── 扫描进度文字："正在做什么 · 还要多久"。估计用上一次完整扫描各阶段的耗时，减去这次已经过去的
    function loadTimes() {
      try {
        const t = JSON.parse(storage.getItem(TIMES_KEY));
        return t && [...STEPS, 'tail'].every(k => Number.isFinite(t[k]) && t[k] >= 0) ? t : null;
      } catch (err) { return null; }
    }
    function saveTimes(t) { try { storage.setItem(TIMES_KEY, JSON.stringify(t)); } catch (err) { /* 记不住只是下次估不了 */ } }
    function remainingSeconds(stages, c, now) {
      const t = loadTimes();
      if (!t) return null;
      let left = 0;
      for (const k of STEPS) {
        if (stageDone(stages, k)) continue;
        const running = stages && stages[k] && stages[k].state === 'running';
        left += Math.max(0, t[k] - (running && c.at[k] ? (now - c.at[k]) / 1000 : 0));
      }
      left += Math.max(0, t.tail - (c.assembled ? (now - c.assembled) / 1000 : 0));
      return left;
    }
    function trackScan(s, scanning, stage) {
      const now = clock();
      if (!scanning) {
        const c = state.scanClock;
        // 一次完整扫描（没取消、三个阶段都有耗时）结束：记下各阶段用时，给下一次估计
        if (c && !s.cancelled && c.assembled && STEPS.every(k => stageDone(s.stages, k) && Number.isFinite(s.stages[k].seconds))) {
          const t = Object.fromEntries(STEPS.map(k => [k, s.stages[k].seconds]));
          t.tail = Math.max(0, (now - c.assembled) / 1000);
          saveTimes(t);
        }
        state.scanClock = null;
        if (state.scanTick) { clearTimer(state.scanTick); state.scanTick = null; }
        $('homeScanText').textContent = '';
        return;
      }
      const c = state.scanClock || (state.scanClock = { started: now, at: {}, assembled: null });
      for (const k of STEPS) if (s.stages && s.stages[k] && s.stages[k].state === 'running' && !c.at[k]) c.at[k] = now;
      if (stageDone(s.stages, 'assemble') && !c.assembled) c.assembled = now;
      const doing = stageDone(s.stages, 'assemble') ? l10n('整理清单') : STAGE_DOING[stage];
      $('homeScanText').textContent = `${doing} · ${etaText(remainingSeconds(s.stages, c, now), (now - c.started) / 1000)}`;
      // 每秒只刷新这一句，不重画方块
      if (!state.scanTick) state.scanTick = setTimer(() => { state.scanTick = null; if (state.status.scanning) trackScan(state.status, true, currentStage(state.status.stages)); }, 1000);
    }

    // 健康提醒：只读的发现。图标有提醒才带小红点；命令只是给人看和复制的文字，这里没有任何执行入口
    const healthList = () => (Array.isArray(state.status.health) ? state.status.health : []);
    function healthHtml(list) {
      return l10n`<div class="pop-head"><span class="pop-icon" aria-hidden="true">${FLASH_ICONS.warn}</span><strong>健康提醒</strong>`
        + l10n`<button type="button" class="icon-btn" data-health-close aria-label="关闭">✕</button></div>`
        + list.map(f => `<div class="health-item"><strong>${esc(f.title)}</strong>`
          + (f.detail ? `<p>${esc(f.detail)}</p>` : '') + (f.advice ? `<p>${esc(f.advice)}</p>` : '')
          + (f.command ? `<code class="cmd" tabindex="0">${esc(f.command)}</code>` : '') + `</div>`).join('');
    }
    function renderHealth() {
      const list = healthList(), btn = $('homeHealth'), pop = $('healthPop');
      btn.className = list.length ? 'icon-btn dot' : 'icon-btn';
      const label = list.length ? l10n`健康提醒 ${list.length}` : l10n('健康提醒');
      btn.title = label; btn.setAttribute('aria-label', label);
      if (pop.hidden) return;
      if (!list.length) { closeHealth(); return; }
      const html = healthHtml(list);
      if (pop.innerHTML !== html) pop.innerHTML = html;   // 没变就不重写，键盘焦点不会丢
    }
    function toggleHealth() {
      if (!$('healthPop').hidden) return closeHealth();
      const list = healthList();
      if (!list.length) return;
      closeAlert();
      $('healthPop').innerHTML = healthHtml(list);
      $('healthPop').hidden = false;
      $('homeHealth').setAttribute('aria-expanded', 'true');
    }
    function closeHealth() {
      $('healthPop').hidden = true;
      $('homeHealth').setAttribute('aria-expanded', 'false');
    }

    // 执行结果在主页只闪一个图标加大小（或失败数），几秒后自己收起；详细的文字在记录抽屉里
    function flash(tone, text) {
      const el = $('homeToast');
      if (state.flashTimer !== null) clearTimer(state.flashTimer);
      el.className = `home-toast ${tone === 'warn' ? 'warn' : 'ok'}`;
      el.innerHTML = `<span class="toast-icon" aria-hidden="true">${FLASH_ICONS[tone === 'warn' ? 'warn' : 'ok']}</span><span>${esc(text)}</span>`;
      el.hidden = false;
      const mine = state.flashTimer = setTimer(() => { if (state.flashTimer === mine) { state.flashTimer = null; el.hidden = true; } }, FLASH_MS);
    }

    function render() {
      const board = state.homeView === 'board';
      $('homeTiles').hidden = board;
      $('homeBoard').hidden = !board;
      if (board) renderBoard(); else { renderTiles(); state.detail = null; state.finderMenu = null; }
      renderDetail(); renderBar(); renderStatus();
    }

    function update({ entries = state.entries, checked = state.checked, frozen = false, movable = false, status = state.status } = {}) {
      const changed = entries !== state.entries;
      if (changed) state.contents = new Map();   // 新清单：展开过的内容可能已经变了，重新统计
      Object.assign(state, { entries, checked, frozen, movable, status });
      if (changed && state.arrange === 'folder') loadFolder();   // 清单换了，文件夹这一层的档位也要重取
      else render();
    }

    function tileFrom(ev) {
      const el = ev && ev.target && typeof ev.target.closest === 'function' ? ev.target.closest('[data-tile]') : null;
      return el ? state.layer.get(el.dataset.tile) || null : null;
    }

    function toggle(t) {
      if (state.frozen || t.kind !== 'item' || !t.selectable) return;
      select(tiles.toggleTile(t, state.checked), [t.entryIds[0]]);
    }

    function onClick(ev) {
      // 目录统计失败或取消后由用户主动重试：再请求一次（原生那边这一代还没结果就重开一次遍历）
      const retry = ev && ev.target && typeof ev.target.closest === 'function' ? ev.target.closest('[data-folder-retry]') : null;
      if (retry) return loadFolder();
      // 没有可统计的扫描：交给页面走它自己的重扫入口（受范围保护，不在这里直接扫描）
      const scan = ev && ev.target && typeof ev.target.closest === 'function' ? ev.target.closest('[data-folder-scan]') : null;
      if (scan) return onScan();
      const t = tileFrom(ev);
      if (!t || !active(t)) return;   // 灰色方块点了没有反应，只能悬停看
      if (t.kind === 'item') return toggle(t);
      if (t.kind === 'unreadable') return openAlert({ path: t.path });
      hideTip(); state.zoom.push(state.arrange === 'tier' ? t.id : t.path);
      if (state.arrange === 'folder') loadFolder(); else render();
    }

    // 右键整组选上：只选组内可选的，跳过不能删和安全降级的；再右键一次取消整组
    function onContext(ev) {
      const t = tileFrom(ev);
      if (!t) return;
      if (typeof ev.preventDefault === 'function') ev.preventDefault();
      if (state.frozen || state.arrange !== 'tier' || (t.kind !== 'group' && t.kind !== 'rest') || !t.selectable) return;
      select(tiles.selectGroup(state.entries, t, state.checked, tiles.selectionState(t, state.checked) !== 'all'), t.selectableIds);
    }

    function selectAll() {
      const group = layerGroup();
      if (state.frozen || !group.selectableIds.length) return;
      select(tiles.selectGroup(state.entries, group, state.checked, tiles.selectionState(group, state.checked) !== 'all'), group.selectableIds);
    }

    function back() {
      if (!state.zoom.length) return;
      hideTip(); state.zoom.pop();
      if (state.arrange === 'folder') loadFolder(); else render();
    }

    // 看板只按档位排：选"按文件夹"回到方块
    function setArrange(arrange) {
      if (!['tier', 'folder'].includes(arrange) || arrange === state.arrange) return;
      hideTip(); state.arrange = arrange; state.zoom = [];
      if (arrange === 'folder') state.homeView = 'tiles';
      savePrefs();
      if (arrange === 'folder') loadFolder(); else { state.request++; state.folder = null; render(); }
    }

    function setHomeView(view) {
      if (!['tiles', 'board'].includes(view) || view === state.homeView) return;
      hideTip(); state.homeView = view;
      if (view === 'board') {
        state.zoom = [];
        if (state.arrange === 'folder') { state.arrange = 'tier'; state.request++; state.folder = null; }
      }
      savePrefs(); render();
    }

    // 悬停提示：名字、大小、档位；点了没反应的再加原因，读不到的说明原因。
    // 文件夹视图的条目方块选的是整个条目：提示条目的名字和大小，再附上这个文件夹的路径
    function tipHtml(t) {
      const e = t.kind === 'item' && state.arrange === 'folder' ? byId().get(t.entryIds[0]) : null;
      const name = e ? e.title || t.label : t.label;
      const size = t.kind === 'unreadable' ? sizeText(t) : fmt(e && Number.isFinite(e.size) ? e.size : t.size);
      const why = t.kind === 'unreadable' ? UNREADABLE_WHY : whyNot(t, !active(t));
      const share = t.kind === 'folder' ? folderShareOf(t) : null;
      const split = share && (share.more > 0 || share.review > 0)
        ? [['obsolete', share.safe], ['rebuildable', share.optional], ['review', share.review]].filter(([, n]) => n > 0)
          .map(([k, n]) => `<span class="tip-tier c-${k}">${esc(tierName(k))} ${esc(fmt(n))}</span>`).join('') : '';
      return `<strong>${esc(name)}</strong><span class="tip-size">${esc(size)}</span>`
        + (t.kind === 'unreadable' ? '' : `<span class="tip-tier c-${look(t)}">${esc(kindName(t))}</span>`) + split
        + (why ? `<span class="tip-why">${esc(why)}</span>` : '')
        + (t.path && state.arrange === 'folder' ? `<span class="tip-path">${esc(t.path)}</span>` : '');
    }
    function placeTip(ev) {
      const tip = $('tileTip'), view = document.defaultView;
      if (!ev || !Number.isFinite(ev.clientX)) return;
      const right = view && ev.clientX > view.innerWidth - 300;
      tip.style.left = px(right ? ev.clientX - 294 : ev.clientX + 14);
      tip.style.top = px(ev.clientY + 16);
    }
    function showTip(ev) {
      const t = tileFrom(ev), tip = $('tileTip');
      if (!t) { hideTip(); return; }
      tip.innerHTML = tipHtml(t); tip.hidden = false; placeTip(ev);
    }
    function hideTip() { $('tileTip').hidden = true; }

    // 警示浮层：原因（和读不到的路径）加上去开权限的入口
    function fillAlert({ word, reasons = [], paths = [], permission = true }) {
      const box = $('homeAlert');
      box.setAttribute('aria-label', word);
      box.innerHTML = `<div class="pop-head"><span class="pop-icon" aria-hidden="true">⚠</span><strong>${esc(word)}</strong>`
        + l10n`<button type="button" class="icon-btn" data-alert-close aria-label="关闭">✕</button></div>`
        + reasons.map(r => `<p>${esc(r)}</p>`).join('') + paths.map(p => `<p class="path">${esc(p)}</p>`).join('')
        + (permission ? l10n`<p>${PERMISSION_GUIDE}</p><button type="button" class="primary" data-open-privacy>去开权限</button>` : '');
    }
    // 点了读不到的方块：只讲这一处
    function openAlert({ path } = {}) {
      closeHealth();
      fillAlert({ word: l10n('读不到'), paths: path ? [path] : [] });
      state.alertSource = 'tile';
      $('homeAlert').hidden = false;
    }
    function toggleAlert() {
      if (!$('homeAlert').hidden) return closeAlert();
      const info = alertInfo();
      if (!info) return;
      closeHealth();
      fillAlert(info);
      state.alertSource = 'bar';
      $('homeAlert').hidden = false;
    }
    function closeAlert() { $('homeAlert').hidden = true; state.alertSource = null; }
    async function permissions() {
      closeAlert();
      try {
        if (openPermissions) await openPermissions();
        else if (native) await native.call('maintenancePrivacySettings');
      } catch (err) { /* 打不开系统设置时引导文字仍在设置页 */ }
    }

    function closePops() { closeAlert(); closeHealth(); }

    // Escape：先关 Finder 菜单和浮层，再一层层退回
    function escape() {
      if (state.finderMenu) { closeFinderMenu(true); return true; }
      if (!$('healthPop').hidden) { closeHealth(); return true; }
      if (!$('homeAlert').hidden) { closeAlert(); return true; }
      if (state.detail) { closeDetail(); return true; }
      if (state.homeView === 'tiles' && state.zoom.length) { back(); return true; }
      return false;
    }

    const box = $('homeTiles');
    box.addEventListener('click', onClick);
    box.addEventListener('contextmenu', onContext);
    box.addEventListener('mouseover', showTip);
    box.addEventListener('mousemove', placeTip);
    box.addEventListener('mouseleave', hideTip);
    box.addEventListener('focusin', showTip);
    box.addEventListener('focusout', hideTip);
    $('homeBack').addEventListener('click', back);
    $('homeSelectAll').addEventListener('click', selectAll);
    $('homeArrange').addEventListener('click', ev => {
      const b = ev.target && ev.target.closest && ev.target.closest('[data-arrange]');
      if (b) setArrange(b.dataset.arrange);
    });
    $('homeViewSeg').addEventListener('click', ev => {
      const b = ev.target && ev.target.closest && ev.target.closest('[data-home-view]');
      if (b) setHomeView(b.dataset.homeView);
    });
    const board = $('homeBoard');
    board.addEventListener('click', onCardClick);
    board.addEventListener('dragstart', onDragStart);
    board.addEventListener('dragend', endDrag);
    board.addEventListener('dragover', onDragOver);
    board.addEventListener('dragleave', onDragLeave);
    board.addEventListener('drop', onDrop);
    $('homeDetail').addEventListener('click', onDetailClick);
    $('homeDetail').addEventListener('contextmenu', onDetailContext);
    if (document.addEventListener) document.addEventListener('pointerdown', ev => {
      if (!state.finderMenu) return;
      const t = ev.target;
      if (t && typeof t.closest === 'function' && t.closest('[data-finder-menu]')) return;
      closeFinderMenu();
    });
    $('homeAlertBtn').addEventListener('click', toggleAlert);
    $('homeHealth').addEventListener('click', toggleHealth);
    $('healthPop').addEventListener('click', ev => {
      if (ev.target && ev.target.closest && ev.target.closest('[data-health-close]')) closeHealth();
    });
    $('homeAlert').addEventListener('click', ev => {
      const at = s => ev.target && ev.target.closest && ev.target.closest(s);
      if (at('[data-open-privacy]')) permissions();
      else if (at('[data-alert-close]')) closeAlert();
    });
    if (native && typeof native.on === 'function') native.on('cleanupFoldersReady', () => { if (state.arrange === 'folder') loadFolder(); });
    const view = document.defaultView;
    if (view && typeof view.ResizeObserver === 'function') new view.ResizeObserver(() => { if (state.homeView === 'tiles') renderTiles(); }).observe(box);

    return { state, update, render, setArrange, setHomeView, back, openAlert, closeAlert, closePops, flash, escape, openDetail, closeDetail, MIN_FRACTION };
  }

  return { create, MIN_FRACTION };
});

})();
