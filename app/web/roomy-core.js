(function(){
const l10n=(parts,...values)=>globalThis.RoomyI18n ? globalThis.RoomyI18n.msg(parts,...values) : Array.isArray(parts) ? parts.map((part,index)=>part+(index<values.length?String(values[index]):'')).join('') : parts;
(function (root, factory) {
  const api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  if (root) root.RoomyCore = api;
})(typeof window !== 'undefined' ? window : globalThis, function () {
  'use strict';

  const GB = 1000 ** 3;

  function formatBytes(bytes) {
    if (!Number.isFinite(bytes) || bytes <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    // macOS storage uses decimal units. Keep byte accounting unchanged and
    // round only at display time (494,384,795,648 bytes => 494.38 GB).
    let index = 0, value = bytes;
    while (value >= 1000 && index < units.length - 1) { value /= 1000; index++; }
    let rounded = Number(value.toFixed(index === 0 ? 0 : 2));
    if (rounded >= 1000 && index < units.length - 1) { rounded = 1; index++; }
    return `${rounded} ${units[index]}`;
  }

  function formatSignedBytes(bytes) {
    const value = Number(bytes) || 0;
    if (value === 0) return '0 B';
    return `${value > 0 ? '+' : '−'}${formatBytes(Math.abs(value))}`;
  }

  function growthViewData(comparison) {
    if (!comparison) return { available: false, increases: [], decreases: [] };
    const mapChange = change => ({
      ...change,
      beforeBytes: Math.max(0, Number(change.beforeBytes) || 0),
      afterBytes: Math.max(0, Number(change.afterBytes) || 0),
      deltaBytes: Number(change.deltaBytes) || 0,
      delta: formatSignedBytes(Number(change.deltaBytes) || 0),
    });
    const totalDeltaBytes = Number(comparison.totalDeltaBytes) || 0;
    const hasRankedDirectories = (comparison.increases || []).length > 0 ||
      (comparison.decreases || []).length > 0;
    return {
      ...comparison,
      available: true,
      totalDeltaBytes,
      totalDelta: formatSignedBytes(totalDeltaBytes),
      emptyTitle: totalDeltaBytes === 0 ? '空间没有变化' : '总占用发生了变化',
      emptyCopy: totalDeltaBytes === 0
        ? '两次扫描观察到的目录容量相同。'
        : `本次总占用变化 ${formatSignedBytes(totalDeltaBytes)}，但没有目录进入排行。`,
      hasRankedDirectories,
      increases: (comparison.increases || []).map(mapChange),
      decreases: (comparison.decreases || []).map(mapChange),
    };
  }

  function acceptScanEvent(event, current, requestedGeneration) {
    if (!event || !Number.isFinite(event.generation) || !Number.isFinite(event.sequence)) return false;
    if (Number.isFinite(requestedGeneration) && event.generation !== requestedGeneration) return false;
    if (!current) return true;
    return event.generation > current.generation ||
      (event.generation === current.generation && event.sequence > current.sequence);
  }

  function acceptPriorityEvent(event, current, requestedGeneration) {
    return acceptScanEvent(event, current, requestedGeneration);
  }

  function normalizePath(path) {
    const value = String(path || '').replace(/\/{2,}/g, '/');
    return value.length > 1 ? value.replace(/\/+$/, '') : value;
  }

  function priorityCandidateCopy(candidate) {
    const state = candidate && candidate.state;
    const cached = candidate && candidate.cached === true;
    const cleanup = candidate && candidate.cleanupItem;
    const size = Math.max(0, Number(candidate &&
      (candidate.observedAllocatedBytes ?? candidate.size)) || 0);
    let copy;
    if (cached) copy = '来自缓存 · 正在验证';
    else if (state === 'complete') copy = '扫描完成';
    else if (state === 'reported') copy = '扫描完成 · 仅报告';
    else if (state === 'changed') copy = '扫描期间发生变化';
    else copy = `已发现至少 ${formatBytes(size)} · 仍在统计`;
    const selectable = !cached && state === 'complete' && cleanup &&
      cleanup.undo !== false && cleanup.risk !== 'lock';
    const path = normalizePath(candidate && candidate.path);
    return {
      id: (candidate && candidate.id) || stableId('priority', path, 0),
      name: (candidate && candidate.name) || cleanup?.name || '高价值占用',
      path,
      layer: (candidate && candidate.layer) || 'cache',
      state: state || 'scanning',
      size,
      files: Math.max(0, Number(candidate && candidate.files) || 0),
      directories: Math.max(0, Number(candidate && candidate.directories) || 0),
      cached,
      copy,
      selectable: !!selectable,
      risk: cleanup?.risk || 'lock',
      undo: cleanup?.undo === true,
      rule: cleanup?.rule || '',
      evidence: cleanup?.evidence || '',
      note: cleanup?.note || '',
      gentle: cleanup?.gentle || '', rebuild: cleanup?.rebuild || null, usedDays: cleanup?.usedDays, mtimeDays: cleanup?.mtimeDays,
      hard: cleanup?.hard || '',
      reclaimEstimate: cleanup?.reclaimEstimate || null,
      cleanupItem: cleanup || null,
      kind: 'item',
      children: [],
    };
  }

  function mergePriorityCandidates(current, snapshot) {
    const sameGeneration = current && current.generation === snapshot.generation;
    const previous = new Map((sameGeneration ? current.candidates : [])
      .map(candidate => [normalizePath(candidate.path), candidate]));
    const candidates = (snapshot.candidates || []).map(value => {
      const incoming = priorityCandidateCopy(value);
      const old = previous.get(incoming.path);
      if (old) incoming.size = Math.max(old.size || 0, incoming.size);
      if (incoming.state === 'scanning' && !incoming.cached) {
        incoming.copy = `已发现至少 ${formatBytes(incoming.size)} · 仍在统计`;
      }
      return incoming;
    });
    return {
      generation: Number(snapshot.generation),
      sequence: Number(snapshot.sequence),
      elapsedSeconds: Number(snapshot.elapsedSeconds) || 0,
      checkedRoots: Math.max(0, Number(snapshot.checkedRoots) || 0),
      plannedRoots: Math.max(0, Number(snapshot.plannedRoots) || 0),
      unresolvedRoots: Math.max(0, Number(snapshot.unresolvedRoots) || 0),
      candidates,
      emptyCopy: candidates.length === 0 && Number(snapshot.checkedRoots) > 0 &&
        Number(snapshot.plannedRoots) === 0 && (Number(snapshot.unresolvedRoots) || 0) === 0
        ? '未发现高价值占用' : '',
    };
  }

  function stableId(prefix, value, index) {
    let hash = 2166136261;
    for (const char of String(value)) {
      hash ^= char.charCodeAt(0);
      hash = Math.imul(hash, 16777619);
    }
    return `${prefix}-${index}-${(hash >>> 0).toString(36)}`;
  }

  function fromScan(report, options = {}) {
    const cached = options.cached === true || report.cached === true;
    const layers = (report.layers || []).map((layer, layerIndex) => {
      const children = (layer.items || []).map((item, itemIndex) => ({
        id: stableId('item', item.path, itemIndex),
        name: item.name,
        path: item.path,
        size: Number(item.size) || 0,
        risk: item.risk,
        selectable: !cached && item.risk !== 'lock' && item.undo !== false,
        cached,
        rule: item.rule || '',
        evidence: item.evidence || '',
        note: item.note || '',
        gentle: item.gentle || '', rebuild: item.rebuild || null, usedDays: item.usedDays, mtimeDays: item.mtimeDays,
        hard: item.hard || '',
        undo: item.undo !== false,
        reclaimEstimate: item.reclaimEstimate || null,
        kind: 'item',
      })).sort((a, b) => b.size - a.size);
      return {
        id: stableId('layer', layer.key || layer.name, layerIndex),
        key: layer.key,
        name: layer.name,
        size: children.reduce((sum, item) => sum + item.size, 0),
        kind: 'layer',
        children,
      };
    }).filter(layer => layer.children.length).sort((a, b) => b.size - a.size);

    const machine = report.machine || {};
    let rootNode;
    if (Number(report.version) >= 2 && report.diskTree && report.diskTree.path) {
      const cleanupByPath = new Map(layers.flatMap(layer => layer.children).map(item => [item.path, item]));
      const convert = (node, index = 0) => {
        const cleanup = cleanupByPath.get(node.path);
        const children = (node.children || []).map(convert).sort((a, b) => b.size - a.size);
        return {
          id: cleanup?.id || (node.entryID == null ? stableId('tree', node.path, index) : `entry-${node.entryID}`),
          name: node.name || l10n('其他文件'), path: node.path, size: Number(node.allocatedBytes) || 0,
          tags: node.tags || [], kind: cleanup ? 'item' : children.length ? 'layer' : 'item', children,
          risk: cleanup?.risk || 'lock', selectable: !cached && cleanup?.selectable === true,
          cached,
          rule: cleanup?.rule || '', evidence: cleanup?.evidence || '', note: cleanup?.note || '',
          gentle: cleanup?.gentle || '', rebuild: cleanup?.rebuild || null, usedDays: cleanup?.usedDays, mtimeDays: cleanup?.mtimeDays,
          hard: cleanup?.hard || '', undo: cleanup?.undo === true,
          reclaimEstimate: cleanup?.reclaimEstimate || null,
        };
      };
      rootNode = convert(report.diskTree);
      rootNode.id = 'root';
      rootNode.kind = 'root';
    } else {
      rootNode = {
        id: 'root', name: 'Macintosh HD', kind: 'root',
        size: layers.reduce((sum, layer) => sum + layer.size, 0), children: layers,
      };
    }
    return {
      root: rootNode,
      cleanupLayers: layers,
      disks: [{
        id: 'main',
        name: 'Macintosh HD',
        total: Number(machine.diskTotal) || 0,
        used: Number(machine.diskUsed) || 0,
        free: Number(machine.diskFree) || 0,
      }],
      scannedAt: report.scannedAt || null,
      generation: Number(report.generation) || 0,
      sequence: Number(report.sequence) || 0,
      complete: report.complete !== false,
      trust: report.trust || 'partial',
    };
  }

  function demoData() {
    const mk = (id, name, gb, risk, detail) => ({
      id, name, size: gb * GB, risk, selectable: risk !== 'lock', kind: 'item',
      path: `~/Library/${name}`, rule: detail || l10n('空间分析'), evidence: risk === 'green' ? l10n('长期未使用，可重新生成') : risk === 'amber' ? l10n('删除后可能需要重新下载') : l10n('受保护，只做展示'), undo: risk !== 'lock',
    });
    const groups = [
      ['dev', l10n('开发项目'), [mk('xcode', 'Xcode', 52, 'amber', l10n('开发工具')), mk('docker', 'Docker', 46, 'lock', l10n('容器数据')), mk('modules', 'node_modules', 30, 'green', l10n('项目依赖'))]],
      ['video', l10n('视频'), [mk('renders', l10n('旧视频素材'), 48, 'amber'), mk('exports', l10n('视频导出'), 30, 'amber'), mk('cache-video', l10n('预览缓存'), 18, 'green')]],
      ['apps', l10n('应用'), [mk('apps-old', l10n('旧版本应用'), 38, 'amber'), mk('apps-cache', l10n('应用缓存'), 26, 'green')]],
      ['downloads', l10n('下载'), [mk('installers', l10n('安装包'), 24, 'green'), mk('archives', l10n('压缩包'), 14, 'amber')]],
      ['docs', l10n('文稿'), [mk('documents', l10n('项目文稿'), 24, 'amber')]],
      ['other', l10n('其他'), [mk('other-files', l10n('其他文件'), 18, 'amber')]],
    ];
    groups[0][2][0].children = [
      {...mk('derived', 'DerivedData', 28, 'green'), path:'~/Library/Xcode/DerivedData', children:[
        {...mk('build-cache', 'Build Cache', 20, 'green'), path:'~/Library/Xcode/DerivedData/Build'},
        {...mk('index-store', 'Index Store', 8, 'green'), path:'~/Library/Xcode/DerivedData/Index'}]},
      {...mk('simulators', 'Simulators', 18, 'amber'), path:'~/Library/Xcode/Simulators'},
      {...mk('archives-xcode', 'Archives', 6, 'amber'), path:'~/Library/Xcode/Archives'},
    ];
    const children = groups.map(([id, name, items]) => ({ id, name, kind: 'layer', children: items, size: items.reduce((s, n) => s + n.size, 0) }));
    return {
      root: { id: 'root', name: 'Macintosh HD', kind: 'root', size: children.reduce((s, n) => s + n.size, 0), children },
      disks: [{ id: 'main', name: 'Macintosh HD', used: 742 * GB, free: 258 * GB, total: 1000 * GB }],
      scannedAt: null,
    };
  }

  function layoutTreemap(nodes, bounds, gap = 6) {
    const sorted = [...nodes].filter(n => n.size > 0).sort((a, b) => b.size - a.size);
    const output = [];
    function split(items, rect) {
      if (!items.length) return;
      if (items.length === 1) {
        output.push({ ...rect, node: items[0] });
        return;
      }
      const total = items.reduce((sum, item) => sum + item.size, 0);
      const target = total / 2;
      let acc = 0;
      let cut = 0;
      while (cut < items.length - 1 && acc + items[cut].size <= target) {
        acc += items[cut].size;
        cut += 1;
      }
      if (cut === 0) { cut = 1; acc = items[0].size; }
      const ratio = Math.max(0.08, Math.min(0.92, acc / total));
      if (rect.width >= rect.height) {
        const firstWidth = rect.width * ratio;
        split(items.slice(0, cut), { x: rect.x, y: rect.y, width: Math.max(0, firstWidth - gap / 2), height: rect.height });
        split(items.slice(cut), { x: rect.x + firstWidth + gap / 2, y: rect.y, width: Math.max(0, rect.width - firstWidth - gap / 2), height: rect.height });
      } else {
        const firstHeight = rect.height * ratio;
        split(items.slice(0, cut), { x: rect.x, y: rect.y, width: rect.width, height: Math.max(0, firstHeight - gap / 2) });
        split(items.slice(cut), { x: rect.x, y: rect.y + firstHeight + gap / 2, width: rect.width, height: Math.max(0, rect.height - firstHeight - gap / 2) });
      }
    }
    split(sorted, bounds);
    return output;
  }

  function filterNodes(parent, query) {
    const children = Array.isArray(parent && parent.children) ? parent.children : [];
    const normalized = String(query || '').trim().toLocaleLowerCase();
    if (!normalized) return children;
    const candidates = parent && parent.kind === 'root'
      ? children.flatMap(node => Array.isArray(node.children) ? node.children : [node])
      : children;
    return candidates.filter(node =>
      `${node.name || ''} ${node.path || ''} ${node.rule || ''}`.toLocaleLowerCase().includes(normalized));
  }

  function clampViewport(view, bounds) {
    const width = Math.max(1, Number(bounds?.width) || 1);
    const height = Math.max(1, Number(bounds?.height) || 1);
    const z = Math.min(8, Math.max(1, Number(view?.z) || 1));
    return {
      x: Math.min(width - width / z, Math.max(0, Number(view?.x) || 0)),
      y: Math.min(height - height / z, Math.max(0, Number(view?.y) || 0)),
      z,
    };
  }

  function zoomViewportAt(view, point, factor, bounds) {
    const current = clampViewport(view, bounds);
    const z = Math.min(8, Math.max(1, current.z * (Number(factor) || 1)));
    const px = Number(point?.x) || 0;
    const py = Number(point?.y) || 0;
    return clampViewport({
      x: current.x + px / current.z - px / z,
      y: current.y + py / current.z - py / z,
      z,
    }, bounds);
  }

  function panViewport(view, dx, dy, bounds) {
    const current = clampViewport(view, bounds);
    return clampViewport({ x: current.x - dx / current.z,
      y: current.y - dy / current.z, z: current.z }, bounds);
  }

  function projectRect(rect, view) {
    return { x: (rect.x - view.x) * view.z, y: (rect.y - view.y) * view.z,
      width: rect.width * view.z, height: rect.height * view.z };
  }

  function removePathsFromTree(root, paths) {
    if (!root || !Array.isArray(root.children)) return 0;
    const targets = [...paths];
    let removed = 0;
    root.children = root.children.filter(child => {
      if (paths.has(child.path)) {
        removed += Math.max(0, Number(child.size) || 0);
        return false;
      }
      if (!child.path || targets.some(path =>
        path.startsWith(child.path + '/'))) {
        removed += removePathsFromTree(child, paths);
      }
      return true;
    });
    if (removed) root.size = Math.max(0, (Number(root.size) || 0) - removed);
    return removed;
  }

  class SelectionModel {
    constructor(ids) { this.selected = new Set(ids || []); }
    toggle(node) {
      if (!node || !node.selectable) return false;
      if (this.selected.has(node.id)) this.selected.delete(node.id);
      else this.selected.add(node.id);
      return true;
    }
    remove(id) { this.selected.delete(id); }
    has(id) { return this.selected.has(id); }
    clear() { this.selected.clear(); }
    ids() { return [...this.selected]; }
    total(nodes) { return nodes.reduce((sum, node) => sum + (this.selected.has(node.id) ? node.size : 0), 0); }
  }

  function findNodeById(root, id) {
    if (!root) return null;
    if (root.id === id) return root;
    for (const child of root.children || []) {
      const found = findNodeById(child, id);
      if (found) return found;
    }
    return null;
  }

  function selectedNodes(selection, root) {
    return selection.ids().map(id => findNodeById(root, id)).filter(Boolean);
  }

  function reclaimTotals(items) {
    return (items || []).reduce((total, item) => {
      const estimate = item.reclaimEstimate;
      if (!estimate) return total;
      const lower = Number(estimate.lower) || 0;
      const upper = Number(estimate.upper) || 0;
      if (estimate.kind === 'exact') total.exact += upper;
      else if (estimate.kind === 'shared') total.possibleAdditional += upper;
      else if (estimate.kind === 'range') {
        total.exact += lower;
        total.possibleAdditional += Math.max(0, upper - lower);
      }
      return total;
    }, { exact: 0, possibleAdditional: 0 });
  }

  return { GB, formatBytes, formatSignedBytes, growthViewData,
    acceptScanEvent, acceptPriorityEvent,
    mergePriorityCandidates, priorityCandidateCopy, fromScan, demoData,
    layoutTreemap, filterNodes, clampViewport, zoomViewportAt, panViewport,
    projectRect, removePathsFromTree, SelectionModel, reclaimTotals, findNodeById,
    selectedNodes };
});

})();
