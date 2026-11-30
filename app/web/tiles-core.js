(function(){
const l10n=(parts,...values)=>globalThis.RoomyI18n ? globalThis.RoomyI18n.msg(parts,...values) : Array.isArray(parts) ? parts.map((part,index)=>part+(index<values.length?String(values[index]):'')).join('') : parts;
// 档位方块的纯函数模型，浏览器和 node 测试共用：把清理条目整理成"每档若干方块"，
// 并提供选中、取消和大小统计。不碰界面，不改输入。
(function (root) {
  'use strict';

  const Core = typeof module !== 'undefined' && module.exports ? require('./cleanup-core.js') : root.CleanupCore;
  const TIER_ORDER = ['obsolete', 'rebuildable', 'review', 'locked'];
  const DEFAULT_MIN_FRACTION = 0.004;

  // 受保护或不能选的条目一律归入"不能删"档，方块上只看大小
  const tierOf = e => (e.userProtected || !e.selectable ? 'locked' : Core.entryTier(e));
  // 选择规则只有 CleanupCore 的一对：单项点选用 canPick，整组 / 右键 / 全选用 canGroupPick（跳过安全降级的）
  const { canPick, canGroupPick } = Core;
  const hasSize = e => Number.isFinite(e.size) && e.size > 0;
  const bySizeDesc = (a, b) => b.tile.size - a.tile.size;

  // 内部节点 = 方块 + 它覆盖的条目；方块大小按条目去重，嵌套路径不重复计。
  // selectableIds：点这个方块能选上的（单项按 canPick，组和"其余"按 canGroupPick）；
  // groupIds：整组选择（全选）会带上的，永远按 canGroupPick
  function node(id, kind, tier, label, rows) {
    const groupIds = rows.filter(canGroupPick).map(e => e.id);
    const selectableIds = kind === 'item' ? rows.filter(canPick).map(e => e.id) : groupIds;
    return {
      rows,
      tile: { id, kind, tier, size: Core.dedupedBytes(rows), label, entryIds: rows.map(e => e.id),
        selectableIds, groupIds, selectable: tier !== 'locked' && selectableIds.length > 0 },
    };
  }

  const itemNode = e => node(`item:${e.id}`, 'item', tierOf(e), e.title || e.id, [e]);

  // 一档内按 group 聚合；只有一项的组直接是单项方块
  function groupNodes(rows, tier) {
    const groups = new Map();
    const nodes = [];
    for (const e of rows) {
      if (typeof e.group !== 'string' || !e.group) { nodes.push(itemNode(e)); continue; }
      if (!groups.has(e.group)) groups.set(e.group, []);
      groups.get(e.group).push(e);
    }
    for (const [name, members] of groups) {
      nodes.push(members.length === 1 ? itemNode(members[0]) : node(`group:${tier}:${name}`, 'group', tier, members[0].displayGroup || name, members));
    }
    return nodes;
  }

  // 一层方块：containerId 是档位键、`group:<档>:<组>` 或 `rest:<上层 id>`
  function layerOf(rows, containerId, minFraction) {
    if (TIER_ORDER.includes(containerId)) {
      return { tier: containerId, all: groupNodes(rows.filter(e => tierOf(e) === containerId), containerId),
        total: Core.dedupedBytes(rows), isRest: false };
    }
    if (containerId.startsWith('group:')) {
      const rest = containerId.slice('group:'.length);
      const cut = rest.indexOf(':');
      const tier = rest.slice(0, cut), name = rest.slice(cut + 1);
      const members = rows.filter(e => tierOf(e) === tier && e.group === name);
      return { tier, all: members.map(itemNode), total: Core.dedupedBytes(members), isRest: false };
    }
    if (containerId.startsWith('rest:')) {
      const parent = layerOf(rows, containerId.slice('rest:'.length), minFraction);
      if (!parent) return null;
      const { small } = split(parent, minFraction);
      const members = small.flatMap(n => n.rows);
      return { tier: parent.tier, all: small, total: Core.dedupedBytes(members), isRest: true };
    }
    return null;
  }

  // 小于 minFraction × 本层总大小的并入"其余"；只剩一块时不单独成"其余"，
  // "其余"展开后若全都太小，就原样摊开，免得原地打转
  function split(layer, minFraction) {
    const small = layer.all.filter(n => n.tile.size < minFraction * layer.total);
    if (small.length < 2 || (layer.isRest && small.length === layer.all.length)) return { big: layer.all, small: [] };
    const smallSet = new Set(small);
    return { big: layer.all.filter(n => !smallSet.has(n)), small };
  }

  function render(rows, containerId, minFraction) {
    const layer = layerOf(rows, containerId, minFraction);
    if (!layer) return [];
    const { big, small } = split(layer, minFraction);
    const out = big.slice();
    if (small.length) {
      out.push(node(`rest:${containerId}`, 'rest', layer.tier, l10n`其余 ${small.reduce((n, s) => n + s.rows.length, 0)} 项`,
        small.flatMap(n => n.rows)));
    }
    return out.sort(bySizeDesc).map(n => n.tile);
  }

  function tierTiles(entries, { minFraction = DEFAULT_MIN_FRACTION } = {}) {
    const rows = entries.filter(hasSize);
    return TIER_ORDER.flatMap(tier => render(rows, tier, minFraction));
  }

  // 其余的成员由 minFraction 重新算出，所以调用方必须沿用生成上层方块时用的同一个 minFraction
  function childTiles(entries, tileId, { minFraction = DEFAULT_MIN_FRACTION } = {}) {
    if (typeof tileId !== 'string' || (!tileId.startsWith('group:') && !tileId.startsWith('rest:'))) return [];
    return render(entries.filter(hasSize), tileId, minFraction);
  }

  // 文件夹视图：把原生返回的一层 FolderNode 映射成方块，保持原顺序（原生已按大小倒序）。
  // 有 entryID 的是条目方块（点击选中，不下钻）；selectable 照搬原生算好的结果（不能删档除外）。
  function folderTiles(nodes) {
    if (!Array.isArray(nodes)) return [];
    const out = [];
    for (const n of nodes) {
      if (!n || !Number.isFinite(n.size) || n.size < 0) continue;
      const path = String(n.path);
      const label = n.name;
      let kind, id, tier = null, entryIds = [], selectable = false, drillable = false;
      if (typeof n.entryID === 'string' && n.entryID) {
        kind = 'item'; id = `item:${n.entryID}`; tier = n.tier || null;
        // 不能删的条目永远不可选，即使原生端给了 selectable
        entryIds = [n.entryID]; selectable = n.selectable === true && tier !== 'locked';
      } else if (n.unreadable === true) {
        kind = 'unreadable'; id = `unreadable:${path}`;
      } else if (path.endsWith('/…')) {
        kind = 'rest'; id = `rest:${path}`;
      } else {
        kind = 'folder'; id = `folder:${path}`; drillable = n.hasChildren === true;
      }
      out.push({ id, kind, tier, size: n.size, label, entryIds, selectable,
        selectableIds: selectable ? entryIds.slice() : [], groupIds: selectable ? entryIds.slice() : [], path, drillable });
    }
    return out;
  }

  // 单项切换；组和"其余"走 selectGroup，不能选的项不会被勾上
  function toggleTile(tile, checked) {
    const next = new Set(checked);
    if (tile.kind !== 'item') return next;
    const id = tile.entryIds[0];
    if (next.has(id)) next.delete(id);
    else if (tile.selectable) next.add(id);
    return next;
  }

  function selectGroup(entries, tile, checked, on) {
    const members = new Set(tile.entryIds);
    const next = new Set(checked);
    for (const e of entries) {
      if (!members.has(e.id) || !canGroupPick(e)) continue;
      if (on) next.add(e.id); else next.delete(e.id);
    }
    return next;
  }

  function selectionState(tile, checked) {
    const ids = tile.selectableIds;
    const n = ids.filter(id => checked.has(id)).length;
    return n === 0 ? 'none' : n === ids.length ? 'all' : 'some';
  }

  function selectedBytes(entries, checked) {
    return Core.dedupedBytes(entries.filter(e => checked.has(e.id) && canPick(e)));
  }

  // 首页大数字：safe 是放心清里能选、大小确定的（我们有把握删了没事的）；
  // more 是可选清和确认后清还能再加上的部分（按路径去重后多出来的）。估算大小的不算，口径同 CleanupCore.verifiedBytes
  function headlineBytes(entries) {
    const safe = Core.verifiedBytes(entries, ['obsolete']);
    return { safe, more: Math.max(0, Core.verifiedBytes(entries, ['obsolete', 'rebuildable', 'review']) - safe) };
  }

  // 看板：每档一列，列里按类别（缓存、项目依赖、AI…）分小组。方块和档位视图同一套（组、单项、"其余"），
  // 组归到它占字节最多的类别；太小的方块按类别各自并成"其余"，id 为 rest:<档>:<类别>
  function boardColumns(entries, { minFraction = DEFAULT_MIN_FRACTION } = {}) {
    const rows = entries.filter(hasSize);
    const categoryOf = n => {
      const bytes = new Map();
      for (const e of n.rows) { const c = e.category || 'other'; bytes.set(c, (bytes.get(c) || 0) + e.size); }
      return [...bytes].sort((a, b) => b[1] - a[1] || (a[0] < b[0] ? -1 : 1))[0][0];
    };
    return TIER_ORDER.map(tier => {
      const layer = layerOf(rows, tier, minFraction);
      const small = new Set(layer.all.filter(n => n.tile.size < minFraction * layer.total));
      const byCategory = new Map();
      for (const n of layer.all) {
        const c = categoryOf(n);
        if (!byCategory.has(c)) byCategory.set(c, { big: [], small: [] });
        byCategory.get(c)[small.has(n) ? 'small' : 'big'].push(n);
      }
      const sections = [...byCategory].map(([category, { big, small: tiny }]) => {
        const nodes = big.slice();
        if (tiny.length >= 2) {
          nodes.push(node(`rest:${tier}:${category}`, 'rest', tier, l10n`其余 ${tiny.reduce((k, s) => k + s.rows.length, 0)} 项`,
            tiny.flatMap(s => s.rows)));
        } else nodes.push(...tiny);
        const all = nodes.flatMap(s => s.rows);
        return { category, size: Core.dedupedBytes(all), tiles: nodes.sort(bySizeDesc).map(s => s.tile) };
      }).sort((a, b) => b.size - a.size);
      return { tier, size: Core.dedupedBytes(layer.all.flatMap(n => n.rows)), sections };
    });
  }

  // 文件夹视图：一个文件夹里（含它自己）清单条目能腾出多少，按档位分开。口径同首页大数字（能选、大小确定、按路径去重）；
  // more 是放心清和可选清合起来的，review 是确认后清
  function folderShare(entries, path) {
    if (typeof path !== 'string' || !path.startsWith('/')) return { safe: 0, optional: 0, review: 0, more: 0 };
    const base = path.length > 1 && path.endsWith('/') ? path.slice(0, -1) : path;
    const inside = entries.filter(e => typeof e.path === 'string' && (e.path === base || e.path.startsWith(base === '/' ? '/' : base + '/')));
    const safe = Core.verifiedBytes(inside, ['obsolete']);
    const both = Core.verifiedBytes(inside, ['obsolete', 'rebuildable']);
    const review = Math.max(0, Core.verifiedBytes(inside, ['obsolete', 'rebuildable', 'review']) - both);
    return { safe, optional: Math.max(0, both - safe), review, more: both };
  }

  const api = { tierTiles, childTiles, boardColumns, folderTiles, folderShare, toggleTile, selectGroup, selectionState, selectedBytes, headlineBytes };
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  else root.TilesCore = api;
})(typeof window !== 'undefined' ? window : globalThis);

})();
