#!/usr/bin/env python3
"""把 prototype/roomy-zoom-treemap.html 变成 app/Resources/index.html。

原型仍是唯一事实源。这里只做几处外科手术式替换，把"演示数据 + 假删除"
换成"native 桥来的真扫描 + 真进废纸篓"，渲染代码一行不碰。
任何一处锚点没找到就直接失败 —— 宁可构建挂掉，不要静默生成一个半吊子页面。
"""
import pathlib, sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
SRC = ROOT / "prototype" / "roomy-zoom-treemap.html"
DST = ROOT / "app" / "Resources" / "index.html"

s = SRC.read_text(encoding="utf-8")


def must_replace(old, new, label):
    global s
    if s.count(old) != 1:
        sys.exit(f"✗ 锚点『{label}』在原型里出现 {s.count(old)} 次，期望 1 次。原型改了？")
    s = s.replace(old, new, 1)


# 1) IIFE → 带参函数。SEED 从参数进来，LIVE 表示数据是真的
must_replace('(function () {\n  "use strict";',
             'function boot(SEED, LIVE, STATE) {\n  "use strict";', "IIFE 开头")

# 2) 摘出演示用的 SEED 字面量，挪到 boot 外面当浏览器回退
a = s.index("  const SEED = [\n")
b = s.index("  /* ═══════════ 长出几千个真实感子节点")
demo_seed = s[a:b].replace("  const SEED = [", "const DEMO_SEED = [", 1)
s = s[:a] + s[b:]

# 3) 假子节点只在演示数据上长
must_replace("  (function seedGrow() {\n    let seed = 20260918;",
             "  if (!LIVE) (function seedGrow() {\n    let seed = 20260918;", "seedGrow")

# 4) "未扫描"那块不算进保护区统计
# 可用空间留在树里（页面依赖 N.FREE），但布局面积按比例缩小；删完后它变大的动画依然成立
must_replace("      squarify(kids.map(k => ({ v: Math.max(k.s, 1e-4), k })), ix, iy, iw, ih)",
             "      squarify(kids.map(k => ({ v: Math.max(k.free && window.__freeScale ? k.s * window.__freeScale : k.s, 1e-4), k })), ix, iy, iw, ih)",
             "layout weight")
# 太长的名字（模拟器 UUID、哈希后缀）用省略号截断，而不是整个不画
must_replace("""          const lbl = dn(node);
          if (cx.measureText(lbl).width < w - 7) {""",
"""          let lbl = dn(node);
          if (cx.measureText(lbl).width > w - 7) { while (lbl.length > 2 && cx.measureText(lbl + "…").width > w - 7) lbl = lbl.slice(0, -1); lbl += "…"; }
          if (lbl.length > 2) {""", "label ellipsis")
# ── 已处理标记持久化：按路径存，选中/已看过互斥，变更即保存 ──
must_replace("""  const revOf = id => { if (!S.rev.size) return false; for (let n = N[id]; n; n = N[n.parent]) if (S.rev.has(n.id)) return true; return false; };""",
"""  const revOf = id => { if (!S.rev.size) return false; for (let n = N[id]; n; n = N[n.parent]) if (S.rev.has(n.id)) return true; return false; };

  // 已处理标记要跨会话存下来 —— 这个功能的全部意义就是"下次回来还知道处理到哪了"。
  // 节点 id 每次扫描都会变，所以按路径存。
  STATE = STATE || {}; STATE.reviewed = STATE.reviewed || {};
  const BY_PATH = {};
  Object.values(N).forEach(n => { if (n.p && n.id !== "root") BY_PATH[n.p] = n; });
  function persistRev() {
    const now = new Date().toISOString(), cur = {};
    S.rev.forEach(id => { const n = N[id]; if (n && n.p) cur[n.p] = STATE.reviewed[n.p] || now; });
    // 这次没扫到的旧标记保留，下次它回来时还认得
    Object.keys(STATE.reviewed).forEach(p => { if (!BY_PATH[p]) cur[p] = STATE.reviewed[p]; });
    STATE.reviewed = cur;
    clearTimeout(persistRev.t);
    persistRev.t = setTimeout(() => { try { window.__saveState({ reviewed: cur }); } catch (_) {} }, 300);
  }
  function revAge(n) {
    for (let x = n; x; x = N[x.parent]) {
      const at = x.p && STATE.reviewed[x.p];
      if (at) { const d = Math.round((Date.now() - Date.parse(at)) / 86400000); return d < 1 ? " · 今天看过" : ` · 你 ${d} 天前看过`; }
    }
    return "";
  }""", "revOf")

