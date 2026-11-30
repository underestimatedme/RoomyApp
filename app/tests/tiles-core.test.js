const test = require('node:test');
const assert = require('node:assert/strict');
const TilesCore = require('../web/tiles-core.js');

const e = (id, tier, size, extra = {}) => ({
  id, tier, size, title: id, group: undefined, path: undefined, selectable: true, safetyHold: false,
  userProtected: false, estimateIsApprox: false, defaultChecked: false, reversible: true, ...extra,
});

test('tierTiles groups by tier and group, singletons stay items', () => {
  const rows = [
    e('a', 'obsolete', 30, { group: 'G' }), e('b', 'obsolete', 20, { group: 'G' }),
    e('c', 'obsolete', 10), e('d', 'rebuildable', 5, { group: 'H' }),
  ];
  const tiles = TilesCore.tierTiles(rows, { minFraction: 0 });
  const group = tiles.find(t => t.id === 'group:obsolete:G');
  assert.equal(group.kind, 'group');
  assert.equal(group.label, 'G');
  assert.equal(group.size, 50);
  assert.deepEqual(group.entryIds.sort(), ['a', 'b']);
  assert.equal(tiles.find(t => t.id === 'item:c').kind, 'item');
  assert.equal(tiles.find(t => t.id === 'item:d').kind, 'item', 'a group with one member is just that item');
  assert.equal(tiles.filter(t => t.kind === 'group').length, 1);
});

test('tierTiles emits tiers in order and sorts by size inside each tier', () => {
  const rows = [e('l', 'locked', 99, { selectable: false }), e('r', 'review', 50), e('b2', 'rebuildable', 7),
    e('o1', 'obsolete', 1), e('o2', 'obsolete', 9), e('b1', 'rebuildable', 8)];
  const tiles = TilesCore.tierTiles(rows, { minFraction: 0 });
  assert.deepEqual(tiles.map(t => t.id), ['item:o2', 'item:o1', 'item:b1', 'item:b2', 'item:r', 'item:l']);
  assert.deepEqual(tiles.map(t => t.tier), ['obsolete', 'obsolete', 'rebuildable', 'rebuildable', 'review', 'locked']);
});

test('tierTiles puts protected and unselectable rows in the locked tier, never selectable', () => {
  const rows = [e('p', 'obsolete', 5, { userProtected: true }), e('u', 'review', 5, { selectable: false }),
    e('l', 'locked', 5, { selectable: false })];
  const tiles = TilesCore.tierTiles(rows, { minFraction: 0 });
  assert.equal(tiles.length, 3);
  assert.ok(tiles.every(t => t.tier === 'locked' && t.selectable === false));
});

test('tierTiles collapses tiny items of a tier into one rest tile', () => {
  const rows = [e('big', 'obsolete', 1000), ...Array.from({ length: 3 }, (_, i) => e(`t${i}`, 'obsolete', 1)),
    e('other', 'review', 1000)];
  const tiles = TilesCore.tierTiles(rows, { minFraction: 0.01 });
  const rest = tiles.find(t => t.kind === 'rest');
  assert.equal(rest.id, 'rest:obsolete');
  assert.equal(rest.label, '其余 3 项');
  assert.equal(rest.tier, 'obsolete');
  assert.equal(rest.size, 3);
  assert.equal(rest.selectable, true);
  assert.ok(tiles.some(t => t.id === 'item:big'));
  assert.ok(!tiles.some(t => t.id === 'item:t0'));
});

test('a single tiny member is shown as itself, not as a rest of one', () => {
  const rows = [e('big', 'obsolete', 1000), e('tiny', 'obsolete', 1)];
  const tiles = TilesCore.tierTiles(rows, { minFraction: 0.01 });
  assert.deepEqual(tiles.map(t => t.id), ['item:big', 'item:tiny']);
});

