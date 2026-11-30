(function(){
const l10n=(parts,...values)=>globalThis.RoomyI18n ? globalThis.RoomyI18n.msg(parts,...values) : Array.isArray(parts) ? parts.map((part,index)=>part+(index<values.length?String(values[index]):'')).join('') : parts;
// 清单界面的纯函数，浏览器和 node 测试共用。
(function (root) {
  'use strict';

  function formatBytes(n) {
    if (!n) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    let i = 0, v = n;
    while (v >= 1000 && i < units.length - 1) { v /= 1000; i++; }
    return i === 0 ? `${v} B` : `${v.toFixed(1)} ${units[i]}`;
  }

  // plain：看板每列顶上给普通用户看的一句大白话
  const CLEANUP_TIERS = [
    { key: 'obsolete', title: l10n('放心清'), blurb: l10n('已确认用不上；默认勾选，其中可能含无法恢复的项目'),
      plain: l10n('删了不会出问题，用到时程序会自己重新生成，已帮你勾好') },
    { key: 'rebuildable', title: l10n('可选清'), blurb: l10n('仍有用途；默认不选，重建可能耗时或下载'),
      plain: l10n('也能删，但下次用到时要等它重新下载或编译，需要你自己勾') },
    { key: 'review', title: l10n('确认后清'), blurb: l10n('请核实内容与影响；扫描项可能包含已列子项'),
      plain: l10n('可能还有用，比如聊天记录或某个版本的工具，删之前请逐项确认') },
    { key: 'locked', title: l10n('不能删'), blurb: l10n('正在使用或受保护，只列出原因，不可清理'),
      plain: l10n('正在使用、受保护或删了会丢东西，点开能看到原因') },
  ];

  function entryTier(entry) {
    return CLEANUP_TIERS.some(t => t.key === entry.tier) ? entry.tier : 'review';
  }

  // 唯一的一对选择规则，所有勾选、合并、计数、执行和确认面板都用它们：
  // canPick 单项能不能选（不能删档、已保护、原生说不可选的都不能）；
  // canGroupPick 整组 / 右键 / 全选能不能带上它：再跳过安全降级的项（它们只能单独点选，在确认面板里逐项确认）
  function canPick(e) {
    return !!e && !!e.selectable && entryTier(e) !== 'locked' && !e.userProtected;
  }
  function canGroupPick(e) {
    return canPick(e) && e.safetyHold !== true;
  }

  function isDefaultSelected(entry) {
    return canPick(entry) && entryTier(entry) === 'obsolete' && !!entry.defaultChecked;
  }

  function isLocated(e) {
    return Number.isFinite(e.size) && e.size > 0 && typeof e.path === 'string' && e.path.startsWith('/') &&
      !e.path.split('/').some(p => p === '.' || p === '..');
  }

  function normPath(path) { return path.replace(/\/+/g, '/').replace(/\/$/, '') || '/'; }

  // Rows with nested paths collapsed into their outermost ancestor. Same path twice keeps the larger row
  // (the first one on a tie). Rows without a usable string path are ignored.
  function outermostRows(rows) {
    const byPath = new Map();
    for (const e of rows) {
      if (typeof e.path !== 'string' || !e.path) continue;
      const path = normPath(e.path);
      const cur = byPath.get(path);
      if (!cur || e.size > cur.size) byPath.set(path, e);
    }
    const out = [];
    for (const [path, row] of byPath) {
      let parent = path;
      let covered = false;
      while (parent !== '/') {
        parent = parent.slice(0, parent.lastIndexOf('/')) || '/';
        if (byPath.has(parent)) { covered = true; break; }
      }
      if (!covered) out.push(row);
    }
    return out;
  }

  // Bytes of a set of located rows with nested paths counted once (under their outermost ancestor).
  function unionBytes(rows) {
    return outermostRows(rows).reduce((n, e) => n + e.size, 0);
  }

  // Headline "已验证可处理": A+B rows the user can run, nested paths counted once, size estimates left out.
  // Same 口径 as the acceptance "A+B verified" figure: located rows deduplicated by path (outermost row), rows
  // without a path (Docker objects) added on top.
  function verifiedBytes(entries, tiers = ['obsolete', 'rebuildable']) {
    return dedupedBytes(entries.filter(e => canPick(e) && !e.estimateIsApprox && tiers.includes(entryTier(e))));
  }

  // Bytes of any set of rows: located rows deduplicated under their outermost path, rows without a usable
  // path added on top, rows without a positive size ignored.
  function dedupedBytes(rows) {
    const sized = rows.filter(e => Number.isFinite(e.size) && e.size > 0);
    return unionBytes(sized.filter(isLocated)) + sized.filter(e => !isLocated(e)).reduce((n, e) => n + e.size, 0);
  }

  // 新出现的条目按 defaultChecked 勾选；用户已经见过的条目保持用户的选择
  function mergeChecked(entries, checked, known, touched = null) {
    const next = new Set();
    for (const entry of entries) {
      const manual = touched ? touched.has(entry.id) : known.has(entry.id);
      known.add(entry.id);
      if (!canPick(entry)) continue;
      if (manual ? checked.has(entry.id) : isDefaultSelected(entry)) next.add(entry.id);
    }
    return next;
  }

  // 换档的对象：不能删、已保护、安全保留的项不动（原生侧同样会拒绝）
  function tierMoveTargets(entries) {
    const movable = [], skipped = [];
    for (const e of entries) {
      (entryTier(e) === 'locked' || e.userProtected || e.safetyHold ? skipped : movable).push(e);
    }
    return { movable, skipped };
  }

  // 运行前确认：只统计会真正被执行的选中项（canPick）。
  // 可撤回的进废纸篓，不可撤回的永久删除；大小和腾出按钮同一口径：嵌套的子项算进最外层选中的上级
  // （按上级能不能撤回归类），没有路径的项单独加上。review 档的项（含安全降级的）要逐项勾选确认。
  function confirmationPlan(entries, checked) {
    const plan = { trashBytes: 0, permanentBytes: 0, approx: false, reviewItems: [] };
    const picked = entries.filter(e => checked.has(e.id) && canPick(e));
    const sized = picked.filter(e => Number.isFinite(e.size) && e.size > 0);
    const counted = [...outermostRows(sized.filter(isLocated)), ...sized.filter(e => !isLocated(e))];
    for (const e of counted) {
      if (e.reversible) plan.trashBytes += e.size; else plan.permanentBytes += e.size;
    }
    for (const e of picked) {
      if (e.estimateIsApprox) plan.approx = true;
      if (entryTier(e) === 'review') plan.reviewItems.push({ id: e.id, title: e.title, size: e.size || 0, reversible: !!e.reversible });
    }
    return plan;
  }

  function canConfirm(plan, acks) {
    return plan.reviewItems.every(i => acks.has(i.id) && (i.reversible || acks.has(`${i.id}:permanent`)));
  }

  function resultText(result) {
    const freed = l10n`磁盘实际多出 ${formatBytes(result.freed || 0)}`;
    const parts = [result.trashed ? l10n`已移到废纸篓 ${formatBytes(result.trashed)}（清空废纸篓后释放）` : '',
      result.permanent ? l10n`已永久删除 ${formatBytes(result.permanent)}` : '', freed].filter(Boolean);
    return parts.join(' · ');
  }

  function purgeLabel(pending) {
    if (!pending || !pending.count) return null;
    return l10n`永久删除腾地儿移进废纸篓的 ${pending.count} 项（${formatBytes(pending.size)}）`;
  }

  function purgeConfirmText(pending) {
    return l10n`永久删除由腾地儿移进废纸篓的 ${pending.count} 项（约 ${formatBytes(pending.size)}）？废纸篓里的其他东西不会动。此操作不可撤销。`;
  }

  const STAGES = [['discover', l10n('发现')], ['measure', l10n('统计大小')], ['assemble', l10n('组装')]];

  // "✓ 发现 3 秒 · ◌ 统计大小… · 组装"；全部完成后只说总用时（Task 6 扫描中状态用）
  function stageText(stages) {
    if (!stages || !Object.keys(stages).length) return '';
    if (STAGES.every(([k]) => stages[k] && stages[k].state === 'done')) {
      return l10n`扫描用时 ${Math.round(STAGES.reduce((sum, [k]) => sum + (stages[k].seconds || 0), 0))} 秒`;
    }
    return STAGES.map(([k, label]) => {
      const st = stages[k];
      if (!st) return label;
      if (st.state === 'running') return `◌ ${label}…`;
      return st.seconds >= 0.5 ? l10n`✓ ${label} ${Math.round(st.seconds)} 秒` : `✓ ${label}`;
    }).join(' · ');
  }

  // 缓存结果有多旧（Task 6 缓存状态用）
  function cacheBanner(scannedAt, now) {
    if (!scannedAt) return '';
    const minutes = Math.floor((now - new Date(scannedAt)) / 60000);
    const ago = minutes < 1 ? l10n('刚刚') : minutes < 60 ? l10n`${minutes} 分钟前`
      : minutes < 1440 ? l10n`${Math.floor(minutes / 60)} 小时前` : l10n`${Math.floor(minutes / 1440)} 天前`;
    return l10n`上次扫描于${ago === l10n('刚刚') ? '' : ' '}${ago} · 正在刷新`;
  }

  // 从缓存切到新结果：只有用户亲手动过的项沿用他的选择，其余按新结果的默认勾选
  function freshChecked(entries, checked, touched) {
    const next = new Set();
    for (const x of entries) {
      if (!canPick(x)) continue;
      if (touched.has(x.id) ? checked.has(x.id) : isDefaultSelected(x)) next.add(x.id);
    }
    return next;
  }

  // 收到一份清单要不要用、用了之后是不是"过期的"（缓存、或重新扫描期间的上一份）
  function listUpdate(current, payload) {
    if (payload.fromCache) return { accept: true, stale: true };
    const g = payload.generation || 0;
    if (g < current.generation) return { accept: false, stale: current.stale };
    if (g > current.generation) return { accept: true, stale: false };
    return { accept: true, stale: current.stale };
  }

  // 浏览器里直接打开 index.html（没有原生桥）时用的演示数据
  function demoPayload() {
    const row = (id, title, size, evidence, actionLabel, reversible, risk, extra = {}) => ({
      id, title, size, evidence, actionLabel, reversible, risk, selectable: true,
      tier: 'review', defaultChecked: extra.tier === 'obsolete',
      estimateIsApprox: false, source: 'demo', ...extra });
    const categories = [
      { key: 'worktree', title: l10n('AI 代理留下的 worktree'), blurb: l10n('AI 编程代理每个任务开一个，分支合入后就没人管了') },
      { key: 'devcache', title: l10n('开发缓存'), blurb: l10n('npm、Gradle、Go、pip 等，缺失时会自动重新下载') },
      { key: 'xcode', title: l10n('Xcode 与模拟器'), blurb: l10n('构建产物、测试克隆和模拟器') },
      { key: 'ai', title: l10n('AI 会话与模型'), blurb: l10n('对话记录和模型文件，删了不一定找得回') },
      { key: 'docker', title: 'Docker', blurb: l10n('已停止的容器和构建缓存') }];
    return {
      categories, generation: 1,
      scanning: false, disk: { total: 994e9, free: 38.2e9 }, protected: { count: 0, size: 0 },
      entries: [
        row('w1', 'Worktree · momobird-t12-a（Valley）', 1.6e9, l10n('分支 codex/momobird-t12-a 已合入 origin/main · 3 周未活动 · 未发现被忽略的内容或子模块'), l10n('移到废纸篓（放回原处即恢复）'), true, 'green', { tier: 'obsolete', tierReason: l10n('分支已合入，工作区内容已核实'), category: 'worktree', group: l10n('Valley 的 worktree') }),
        row('npm', l10n('npm 下载缓存'), 2.4e9, l10n('包管理器可重新下载，下次安装可能变慢'), l10n('进废纸篓'), true, 'green', { tier: 'rebuildable', tierReason: l10n('已识别 npm 的下载缓存'), category: 'devcache', group: l10n('包管理器缓存') }),
        row('o1', 'Ollama · llama3.1:70b', 39.6e9, l10n('3 个月没更新过'), l10n('用 ollama rm 删除'), false, 'amber', { category: 'ai', group: l10n('Ollama 模型') }),
        row('h2', l10n('HuggingFace hub 缓存 · Qwen2-7B'), 6.1e9, l10n('重复 revision + 最后访问时间 · 5 个月没动过'), l10n('进废纸篓'), true, 'green', { category: 'ai', group: l10n('HuggingFace hub 缓存') }),
        row('h1', l10n('HuggingFace hub 缓存 · Llama-3-8B'), 15.2e9, l10n('重复 revision + 最后访问时间 · 4 个月没动过'), l10n('进废纸篓'), true, 'green', { category: 'ai', group: l10n('HuggingFace hub 缓存') }),
        row('s1', l10n('iPhone 15 Pro 模拟器 · iOS 17.2'), 4.1e9, l10n('7 个月没启动过'), l10n('用 simctl 删除'), false, 'amber', { category: 'xcode', group: l10n('iOS 模拟器') }),
        row('c1', l10n('配置 · 记忆 · 登录态 · ~/.claude/settings.json'), 1.2e9, l10n('登录态与设置，删了要重新登录'), '', true, 'lock', { tier: 'locked', selectable: false, reversible: false, lockReason: l10n('登录态与设置，删了要重新登录'), category: 'ai', group: l10n('配置 · 记忆 · 登录态') }),
        row('d1', l10n('Docker 构建缓存和已停止的容器'), 1.95e9, l10n('已停止的容器、悬空镜像和构建缓存；镜像和数据卷不动'), l10n('用 docker system prune 清理'), false, 'amber', { estimateIsApprox: true, category: 'docker', group: 'Docker' }),
      ].sort((a, b) => b.size - a.size),
    };
  }

  // 演示用的文件夹层级：只在没有原生桥接时用，条目 id 对应 demoPayload 里的条目
  function demoFolders(path) {
    const node = (name, p, size, extra = {}) => ({ name, path: p, size, tier: null, entryID: null, selectable: false, hasChildren: false, unreadable: false, ...extra });
    const levels = {
      '/': { total: 112e9, parent: null, nodes: [
        node('demo', '/Users/demo', 73e9, { hasChildren: true }),
        node('Applications', '/Applications', 21e9),
        node('Mail', '/Users/demo/Library/Mail', 9e9, { unreadable: true }),
        node(l10n('其余'), '/…', 9e9)] },
      '/Users/demo': { total: 73e9, parent: '/', nodes: [
        node('.ollama', '/Users/demo/.ollama', 39.6e9, { entryID: 'o1', tier: 'review', selectable: true }),
        node('Library', '/Users/demo/Library', 18e9, { hasChildren: true }),
        node('Documents', '/Users/demo/Documents', 9.8e9),
        node('.npm', '/Users/demo/.npm', 2.4e9, { entryID: 'npm', tier: 'rebuildable', selectable: true }),
        node('.claude', '/Users/demo/.claude', 1.2e9, { entryID: 'c1', tier: 'locked', selectable: false }),
        node(l10n('其余'), '/Users/demo/…', 2e9)] },
      '/Users/demo/Library': { total: 18e9, parent: '/Users/demo', nodes: [
        node('Developer', '/Users/demo/Library/Developer', 11.1e9, { entryID: 's1', tier: 'review', selectable: true }),
        node('Caches', '/Users/demo/Library/Caches', 6.9e9)] },
    };
    return levels[path] || { nodes: [], total: 0, parent: '/' };
  }

  const api = { formatBytes, mergeChecked, confirmationPlan, canConfirm, resultText, purgeLabel, purgeConfirmText, stageText, cacheBanner, freshChecked, listUpdate, demoPayload, demoFolders };
  Object.assign(api, { CLEANUP_TIERS, entryTier, canPick, canGroupPick, isDefaultSelected, unionBytes, dedupedBytes, verifiedBytes, tierMoveTargets });
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  else root.CleanupCore = api;
})(typeof window !== 'undefined' ? window : globalThis);

})();