must_replace("""    S.sel.add(id);
    return true;
  }""", """    S.sel.add(id);
    persistRev();
    return true;
  }""", "toggle persist")
must_replace("""    if (S.rev.has(id)) { S.rev.delete(id); return true; }""",
             """    if (S.rev.has(id)) { S.rev.delete(id); persistRev(); return true; }""", "unmark persist")
must_replace("""    S.rev.add(id);
    return true;
  }""", """    S.rev.add(id);
    persistRev();
    return true;
  }""", "mark persist")

# 提示里带上"你 N 天前看过"
must_replace("""<kbd>X</kbd>/右键 ${S.rev.has(n.id) || revOf(n.id) ? "取消已看过" : "标记看过"}</div>`;""",
             """${(S.rev.has(n.id) || revOf(n.id)) ? `<kbd>X</kbd>/右键 取消已看过${revAge(n)}` : `<kbd>X</kbd>/右键 标记看过`}</div>`;""",
             "tip revAge")

# 启动时应用存下来的标记（与默认勾选互斥：你决定留着的，不再默认塞进清单）
must_replace("""  RULES_N.forEach(n => { if (n.risk === "green") S.sel.add(n.id); });""",
             """  RULES_N.forEach(n => { if (n.risk === "green") S.sel.add(n.id); });
  Object.keys(STATE.reviewed).forEach(p => {
    const n = BY_PATH[p]; if (!n || n.free || n.id === "root") return;
    normalize(S.sel, n.id); S.sel.delete(n.id); S.rev.add(n.id);
  });""", "apply persisted")

must_replace('    $("#rest").textContent = fmt(rest) + " GB";',
             '    $("#rest").textContent = fmt(LIVE && window.__disk ? window.__disk.unscanned : rest) + " GB";',
             "HUD rest")
must_replace("  const LOCKED = Object.values(N).filter(n => n.lock);",
             "  const LOCKED = Object.values(N).filter(n => n.lock && !n.unscanned);", "LOCKED")