test('tinyItemsCollapse', () => {
  const many = Array.from({ length: 245 }, (_, i) => e(`b${i}`, 'rebuildable', 1e6, { group: 'G' }));
  const kids = TilesCore.childTiles([...many, e('big', 'rebuildable', 9e9, { group: 'G' })], 'group:rebuildable:G', { minFraction: 0.004 });
  assert.equal(kids.filter(t => t.kind === 'rest').length, 1);
  assert.match(kids.find(t => t.kind === 'rest').label, /^其余 \d+ 项$/);
  assert.equal(kids.find(t => t.kind === 'rest').label, '其余 245 项');
  assert.equal(kids.find(t => t.kind === 'rest').id, 'rest:group:rebuildable:G');
  assert.equal(kids.length, 2);
});

test('childTiles of a rest tile returns its collapsed members, re-collapsed against that layer', () => {
  const rows = [e('big', 'obsolete', 10000),
    e('m1', 'obsolete', 60), e('m2', 'obsolete', 30), e('x1', 'obsolete', 1), e('x2', 'obsolete', 1)];
  const top = TilesCore.tierTiles(rows, { minFraction: 0.05 });
  const rest = top.find(t => t.kind === 'rest');
  assert.equal(rest.label, '其余 4 项');
  const kids = TilesCore.childTiles(rows, 'rest:obsolete', { minFraction: 0.05 });
  assert.deepEqual(kids.filter(t => t.kind === 'item').map(t => t.id), ['item:m1', 'item:m2']);
  const inner = kids.find(t => t.kind === 'rest');
  assert.equal(inner.label, '其余 2 项');
  assert.equal(inner.id, 'rest:rest:obsolete');
  assert.deepEqual(TilesCore.childTiles(rows, 'rest:rest:obsolete', { minFraction: 0.05 }).map(t => t.id).sort(), ['item:x1', 'item:x2']);
});

test('childTiles of a group lists its items by size', () => {
  const rows = [e('a', 'review', 3, { group: 'G' }), e('b', 'review', 8, { group: 'G' }), e('c', 'review', 9, { group: 'H' })];
  const kids = TilesCore.childTiles(rows, 'group:review:G', { minFraction: 0 });
  assert.deepEqual(kids.map(t => t.id), ['item:b', 'item:a']);
  assert.ok(kids.every(t => t.kind === 'item' && t.tier === 'review'));
  assert.deepEqual(TilesCore.childTiles(rows, 'group:review:nope', { minFraction: 0 }), []);
});

test('group tile size does not double count nested paths', () => {
  const rows = [e('p', 'obsolete', 10, { group: 'G', path: '/x' }), e('c', 'obsolete', 4, { group: 'G', path: '/x/y' }),
    e('d', 'obsolete', 6, { group: 'G' })];
  const tile = TilesCore.tierTiles(rows, { minFraction: 0 })[0];
  assert.equal(tile.kind, 'group');
  assert.equal(tile.size, 16);
});

test('group selectable only when a member can be selected; locked tier never', () => {
  const rows = [e('a', 'review', 5, { group: 'G', safetyHold: true }), e('b', 'review', 5, { group: 'G', userProtected: true }),
    e('c', 'obsolete', 5, { group: 'H', safetyHold: true }), e('d', 'obsolete', 5, { group: 'H' })];
  const tiles = TilesCore.tierTiles(rows, { minFraction: 0 });
  assert.equal(tiles.find(t => t.id === 'group:obsolete:H').selectable, true);
  const gone = tiles.filter(t => t.tier === 'locked');
  assert.ok(gone.every(t => !t.selectable));
  // 安全降级的单项可以单独点选，但不进整组选择
  const held = tiles.find(t => t.id === 'item:a');
  assert.equal(held.selectable, true);
  assert.deepEqual(held.selectableIds, ['a']);
  assert.deepEqual(held.groupIds, []);
  assert.deepEqual(tiles.find(t => t.id === 'group:obsolete:H').groupIds, ['d']);
});

test('selectGroupSkipsLockedAndHeld', () => {
  const rows = [e('a', 'review', 5, { group: 'G' }), e('l', 'locked', 5, { group: 'G', selectable: false }), e('h', 'review', 5, { group: 'G', safetyHold: true })];
  const tile = TilesCore.tierTiles(rows).find(t => t.kind === 'group' || t.entryIds.includes('a'));
  assert.deepEqual([...TilesCore.selectGroup(rows, tile, new Set(), true)], ['a']);
});

