const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

function loadPageScripts({ languages = [], saved, nativeConfig } = {}) {
  const context = vm.createContext({
    navigator: { languages }, RoomyLanguageConfig: nativeConfig,
    localStorage: { getItem: () => saved ?? null }
  });
  for (const file of ['localization-en.js', 'i18n.js', 'maintenance-ui.js']) {
    const source = fs.readFileSync(path.join(__dirname, '../web', file), 'utf8');
    vm.runInContext(source, context, { filename: file });
  }
  return context;
}

test('without a saved language the first supported system language controls the interface', () => {
  for (const [languages, expected] of [
    [['fr-FR', 'zh-Hans-CN', 'en-US'], 'zh-Hans'],
    [['en-GB', 'zh-CN'], 'en'],
    [['fr-FR'], 'en'],
    [[], 'en']
  ]) {
    const { RoomyI18n } = loadPageScripts({ languages });
    assert.equal(RoomyI18n.selection, 'auto');
    assert.equal(RoomyI18n.language, expected);
    assert.equal(RoomyI18n.msg('空间地图'), expected === 'en' ? 'Space Map' : '空间地图');
  }
});

test('explicit native selection wins over browser storage and native system language drives auto', () => {
  const options = { languages: ['zh-CN'], saved: 'zh-Hans' };
  assert.equal(loadPageScripts({...options, nativeConfig:{selection:'en'}}).RoomyI18n.language, 'en');
  assert.equal(loadPageScripts({...options, nativeConfig:{selection:'auto',language:'en'}}).RoomyI18n.language, 'en');
  assert.equal(loadPageScripts({languages:['en-US'],saved:'zh-Hans'}).RoomyI18n.language, 'zh-Hans');
});

test('the daily disk panel localizes measured space, trend uncertainty and reserve forecasts', async () => {
  const { MaintenanceUI } = loadPageScripts({ languages: ['en-US'] });
  const elements = new Map();
  const document = { getElementById(id) {
    if (!elements.has(id)) elements.set(id, {addEventListener(){}});
    return elements.get(id);
  }};
  let result = { reports: [] };
  const calls = [];
  const ui = MaintenanceUI.create({document,native:{
    on(){}, async call(method){ calls.push(method); return result; }
  }});
  const render = async () => {
    await ui.loadGrowth();
    const panel = document.getElementById('dailyDisk');
    assert.equal(panel.hidden,false);
    assert.doesNotMatch(panel.textContent,/[\u3400-\u9fff]/);
    return panel.textContent;
  };
  assert.match(await render(), /No daily internal disk readings/);
  const GiB = 1024 ** 3;
  result.disk = {day:'2026-05-10',availableBytes:40*GiB,thresholdBytes:20*GiB,
    changeBytes:-2*GiB,hasTrend:false,daysToThreshold:null};
  assert.match(await render(),/2026-05-10.*40 GiB.*-2 GiB.*7 days/);
  result.disk.hasTrend = true;
  assert.match(await render(), /does not predict/);
  result.disk.daysToThreshold = 10;
  assert.match(await render(), /10 days until 20 GiB/);
  Object.assign(result.disk, {availableBytes:19*GiB,daysToThreshold:0,changeBytes:GiB});
  assert.match(await render(), /19 GiB.*\+1 GiB.*Reached the 20 GiB reserve threshold/);
  assert.ok(calls.every(method => method === 'maintenanceGrowth'));
});

test('the unmounted anonymous Docker volume warning reads in English', () => {
  const { RoomyI18n } = loadPageScripts({ languages: ['en-US'] });
  const evidence = '匿名卷，当前没有容器挂载；不带 -v 运行的数据库（比如 docker run postgres）数据就存在这种卷里，删除后无法恢复';
  const text = RoomyI18n.payload({ evidence }).evidence;
  assert.doesNotMatch(text, /[\u3400-\u9fff]/, text);
  assert.match(text, /database/);
  assert.match(text, /cannot be undone/);
});