# 5) 真删除：先进废纸篓，再碎裂重排；失败的单独说清楚
must_replace('''  function execute(sc, items, tot) {
    sc.classList.add("out");''', r'''  // 选中的可能是一层容器，展开成真正能删的叶子路径
  function leafPaths(n) {
    if (n.lock || n.free) return [];
    const k = kidsOf(n);
    if (!k.length) return n.h != null ? [n] : [];
    return k.flatMap(leafPaths);
  }

  function execute(sc, items, tot) {
    if (!LIVE) { applyRemoval(sc, items, tot); return; }
    const leaves = items.flatMap(leafPaths);
    const paths = leaves.map(n => n.p);
    sc.querySelector(".sf .g").textContent = "正在移到废纸篓…";
    native.call("trash", { paths }).then(res => {
      const okSet = new Set(res.results.filter(r => r.ok).map(r => r.path));
      const failed = res.results.filter(r => !r.ok);
      // 一个容器里只要有叶子失败，就不把整个容器画成消失
      const okItems = items.filter(n => leafPaths(n).every(l => okSet.has(l.p)));
      const okTot = okItems.reduce((a, n) => a + freed(n), 0);
      // 记进操作日志的来源标签
      applyRemoval(sc, okItems, okTot);
      if (failed.length) setTimeout(() => showFailures(failed), RM ? 30 : 1200);
    }).catch(e => {
      sc.querySelector(".sf .g").innerHTML =
        `<span style="color:#FF9A5A">没有删任何东西：${e.message}</span>`;
      sc.querySelector("#no").disabled = false;
      sc.querySelector("#no").textContent = "关闭";
    });
  }

  // 没有客服，所以每个失败都要自己说清楚：哪一项、为什么、你能怎么办
  function showFailures(failed) {
    const sc = document.createElement("div"); sc.className = "scrim soft";
    sc.innerHTML = `<div class="sheet">
      <div class="sh"><div class="k">有 ${failed.length} 项没能移进废纸篓</div>
        <div class="h">它们还在原地，一个字节都没动</div></div>
      <div class="rw">${failed.map(f => `<div class="pr">
          <span class="d" style="background:#FF9A5A"></span>
          <div><div class="a">${(f.path || "").split("/").pop()}</div>
               <div class="b">${f.error}</div></div>
          <button class="btn" data-p="${encodeURIComponent(f.path)}" style="font-size:11px;padding:5px 10px">在 Finder 显示</button>
        </div>`).join("")}</div>
      <div class="sf"><span class="g">常见原因：文件正被别的程序占用、权限不足、或者刚被移走了。去 Finder 里看一眼最直接。</span>
        <button class="btn p" id="ok">知道了</button></div></div>`;
    document.body.appendChild(sc);
    sc.querySelectorAll("button[data-p]").forEach(b => b.onclick = () =>
      native.call("reveal", { path: decodeURIComponent(b.dataset.p) }).catch(() => {}));
    sc.querySelector("#ok").onclick = () => sc.remove();
  }

  function applyRemoval(sc, items, tot) {
    sc.classList.add("out");''', "execute")

# 6) 结尾：关掉 boot，挂上加载器

