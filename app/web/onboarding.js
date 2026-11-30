(function(){
const l10n=(parts,...values)=>globalThis.RoomyI18n ? globalThis.RoomyI18n.msg(parts,...values) : Array.isArray(parts) ? parts.map((part,index)=>part+(index<values.length?String(values[index]):'')).join('') : parts;
/* 首次使用引导：欢迎弹窗 + 四步真实目标圈选。
   只读写 localStorage 里的标记；不调用原生接口、不申请权限、不改变扫描范围、
   勾选、保护清单或清理状态，也不自动点击任何真实按钮。 */
(function (root, factory) {
  'use strict';
  const api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  else root.Onboarding = api;
})(typeof globalThis !== 'undefined' ? globalThis : this, function () {
  'use strict';

  const KEY = 'roomy.onboarding.spotlight.v2';
  // 旧版非模态卡片只留一个迁移入口：读过旧标记的人本次看一次新版欢迎，之后不再重弹
  const LEGACY_KEY = 'roomy.onboarding.first-run.v1';

  // 四步短说明：扫描、可清理值、清理按钮、设置。每步都能跳过。
  const STEPS = Object.freeze([
    Object.freeze({ id: 'scan', target: 'scan', title: l10n('先扫描'),
      text: l10n('扫描会读取缓存和构建产物的大小、位置，也会读少量配置判断哪些能安全重建；不会自动删除任何文件。') }),
    Object.freeze({ id: 'available', target: 'available', title: l10n('看可清理的量'),
      text: l10n('这里显示这次扫描判断可以放心清理的空间；移入废纸篓后，还要清空废纸篓才会真正释放。') }),
    Object.freeze({ id: 'run', target: 'run', title: l10n('再确认清理'),
      text: l10n('选好项目后点这里。确认面板会列出要处理的内容，移入废纸篓的还能找回。') }),
    Object.freeze({ id: 'settings', target: 'settings', title: l10n('定时扫描与容量提醒'),
      text: l10n('设置里可以按时间扫描，结果仍由你确认后才删除；容量不足只提醒，不会自动清理。') })
  ]);

  const WELCOME = Object.freeze({ title: l10n('欢迎使用腾地儿'),
    text: l10n('先扫描看清可以腾出的空间，确认后再清理。确认前不会删除文件。') });
  const PANELS = ['onboardingPanelTop', 'onboardingPanelBottom', 'onboardingPanelLeft', 'onboardingPanelRight'];
  const EDGE = 12, GAP = 14, PAD = 6;

  function create(options) {
    const opts = options || {};
    const doc = opts.document || null;
    const storage = opts.storage || null;
    const externalKeyboard = opts.externalKeyboard === true;
    const win = opts.window || (typeof window !== 'undefined' ? window : null);
    const state = { open: false, index: -1, mode: 'first-run', done: false, how: '', error: '',
      fallback: false, rect: null };
    let keyBound = false;
    let reflowBound = false;
    let previousInert = null;
    let previousFocus = null;

    function el(id) { return doc && typeof doc.getElementById === 'function' ? doc.getElementById(id) : null; }
    function setText(id, value) { const node = el(id); if (node) node.textContent = value; }
    function setHidden(id, value) { const node = el(id); if (node) node.hidden = value; }
    function hide() { setHidden('onboarding', true); }
    function style(node, props) { if (!node) return; if (!node.style) node.style = {}; Object.assign(node.style, props); }
    function toggleClass(node, name, on) {
      if (!node) return;
      if (node.classList && typeof node.classList.toggle === 'function') node.classList.toggle(name, !!on);
    }
    function hasClass(node, name) {
      return !!(node && node.classList && typeof node.classList.contains === 'function' && node.classList.contains(name));
    }

    // ---- 持久化：读不到当作没看过，存不下只在本次会话记住，不拦人 ----
    function readRecord(key) {
      if (!storage || typeof storage.getItem !== 'function') return null;
      try {
        const raw = storage.getItem(key);
        return raw ? JSON.parse(raw) : null;
      } catch (error) { state.error = l10n('读不到引导记录'); return null; }
    }
    function persist(how) {
      if (!storage || typeof storage.setItem !== 'function') return;
      try { storage.setItem(KEY, JSON.stringify({ done: true, how, at: new Date().toISOString(), version: 2 })); }
      catch (error) { state.error = l10n('引导记录没存下来'); }
    }
    function readDone() {
      const current = readRecord(KEY);
      if (current && current.done) return true;
      // 旧版看过的人：新版欢迎展示这一次，同时落 v2 标记，避免每次启动都重弹
      const legacy = readRecord(LEGACY_KEY);
      if (legacy && legacy.done) { persist('migrated'); return false; }
      return false;
    }
    function writeDone(how) {
      state.done = true; state.how = how;
      persist(how);
    }

    // ---- 可见性与几何 ----
    function laidOut(node) {
      if (!node || node.hidden) return false;
      // 祖先隐藏时即使量不到布局也不能当可见（设置页收起后重看入口就属于这种情况）
      for (let parent = node.parentElement; parent; parent = parent.parentElement) {
        if (parent.hidden) return false;
      }
      if (typeof node.getClientRects === 'function') {
        try { const rects = node.getClientRects(); if (rects && rects.length === 0) return false; }
        catch (error) { /* 量不到就按可见处理 */ }
      }
      return true;
    }
    function visible(node) { return laidOut(node) && !node.disabled; }
    function rectOf(node) {
      if (!laidOut(node) || typeof node.getBoundingClientRect !== 'function') return null;
      try {
        const r = node.getBoundingClientRect();
        if (!r || (!r.width && !r.height)) return null;
        return { x: r.left, y: r.top, w: r.width, h: r.height };
      } catch (error) { return null; }
    }
    function viewport() {
      const de = doc && doc.documentElement;
      const w = (de && de.clientWidth) || (win && win.innerWidth) || 0;
      const h = (de && de.clientHeight) || (win && win.innerHeight) || 0;
      return { w, h };
    }
    function intersects(r, vp) {
      return !!r && vp.w > 0 && vp.h > 0 && r.x < vp.w && r.y < vp.h && r.x + r.w > 0 && r.y + r.h > 0;
    }
    function clamp(value, min, max) { return Math.min(Math.max(min, value), Math.max(min, max)); }

    // ---- 目标：用真实元素，不复制按钮 DOM ----
    function targetFor(step) {
      if (typeof opts.targetFor === 'function') {
        try { return opts.targetFor(step); } catch (error) { return null; }
      }
      if (!doc) return null;
      if (step.id === 'scan') {
        // 首启还没选范围时，真实入口是邀请里的选择按钮；已选过范围则是主页重扫
        const invite = el('rootInviteChoose');
        if (laidOut(invite)) return invite;
        return el('homeRefresh');
      }
      if (step.id === 'available') {
        const value = el('homeAvailable');
        return value && value.parentElement ? value.parentElement : value;
      }
      if (step.id === 'run') return el('homeRun');
      if (step.id === 'settings') {
        return typeof doc.querySelector === 'function' ? doc.querySelector('[data-view="settings"]') : null;
      }
      return null;
    }

    // ---- 布局：四块虚化面板留洞 + 单独边框环 + 透明拦截层 ----
    function clearSpotlight() {
      PANELS.forEach(id => setHidden(id, true));
      setHidden('onboardingRing', true);
      setHidden('onboardingVeil', false);
    }
    function placePanels(r, vp) {
      const x = clamp(r.x - PAD, 0, vp.w);
      const y = clamp(r.y - PAD, 0, vp.h);
      const right = clamp(r.x + r.w + PAD, 0, vp.w);
      const bottom = clamp(r.y + r.h + PAD, 0, vp.h);
      setHidden('onboardingVeil', true);
      setHidden('onboardingPanelTop', false);
      setHidden('onboardingPanelBottom', false);
      setHidden('onboardingPanelLeft', false);
      setHidden('onboardingPanelRight', false);
      setHidden('onboardingRing', false);
      style(el('onboardingPanelTop'), { left: '0px', top: '0px', width: vp.w + 'px', height: y + 'px' });
      style(el('onboardingPanelBottom'), { left: '0px', top: bottom + 'px', width: vp.w + 'px', height: Math.max(0, vp.h - bottom) + 'px' });
      style(el('onboardingPanelLeft'), { left: '0px', top: y + 'px', width: x + 'px', height: Math.max(0, bottom - y) + 'px' });
      style(el('onboardingPanelRight'), { left: right + 'px', top: y + 'px', width: Math.max(0, vp.w - right) + 'px', height: Math.max(0, bottom - y) + 'px' });
      style(el('onboardingRing'), { left: x + 'px', top: y + 'px', width: Math.max(0, right - x) + 'px', height: Math.max(0, bottom - y) + 'px' });
    }
    function cardSize() {
      const node = el('onboardingCard');
      if (node && typeof node.getBoundingClientRect === 'function') {
        try {
          const r = node.getBoundingClientRect();
          if (r && r.width && r.height) return { w: r.width, h: r.height };
        } catch (error) { /* 用保守尺寸 */ }
      }
      return { w: 340, h: 190 };
    }
    function centerCard() {
      style(el('onboardingCard'), { left: '', top: '', transform: '' });
      toggleClass(el('onboardingCard'), 'is-spot', false);
      toggleClass(el('onboardingCard'), 'is-covering', false);
    }
    function placeCard(r, vp) {
      if (!r) { centerCard(); return; }
      const size = cardSize();
      const maxLeft = Math.max(EDGE, vp.w - EDGE - size.w);
      const maxTop = Math.max(EDGE, vp.h - EDGE - size.h);
      const below = r.y + r.h + GAP;
      const above = r.y - GAP - size.h;
      let left, top, placed = false;
      // 先上下，再左右；任何一侧放得下都保证卡片不压住目标
      if (below + size.h <= vp.h - EDGE) {
        top = below; left = clamp(r.x + r.w / 2 - size.w / 2, EDGE, maxLeft); placed = true;
      } else if (above >= EDGE) {
        top = above; left = clamp(r.x + r.w / 2 - size.w / 2, EDGE, maxLeft); placed = true;
      } else if (r.x + r.w + GAP + size.w <= vp.w - EDGE) {
        left = r.x + r.w + GAP; top = clamp(r.y + r.h / 2 - size.h / 2, EDGE, maxTop); placed = true;
      } else if (r.x - GAP - size.w >= EDGE) {
        left = r.x - GAP - size.w; top = clamp(r.y + r.h / 2 - size.h / 2, EDGE, maxTop); placed = true;
      } else {
        // 四周都没有完整空间：退回居中提示，保证不越界；圈选仍是真实目标
        left = clamp((vp.w - size.w) / 2, EDGE, maxLeft);
        top = clamp((vp.h - size.h) / 2, EDGE, maxTop);
      }
      style(el('onboardingCard'), { left: left + 'px', top: top + 'px', transform: 'none' });
      toggleClass(el('onboardingCard'), 'is-spot', true);
      toggleClass(el('onboardingCard'), 'is-covering', !placed);
    }

    function layout(allowScroll) {
      if (!state.open) return;
      const overlay = el('onboarding');
      if (state.index < 0) {   // 欢迎弹窗：整屏虚化，卡片居中
        state.fallback = false; state.rect = null;
        toggleClass(overlay, 'is-welcome', true);
        toggleClass(overlay, 'is-fallback', false);
        clearSpotlight();
        centerCard();
        return;
      }
      toggleClass(overlay, 'is-welcome', false);
      const step = STEPS[state.index];
      const target = targetFor(step);
      const vp = viewport();
      let r = rectOf(target);
      // 目标整个在视口外：进入这一步时先安全滚到可见处，滚不动就明确居中提示
      if (r && !intersects(r, vp) && allowScroll && target && typeof target.scrollIntoView === 'function' && vp.w > 0 && vp.h > 0) {
        try { target.scrollIntoView({ block: 'center', inline: 'center' }); } catch (error) { /* 滚不动就降级 */ }
        r = rectOf(target);
      }
      if (r && !intersects(r, vp)) r = null;
      state.rect = r;
      state.fallback = !r;
      toggleClass(overlay, 'is-fallback', !r);
      if (!r) {   // 目标隐藏或缺失：不造假值，整屏虚化并在中间说明
        clearSpotlight();
        centerCard();
        return;
      }
      placePanels(r, vp);
      placeCard(r, vp);
    }

    // ---- 背景 inert 与焦点 ----
    function background() {
      if (typeof opts.background === 'function') {
        try { return opts.background() || []; } catch (error) { return []; }
      }
      return ['appSidebar', 'appMain'].map(el).filter(Boolean);
    }
    function setInert(on) {
      if (on) {
        const list = background();
        previousInert = list.map(node => ({ node, value: !!node.inert }));
        list.forEach(node => { node.inert = true; });
      } else if (previousInert) {
        previousInert.forEach(({ node, value }) => { node.inert = value; });
        previousInert = null;
      }
    }
    function insideOverlay(node) {
      const overlay = el('onboarding');
      if (!node) return false;
      if (overlay && typeof overlay.contains === 'function') return overlay.contains(node);
      return node === overlay || !!(node.dataset && node.dataset.onboardingAction);
    }
    function focusables() {
      const card = el('onboardingCard');
      if (card && typeof card.querySelectorAll === 'function') {
        try {
          const found = card.querySelectorAll('button:not([disabled])');
          if (found && found.length) return Array.prototype.filter.call(found, node => visible(node));
        } catch (error) { /* 退回按 id 找 */ }
      }
      return ['onboardingSkip', 'onboardingPrev', 'onboardingNext'].map(el).filter(node => visible(node));
    }
    function focusFirst() {
      const next = el('onboardingNext');
      if (visible(next) && typeof next.focus === 'function') { next.focus(); return; }
      const list = focusables();
      if (list.length && typeof list[0].focus === 'function') list[0].focus();
    }
    function restoreFocus(how) {
      const previous = previousFocus;
      previousFocus = null;
      if (visible(previous) && !insideOverlay(previous)) { previous.focus(); return; }
      let target = null;
      if (typeof opts.focusAfter === 'function') {
        try {
          const candidate = opts.focusAfter({ how, mode: state.mode });
          if (visible(candidate)) target = candidate;
        } catch (error) { target = null; }
      }
      // 设置页已经切走时，重看入口在隐藏页面里，不能把焦点送回去
      if (!visible(target)) target = visible(el('onboardingReplay')) ? el('onboardingReplay') : null;
      if (!visible(target)) { const run = el('homeRun'); if (visible(run)) target = run; }
      if (!visible(target) && doc && typeof doc.querySelector === 'function') {
        const nav = doc.querySelector('.workspace-nav [aria-selected="true"]');
        if (visible(nav)) target = nav;
      }
      if (target && typeof target.focus === 'function') target.focus();
    }

    // ---- 渲染 ----
    function render() {
      const welcome = state.index < 0;
      const step = welcome ? null : STEPS[state.index] || STEPS[0];
      const overlay = el('onboarding');
      if (overlay) overlay.hidden = !state.open;
      toggleClass(overlay, 'is-welcome', welcome);
      toggleClass(overlay, 'is-fallback', state.fallback && !welcome);
      setText('onboardingCount', welcome ? '' : l10n`第 ${state.index + 1} 步，共 ${STEPS.length} 步`);
      setText('onboardingTitle', welcome ? WELCOME.title : step.title);
      setText('onboardingText', welcome ? WELCOME.text : step.text);
      const prev = el('onboardingPrev');
      if (prev) { prev.hidden = welcome || state.index === 0; prev.disabled = welcome || state.index === 0; }
      const next = el('onboardingNext');
      if (next) next.textContent = welcome ? l10n('开始引导') : state.index === STEPS.length - 1 ? l10n('完成') : l10n('下一步');
      const skip = el('onboardingSkip');
      if (skip) skip.textContent = l10n('跳过');
    }

    function reflow() { layout(false); }
    function bindReflow() {
      if (reflowBound) return;
      reflowBound = true;
      if (win && typeof win.addEventListener === 'function') {
        win.addEventListener('resize', reflow);
        win.addEventListener('scroll', reflow, true);
      }
      if (doc && typeof doc.addEventListener === 'function') doc.addEventListener('scroll', reflow, true);
    }
    function unbindReflow() {
      if (!reflowBound) return;
      reflowBound = false;
      if (win && typeof win.removeEventListener === 'function') {
        win.removeEventListener('resize', reflow);
        win.removeEventListener('scroll', reflow, true);
      }
      if (doc && typeof doc.removeEventListener === 'function') doc.removeEventListener('scroll', reflow, true);
    }

    function notifyStep() {
      if (state.index < 0 || typeof opts.onStep !== 'function') return;
      try { opts.onStep(STEPS[state.index], { mode: state.mode }); } catch (error) { /* 导航回调出错不拦引导 */ }
    }

    function show(mode, index) {
      state.mode = mode;
      state.index = typeof index === 'number' ? index : -1;
      state.open = true;
      state.fallback = false;
      state.rect = null;
      const active = doc && doc.activeElement;
      const usable = active && active !== doc.body && active !== doc.documentElement && !insideOverlay(active);
      previousFocus = usable ? active : null;
      setInert(true);
      bindReflow();
      render();
      layout();
      focusFirst();
      return true;
    }

    function finish(how) {
      if (!state.open) return;
      state.open = false;
      writeDone(how);
      render();
      unbindReflow();
      setInert(false);
      restoreFocus(how);
      if (typeof opts.onClose === 'function') {
        try { opts.onClose({ how, mode: state.mode }); } catch (error) { /* 关闭回调出错不影响收起 */ }
      }
    }

    // Tab/ShiftTab 在弹窗内循环；Escape 等同跳过，但已有清理 sheet/drawer 时让给页面
    function handleKey(event) {
      if (!state.open || !event) return false;
      // 已有 sheet/drawer 等更高优先级面板：Escape 和 Tab 都先让给它，引导不抢焦点
      if (typeof opts.isModalOpen === 'function' && opts.isModalOpen()) return false;
      if (event.key === 'Escape') {
        if (typeof event.preventDefault === 'function') event.preventDefault();
        finish('escape');
        return true;
      }
      if (event.key !== 'Tab') return false;
      const list = focusables();
      if (!list.length) {
        const card = el('onboardingCard');
        if (card && typeof card.focus === 'function') card.focus();
        if (typeof event.preventDefault === 'function') event.preventDefault();
        return true;
      }
      const active = doc && doc.activeElement;
      let index = list.indexOf(active);
      if (index < 0) index = event.shiftKey ? 0 : -1;
      const nextIndex = event.shiftKey
        ? (index <= 0 ? list.length - 1 : index - 1)
        : (index >= list.length - 1 ? 0 : index + 1);
      if (typeof event.preventDefault === 'function') event.preventDefault();
      list[nextIndex].focus();
      return true;
    }

    function bind() {
      if (externalKeyboard || keyBound || !doc || typeof doc.addEventListener !== 'function') return;
      keyBound = true;
      doc.addEventListener('keydown', (event) => {
        if (!handleKey(event)) return;
        if (typeof event.preventDefault === 'function') event.preventDefault();
        if (typeof event.stopPropagation === 'function') event.stopPropagation();
      });
    }

    function start() {
      bind();
      if (state.open) return false;
      if (state.done || readDone()) { hide(); return false; }
      return show('first-run', -1);
    }
    function open() {
      bind();
      if (state.open) return false;
      return show('replay', -1);
    }
    function next() {
      if (!state.open) return false;
      if (state.index < 0) { state.index = 0; render(); notifyStep(); layout(true); focusFirst(); return true; }
      if (state.index >= STEPS.length - 1) { finish('complete'); return true; }
      state.index += 1; render(); notifyStep(); layout(true); focusFirst(); return true;
    }
    function back() {
      if (!state.open || state.index <= 0) return false;
      state.index -= 1; render(); notifyStep(); layout(true); focusFirst(); return true;
    }
    function skip(how) { if (!state.open) return false; finish(how || 'skip'); return true; }
    function complete() { if (!state.open) return false; finish('complete'); return true; }
    function escape() { return handleKey({ key: 'Escape', preventDefault() {} }); }

    return { state, start, open, next, back, skip, complete, escape, handleKey, layout, close: skip, render };
  }

  return { KEY, LEGACY_KEY, STEPS, WELCOME, create };
});

})();