test('selectGroup off removes only the tile members and keeps other selections', () => {
  const rows = [e('a', 'obsolete', 5, { group: 'G' }), e('b', 'obsolete', 5, { group: 'G' }), e('z', 'obsolete', 5)];
  const tile = TilesCore.tierTiles(rows, { minFraction: 0 }).find(t => t.id === 'group:obsolete:G');
  const checked = new Set(['a', 'b', 'z']);
  const next = TilesCore.selectGroup(rows, tile, checked, false);
  assert.deepEqual([...next], ['z']);
  assert.deepEqual([...checked].sort(), ['a', 'b', 'z'], 'input is not mutated');
});

test('toggleTile flips one item and returns a new set', () => {
  const rows = [e('a', 'obsolete', 5), e('b', 'obsolete', 5, { group: 'G' }), e('c', 'obsolete', 5, { group: 'G' })];
  const tiles = TilesCore.tierTiles(rows, { minFraction: 0 });
  const item = tiles.find(t => t.id === 'item:a');
  const before = new Set();
  const on = TilesCore.toggleTile(item, before);
  assert.deepEqual([...on], ['a']);
  assert.equal(before.size, 0);
  assert.deepEqual([...TilesCore.toggleTile(item, on)], []);
  const group = tiles.find(t => t.kind === 'group');
  assert.deepEqual([...TilesCore.toggleTile(group, new Set(['x']))], ['x'], 'groups are not toggled here');
});

test('toggleTile does not select an unselectable item', () => {
  const rows = [e('l', 'locked', 5, { selectable: false })];
  const [tile] = TilesCore.tierTiles(rows, { minFraction: 0 });
  assert.equal(TilesCore.toggleTile(tile, new Set()).size, 0);
});

test('selectedBytesDedupesNested', () => {
  const rows = [e('p', 'obsolete', 10, { path: '/x' }), e('c', 'obsolete', 4, { path: '/x/y' })];
  assert.equal(TilesCore.selectedBytes(rows, new Set(['p', 'c'])), 10);
});

test('selectedBytes adds rows without a path and ignores unchecked or unselectable ones', () => {
  const rows = [e('p', 'obsolete', 10, { path: '/x' }), e('n', 'obsolete', 3), e('u', 'obsolete', 7),
    e('h', 'review', 100, { safetyHold: true }), e('l', 'locked', 100, { selectable: false })];
  assert.equal(TilesCore.selectedBytes(rows, new Set(['p', 'n', 'h', 'l'])), 113, 'a held entry the user ticked counts');
  assert.equal(TilesCore.selectedBytes(rows, new Set()), 0);
});

test('selectionState reports some for partial groups', () => {
  const rows = [e('a', 'obsolete', 5, { group: 'G' }), e('b', 'obsolete', 5, { group: 'G' }), e('s', 'obsolete', 5)];
  const tiles = TilesCore.tierTiles(rows, { minFraction: 0 });
  const group = tiles.find(t => t.kind === 'group');
  assert.equal(TilesCore.selectionState(group, new Set()), 'none');
  assert.equal(TilesCore.selectionState(group, new Set(['a'])), 'some');
  assert.equal(TilesCore.selectionState(group, new Set(['a', 'b'])), 'all');
  const item = tiles.find(t => t.id === 'item:s');
  assert.equal(TilesCore.selectionState(item, new Set(['s'])), 'all');
  assert.equal(TilesCore.selectionState(item, new Set()), 'none');
});

test('selectionState counts only selectable members; a group without any is none', () => {
  const rows = [e('a', 'review', 5, { group: 'G' }), e('h', 'review', 5, { group: 'G', safetyHold: true }),
    e('x', 'review', 5, { group: 'H', safetyHold: true }), e('y', 'review', 5, { group: 'H', safetyHold: true })];
  const tiles = TilesCore.tierTiles(rows, { minFraction: 0 });
  assert.equal(TilesCore.selectionState(tiles.find(t => t.id === 'group:review:G'), new Set(['a'])), 'all');
  assert.equal(TilesCore.selectionState(tiles.find(t => t.id === 'group:review:H'), new Set(['x', 'y'])), 'none');
});