LOADER = r'''
/* ═══════════ 数据加载器：真扫描 → boot；不在 app 里就用演示数据 ═══════════ */
const HUES = { models: 14, sess: 36, mobile: 352, cache: 24 };
const GB = 1073741824;

function seedFromScan(r) {
  let idx = 0;
  const layers = r.layers.map((L, li) => ({
    id: "L" + (li + 1), n: L.name, p: L.moat ? "规则层 · 护城河" : "规则层 · 入场券",
    warm: 1, hue: HUES[L.key] ?? 200,
    kids: L.items.map(it => {
      const s = it.size / GB;
      const age = it.mtimeDays != null ? `改于 ${it.mtimeDays} 天前` : "";
      const base = { id: "i" + (++idx), n: it.name, p: it.path, s, kind: L.key, gen: true, rule: it.rule };
      if (it.risk === "lock") return { ...base, lock: it.note || it.evidence };
      if (!it.undo)          return { ...base, lock: it.hard };          // V1 不走官方命令，只报告
      const cost = it.note || ({ free: "自动重建，无感", cheap: "本地重建，分钟级", costly: "要重新下载或找不回" }[it.rebuild] || "");
      return { ...base, h: s, ev: [it.evidence, age].filter(Boolean).join(" · "),
               how: "移到废纸篓", cost, undo: 1, warn: it.risk === "amber" ? 1 : 0 };
    })
  })).filter(L => L.kids.length);

  // V1 只扫规则区。整盘的"未扫描 / 可用"不进地图 —— 真机上它占 85% 画面，会把有价值的部分挤成一条。
  // 这两个数字改放到右上 HUD 里（见 boot 后的 DOM 补丁）。
  const rules = r.summary.total / GB, used = r.machine.diskUsed / GB, free = r.machine.diskFree / GB;
  window.__disk = { unscanned: Math.max(0, used - rules), free, used, total: r.machine.diskTotal / GB };
  window.__freeScale = free > 0 ? Math.min(1, (rules * 0.06) / free) : 1;   // 可用空间在图上占约 6%
  // 可用空间要留在地图里：页面多处依赖 N.FREE（底部量表、删完后可用空间当场变大）
  layers.push({ id: "FREE", n: "可用空间", p: "—", s: free, free: 1 });
  return layers;
}

function overlay(text) {
  const el = document.createElement("div");
  el.style.cssText = "position:fixed;inset:0;z-index:200;display:grid;place-items:center;background:#050A0F;color:#E9F1F7;font:14px/1.6 -apple-system,'PingFang SC',sans-serif";
  el.innerHTML = `<div style="text-align:center;max-width:460px;padding:0 24px">
    <div style="font-size:11px;letter-spacing:.22em;color:#4A5D6E;margin-bottom:10px">腾地儿 · 正在看你的磁盘</div>
    <div id="ovMain" style="font-size:20px;font-weight:600;letter-spacing:-.01em">${text}</div>
    <div id="ovSub" style="color:#7D93A6;font-size:12px;margin-top:8px;min-height:18px"></div>
    <div style="margin:18px auto 0;width:260px;height:3px;background:#101A24;border-radius:2px;overflow:hidden">
      <div id="ovBar" style="height:100%;width:2%;background:#FFC658;transition:width .3s"></div></div>
    <div style="color:#4A5D6E;font-size:11px;margin-top:16px">只读扫描，不会删除任何东西。第一次约 10 秒，之后有缓存会快很多。</div>
  </div>`;
  document.body.appendChild(el);
  return {
    update(rule, done, total) {
      el.querySelector("#ovSub").textContent = `${rule} · ${done} / ${total}`;
      el.querySelector("#ovBar").style.width = Math.max(2, done / total * 100) + "%";
    },
    fail(msg) {
      el.querySelector("#ovMain").textContent = "扫描没有完成";
      el.querySelector("#ovSub").innerHTML = `<span style="color:#FF9A5A">${msg}</span><br><br>
        通常是缺少「完全磁盘访问」权限。到 系统设置 → 隐私与安全性 → 完全磁盘访问 里勾上腾地儿，然后重开。`;
      el.querySelector("#ovBar").style.background = "#FF9A5A";
    },
    remove() { el.remove(); }
  };
}

function patchDiskHUD() {
  const d = window.__disk; if (!d) return;
  const rest = document.querySelector(".tr .rest");
  // #rest 之后不再写单位：renderHUD 每次都会把 "364 GB" 整个写进 #rest
  if (rest) rest.innerHTML = `未扫描 <b class="m" id="rest">${d.unscanned.toFixed(0)} GB</b> · 可用 <b class="m">${d.free.toFixed(0)}</b> GB · 整盘 ${d.total.toFixed(0)} GB`;
  const t = document.querySelector(".tl .ttl"); if (t) t.textContent = "腾地儿 · 规则区全景 — MACINTOSH HD";
}

function staleBadge(scannedAt) {
  const el = document.createElement("div");
  const mins = Math.max(0, Math.round((Date.now() - Date.parse(scannedAt)) / 60000));
  const when = mins < 1 ? "刚刚" : mins < 60 ? `${mins} 分钟前` : mins < 1440 ? `${Math.round(mins / 60)} 小时前` : `${Math.round(mins / 1440)} 天前`;
  // 并进左侧面板当"扫描状态"一行，而不是浮在地图上盖住层标题
  el.style.cssText = "margin-top:5px;font-size:10.5px;color:#7D93A6;display:flex;gap:8px;align-items:center;white-space:nowrap";
  el.innerHTML = `扫描于 ${when} <button id="rescan" style="font:inherit;font-size:10px;color:#FFC658;background:none;border:1px solid rgba(255,198,88,.4);border-radius:999px;padding:1px 8px;cursor:pointer">重新扫描</button>`;
  (document.querySelector(".tl .plate") || document.body).appendChild(el);
  el.querySelector("#rescan").onclick = async () => {
    el.querySelector("#rescan").textContent = "扫描中…";
    el.querySelector("#rescan").disabled = true;
    try { await native.call("scan"); location.reload(); }
    catch (e) { el.querySelector("#rescan").textContent = "失败：" + e.message; }
  };
}

const LS_KEY = "roomy.state";
async function loadState() {
  if (window.native && native.available) { try { return (await native.call("loadState")) || {}; } catch (_) { return {}; } }
  try { return JSON.parse(localStorage.getItem(LS_KEY) || "{}"); } catch (_) { return {}; }
}
window.__saveState = obj => {
  if (window.native && native.available) return native.call("saveState", obj);
  try { localStorage.setItem(LS_KEY, JSON.stringify(obj)); } catch (_) {}
};

(async function main() {
  const STATE = await loadState();
  if (!(window.native && native.available)) { boot(DEMO_SEED, false, STATE); return; }
  try {
    const cached = await native.call("lastScan");
    if (cached) { boot(seedFromScan(cached), true, STATE); patchDiskHUD(); staleBadge(cached.scannedAt); return; }
    const ov = overlay("第一次扫描");
    native.on("scanProgress", p => ov.update(p.rule, p.done, p.total));
    const r = await native.call("scan");
    ov.remove();
    boot(seedFromScan(r), true, STATE); patchDiskHUD();
  } catch (e) {
    overlay("").fail(e.message);
  }
})();
'''