test('headlineBytes: safe is the selectable, exactly sized safe tier; more adds rebuildable and review', () => {
  const rows = [e('a', 'obsolete', 5), e('b', 'rebuildable', 3), e('c', 'rebuildable', 7, { estimateIsApprox: true }),
    e('d', 'review', 9), e('l', 'locked', 4, { selectable: false }), e('s', 'obsolete', 6, { estimateIsApprox: true })];
  assert.deepEqual(TilesCore.headlineBytes(rows), { safe: 5, more: 12 });
  assert.deepEqual(TilesCore.headlineBytes([]), { safe: 0, more: 0 });
});

test('headlineBytes dedupes nested paths and skips protected or unselectable rows', () => {
  const rows = [e('p', 'obsolete', 10, { path: '/x' }), e('c', 'rebuildable', 4, { path: '/x/y' }),
    e('q', 'obsolete', 6, { path: '/q' }), e('u', 'obsolete', 50, { path: '/u', userProtected: true }),
    e('v', 'obsolete', 50, { path: '/v', selectable: false }), e('r', 'review', 3, { path: '/r' })];
  assert.deepEqual(TilesCore.headlineBytes(rows), { safe: 16, more: 3 }, 'a rebuildable folder inside a safe one adds nothing');
});

test('boardColumns: four columns, each split into category sections, biggest section first', () => {
  const rows = [e('g1', 'obsolete', 9, { group: 'Gradle', category: 'devcache' }), e('g2', 'obsolete', 1, { group: 'Gradle', category: 'devcache' }),
    e('dd', 'obsolete', 6, { category: 'xcode' }), e('n1', 'rebuildable', 8, { category: 'deps', group: 'node_modules' }),
    e('n2', 'rebuildable', 7, { category: 'deps', group: 'node_modules' }), e('x', 'review', 2), e('l', 'locked', 4, { selectable: false, category: 'docker' })];
  const cols = TilesCore.boardColumns(rows, { minFraction: 0 });
  assert.deepEqual(cols.map(c => c.tier), ['obsolete', 'rebuildable', 'review', 'locked']);
  assert.deepEqual(cols[0].sections.map(s => [s.category, s.size, s.tiles.map(t => t.id)]),
    [['devcache', 10, ['group:obsolete:Gradle']], ['xcode', 6, ['item:dd']]]);
  assert.deepEqual(cols[1].sections.map(s => s.category), ['deps']);
  assert.deepEqual(cols[2].sections.map(s => s.category), ['other'], 'rows without a category go to other');
  assert.equal(cols[0].size, 16);
  // 跨类别的组归到它占字节最多的类别，不会拆成两张卡片
  const mixed = TilesCore.boardColumns([e('a', 'obsolete', 5, { group: 'M', category: 'ai' }), e('b', 'obsolete', 1, { group: 'M', category: 'leftover' })], { minFraction: 0 });
  assert.deepEqual(mixed[0].sections.map(s => [s.category, s.tiles.map(t => t.id)]), [['ai', ['group:obsolete:M']]]);
});

test('boardColumns folds small cards into a rest card per category, never across categories', () => {
  const rows = [e('big', 'obsolete', 1000, { category: 'devcache' }),
    e('s1', 'obsolete', 1, { category: 'devcache' }), e('s2', 'obsolete', 1, { category: 'devcache' }),
    e('t1', 'obsolete', 1, { category: 'ai' }), e('t2', 'obsolete', 2, { category: 'ai' }), e('lone', 'obsolete', 1, { category: 'xcode' })];
  const [safe] = TilesCore.boardColumns(rows, { minFraction: 0.01 });
  const byCat = Object.fromEntries(safe.sections.map(s => [s.category, s.tiles.map(t => [t.id, t.label, t.entryIds.length])]));
  assert.deepEqual(byCat.devcache, [['item:big', 'big', 1], ['rest:obsolete:devcache', '其余 2 项', 2]]);
  assert.deepEqual(byCat.ai, [['rest:obsolete:ai', '其余 2 项', 2]]);
  assert.deepEqual(byCat.xcode, [['item:lone', 'lone', 1]], 'a single small card stays itself');
  const all = safe.sections.flatMap(s => s.tiles).flatMap(t => t.entryIds).sort();
  assert.deepEqual(all, rows.map(r => r.id).sort(), 'every row shows up exactly once');
});

test('functions never mutate their inputs', () => {
  const rows = [e('a', 'obsolete', 5, { group: 'G' }), e('b', 'obsolete', 5, { group: 'G' })];
  const snapshot = JSON.stringify(rows);
  const tiles = TilesCore.tierTiles(rows, { minFraction: 0 });
  const tileSnap = JSON.stringify(tiles);
  const checked = new Set(['a']);
  TilesCore.childTiles(rows, tiles[0].id, { minFraction: 0 });
  TilesCore.selectGroup(rows, tiles[0], checked, true);
  TilesCore.toggleTile(tiles[0], checked);
  TilesCore.selectionState(tiles[0], checked);
  TilesCore.selectedBytes(rows, checked);
  TilesCore.headlineBytes(rows);
  TilesCore.boardColumns(rows, { minFraction: 0 });
  assert.equal(JSON.stringify(rows), snapshot);
  assert.equal(JSON.stringify(tiles), tileSnap);
  assert.deepEqual([...checked], ['a']);
});

const fnode = (name, extra = {}) => ({
  path: `/r/${name}`, name, size: 10, tier: null, entryID: null, selectable: false,
  hasChildren: false, unreadable: false, ...extra,
});

test('folderTiles maps nodes to selectable items, grey folders and unreadable blocks', () => {
  const nodes = [
    fnode('cache', { size: 50, tier: 'rebuildable', entryID: 'e1', selectable: true, hasChildren: true }),
    fnode('proj', { size: 40, hasChildren: true }),
    fnode('flat', { size: 30 }),
    fnode('secret', { size: 0, unreadable: true }),
    { path: '/r/…', name: '其余', size: 5, tier: null, entryID: null, selectable: false, hasChildren: false, unreadable: false },
  ];
  const tiles = TilesCore.folderTiles(nodes);
  assert.deepEqual(tiles.map(t => t.id), ['item:e1', 'folder:/r/proj', 'folder:/r/flat', 'unreadable:/r/secret', 'rest:/r/…']);
  const [item, proj, flat, locked, rest] = tiles;
  assert.equal(item.kind, 'item');
  assert.equal(item.tier, 'rebuildable');
  assert.equal(item.selectable, true);
  assert.equal(item.drillable, false, 'an entry is selected, never drilled into');
  assert.deepEqual(item.entryIds, ['e1']);
  assert.deepEqual(item.selectableIds, ['e1']);
  assert.equal(item.label, 'cache');
  assert.equal(item.path, '/r/cache');
  assert.equal(item.size, 50);
  assert.equal(proj.kind, 'folder');
  assert.equal(proj.tier, null);
  assert.equal(proj.selectable, false);
  assert.equal(proj.drillable, true);
  assert.deepEqual(proj.entryIds, []);
  assert.deepEqual(proj.selectableIds, []);
  assert.equal(flat.drillable, false);
  assert.equal(locked.kind, 'unreadable');
  assert.equal(locked.selectable, false);
  assert.equal(locked.drillable, false);
  assert.equal(locked.size, 0);
  assert.equal(rest.kind, 'rest');
  assert.equal(rest.label, '其余');
  assert.equal(rest.selectable, false);
  assert.equal(rest.drillable, false);
  assert.equal(rest.path, '/r/…');
});

test('pathlessEntriesOnlyInTierView', () => {
  const rows = [e('d', 'obsolete', 5, { path: undefined, source: 'docker' })];
  assert.ok(TilesCore.tierTiles(rows).some(t => t.entryIds.includes('d')));
  assert.equal(TilesCore.folderTiles([]).length, 0);
  assert.equal(TilesCore.headlineBytes(rows).safe, 5);
});