must_replace("  requestAnimationFrame(frame);\n})();\n</script>",
             "  requestAnimationFrame(frame);\n}\n\n" + demo_seed + LOADER + "</script>", "IIFE 结尾")

# 原型按 Artifact 规范不带 doctype/charset（发布时由平台补）。WKWebView 没这个待遇，
# 少了 charset 会按 Latin-1 解码，整页中文变乱码。
HEAD = ('<!doctype html>\n<html lang="zh-CN"><head><meta charset="utf-8">\n'
        '<meta name="viewport" content="width=device-width, initial-scale=1">\n'
        '<style>[hidden]{display:none!important}</style>\n'
        '<script>window.__errors=[];addEventListener("error",e=>__errors.push(String(e.message)+" @"+e.lineno));</script></head><body>\n')
# app 端布局覆盖：HUD 不再浮在地图上盖住层标题，改成一条顶栏，地图从顶栏下方开始。
# 放在 body 末尾以压过页面自己的样式。原型保持浮层观感，这里只影响 app。
APP_CSS = """
<style>
  .screen #map { top: 84px; }
  .screen .hud.tl { left: 12px; top: 9px; max-width: 44%; }
  .screen .hud.tl .plate { padding: 6px 12px; }
  .screen .hud.tl .ttl { font-size: 11px; letter-spacing: .18em; }
  .screen .hud.tl .path { margin-top: 2px; font-size: 10.5px; }
  .screen .hud.tl .demobadge { margin-top: 4px; padding: 2px 8px; font-size: 10px; }
  .screen .hud.tr { right: 52px; top: 17px; text-align: left; }
  .screen .hud.tr .plate { display: flex; align-items: center; gap: 14px; padding: 6px 12px; }
  .screen .hud.tr .lab { display: none; }
  .screen .hud.tr .big { font-size: 24px; white-space: nowrap; }
  .screen .hud.tr .big::before { content: "可腾出"; font-size: 9.5px; color: #4A5D6E; letter-spacing: .2em;
                                  font-weight: 500; margin-right: 6px; vertical-align: 5px; }
  .screen .hud.tr .tiers { display: flex; gap: 10px; margin-top: 0; white-space: nowrap; }
  .screen .hud.tr .rest { margin-top: 0; padding-top: 0; border-top: 0; white-space: nowrap;
                          border-left: 1px solid rgba(80,110,135,.35); padding-left: 12px; }
  .screen .hud.tr .force { margin-top: 0; }
  .screen .hud.zoomer { top: calc(50% + 42px); }
  @media (max-width: 1180px) { .screen .hud.tr .rest { display: none; } }
</style>
"""
s = HEAD + s + APP_CSS + "\n</body></html>\n"

DST.parent.mkdir(parents=True, exist_ok=True)
DST.write_text(s, encoding="utf-8")
print(f"✓ {DST.relative_to(ROOT)}  ({len(s.splitlines())} 行，来自 {SRC.relative_to(ROOT)})")