test('toggleTile picks and unpicks a held item one by one; selectGroup still skips it', () => {
  const rows = [e('h', 'review', 5, { safetyHold: true }), e('g1', 'review', 5, { group: 'G', safetyHold: true }), e('g2', 'review', 5, { group: 'G' })];
  const tiles = TilesCore.tierTiles(rows, { minFraction: 0 });
  const item = tiles.find(t => t.id === 'item:h');
  const on = TilesCore.toggleTile(item, new Set());
  assert.deepEqual([...on], ['h']);
  assert.deepEqual([...TilesCore.toggleTile(item, on)], []);
  const group = tiles.find(t => t.id === 'group:review:G');
  assert.deepEqual([...TilesCore.selectGroup(rows, group, new Set(), true)], ['g2']);
  assert.deepEqual([...TilesCore.selectGroup(rows, item, new Set(), true)], [], 'group selection never picks a held entry');
});

test('folderTiles copies native selectable: locked-tier and unselectable entries stay unselectable', () => {
  const tiles = TilesCore.folderTiles([
    fnode('lk', { tier: 'locked', entryID: 'l1', selectable: false }),
    fnode('held', { tier: 'review', entryID: 'h1', selectable: false }),
    fnode('ok', { tier: 'obsolete', entryID: 'o1', selectable: true }),
  ]);
  assert.deepEqual(tiles.map(t => t.selectable), [false, false, true]);
  assert.deepEqual(tiles.map(t => t.tier), ['locked', 'review', 'obsolete']);
  assert.deepEqual(tiles[0].selectableIds, []);
  assert.equal(TilesCore.selectionState(tiles[2], new Set(['o1'])), 'all');
  assert.equal(TilesCore.selectionState(tiles[0], new Set(['l1'])), 'none');
  assert.equal(TilesCore.toggleTile(tiles[0], new Set()).size, 0);
  assert.deepEqual([...TilesCore.toggleTile(tiles[2], new Set())], ['o1']);
});

test('folderTiles keeps input order and skips nodes with a bad size', () => {
  const tiles = TilesCore.folderTiles([
    fnode('a', { size: 1 }), fnode('nan', { size: NaN }), fnode('neg', { size: -3 }),
    fnode('inf', { size: Infinity }), fnode('str', { size: '9' }), fnode('b', { size: 99 }),
    fnode('zero', { size: 0, unreadable: true }),
  ]);
  assert.deepEqual(tiles.map(t => t.id), ['folder:/r/a', 'folder:/r/b', 'unreadable:/r/zero']);
});

test('folderTiles does not mutate its input and tolerates a non-array', () => {
  const nodes = [fnode('a', { entryID: 'x', tier: 'obsolete', selectable: true })];
  const snap = JSON.stringify(nodes);
  TilesCore.folderTiles(nodes);
  assert.equal(JSON.stringify(nodes), snap);
  assert.deepEqual(TilesCore.folderTiles(null), []);
});

test('folderTiles never trusts native selectable for a locked-tier entry', () => {
  // 灰色/不能删的条目任何时候都不能选，即使原生端误报 selectable
  const [tile] = TilesCore.folderTiles([fnode('lk', { tier: 'locked', entryID: 'l1', selectable: true })]);
  assert.equal(tile.selectable, false);
  assert.deepEqual(tile.selectableIds, []);
  assert.equal(TilesCore.toggleTile(tile, new Set()).size, 0);
});

test('folderShare: freeable bytes inside a folder by tier, deduped, sizes known, path boundary respected', () => {
  const rows = [e('a', 'obsolete', 5, { path: '/p/a' }), e('b', 'rebuildable', 3, { path: '/p/b/c' }), e('n', 'obsolete', 2, { path: '/p/a/inner' }),
    e('r', 'review', 4, { path: '/p/r' }), e('x', 'obsolete', 9, { path: '/px' }), e('ap', 'obsolete', 7, { path: '/p/q', estimateIsApprox: true }),
    e('l', 'locked', 6, { path: '/p/l', selectable: false }), e('d', 'obsolete', 8, { path: undefined })];
  assert.deepEqual(TilesCore.folderShare(rows, '/p'), { safe: 5, optional: 3, review: 4, more: 8 });
  assert.deepEqual(TilesCore.folderShare(rows, '/p/'), TilesCore.folderShare(rows, '/p'));
  assert.deepEqual(TilesCore.folderShare(rows, '/none'), { safe: 0, optional: 0, review: 0, more: 0 });
  assert.deepEqual(TilesCore.folderShare(rows, null), { safe: 0, optional: 0, review: 0, more: 0 });
});
