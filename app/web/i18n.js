// GUI localization boundary. It translates authored messages, never IDs, paths, commands or permissions.
(function (root, factory) {
  const api = factory(root, typeof module === 'object' && module.exports ? require('./localization-en.js') : root.RoomyEnglishCatalog);
  if (typeof module === 'object' && module.exports) module.exports = api;
  else root.RoomyI18n = api;
})(typeof globalThis !== 'undefined' ? globalThis : this, function (root, catalog) {
  'use strict';
  const KEY = 'roomy.language.v1', RELOAD = 'roomy.language.reload.v1';
  const choices = ['auto', 'zh-Hans', 'en'];
  const runs = /[\u3400-\u9fff\u3000-\u303f\uff00-\uffef…·→— \t\n\r]+/g;
  const han = /[\u3400-\u9fff]/;
  const patterns = (catalog.patterns || []).map(parts => ({parts,
    regex: new RegExp('^'+parts.map(part=>part.replace(/[.*+?^${}()|[\]\\]/g,'\\$&')).join('([\\s\\S]*?)')+'$')}));
  function resolve(selection, preferred) {
    if (selection === 'en' || selection === 'zh-Hans') return selection;
    const languages = Array.isArray(preferred) ? preferred : [preferred || 'en'];
    for (const raw of languages) {
      const language = String(raw).toLowerCase().split(/[-_]/)[0];
      if (language === 'zh') return 'zh-Hans';
      if (language === 'en') return 'en';
    }
    return 'en';
  }
  function create(options = {}) {
    const storage = options.storage;
    let saved;
    try { saved = storage?.getItem(KEY); } catch (_) { /* Native preference remains authoritative on next launch. */ }
    let selection = choices.includes(options.selection) ? options.selection : choices.includes(saved) ? saved : 'auto';
    const preferred = options.preferredLanguages || ['en'];
    const language = () => resolve(selection, preferred);
    function english(source) {
      if (Object.prototype.hasOwnProperty.call(catalog.overrides || {}, source)) return catalog.overrides[source];
      if (Object.prototype.hasOwnProperty.call(catalog.phrases || {}, source)) return catalog.phrases[source];
      for (const [key, value] of Object.entries(catalog.fragments || {}).sort((a,b)=>b[0].length-a[0].length)) source = source.split(key).join(value);
      return source.replace(runs, (raw, offset, whole) => {
        if (!han.test(raw)) return raw;
        const key = raw.trim(), value = catalog.phrases?.[key];
        if (value === undefined) return raw;
        let translated = raw.slice(0, raw.indexOf(key)) + value + raw.slice(raw.indexOf(key) + key.length);
        if (/[A-Za-z0-9]$/.test(whole.slice(0,offset)) && /^[A-Za-z]/.test(translated)) translated=' '+translated;
        if (/[A-Za-z0-9]$/.test(translated) && /^[A-Za-z]/.test(whole.slice(offset+raw.length))) translated+=' ';
        return translated;
      });
    }
    function msg(parts, ...values) {
      const tagged = Array.isArray(parts);
      const source = tagged ? parts.map((part, index) => part + (index < values.length ? `{${index}}` : '')).join('') : String(parts ?? '');
      const translated = language() === 'en' ? english(source) : source;
      // Insert values after translation: a Chinese filename, path or app name is never passed through a catalog.
      return tagged ? translated.replace(/\{(\d+)\}/g, (token, index) => Number(index) < values.length ? String(values[Number(index)]) : token) : translated;
    }
    function nativeText(value) {
      const source = String(value ?? '');
      if (language() !== 'en') return source;
      for (const {parts,regex} of patterns) {
        const match=regex.exec(source);
        if (match) return msg(parts,...match.slice(1));
      }
      // Native diagnostics may append a real path. Preserve its complete line, including spaces and Chinese names.
      return source.split('\n').map(line => {
        const match = /(^|[\s:：("'（])(?:~\/|\/)/.exec(line);
        if (!match) return english(line);
        const start = match.index + match[1].length;
        const prefix = line.slice(0, start), remainder = line.slice(start);
        return english(prefix) + remainder;
      }).join('\n');
    }
    function nativeTitle(value) {
      const source = String(value ?? '');
      if (language() !== 'en') return source;
      // Only known generated cleanup labels qualify. User-authored application and folder names stay unchanged.
      return catalog.nativeTitles?.[source] ?? source;
    }
    function payload(value, key = '') {
      if (Array.isArray(value)) return value.map(item => payload(item, key));
      if (value && typeof value === 'object') {
        const out=Object.fromEntries(Object.entries(value).map(([name, item]) => [name, payload(item, name)]));
        if(language()==='en' && typeof value.source==='string' && typeof value.id==='string' && value.tier){
          const group=value.group||'',title=value.title||'';
          if(value.source==='rule' && catalog.nativeTitles?.[group]) {
            out.displayGroup=catalog.nativeTitles[group];
            if(title.startsWith(group+' · ')) out.title=out.displayGroup+title.slice(group.length);
          }else if(!['appcache','appdata','worktree','manual','uninstall'].includes(value.source)) {
            out.displayGroup=catalog.nativeTitles?.[group]||group;
            // Simulator/device names and labels remain captured values in authored title templates.
            out.title=nativeText(title);
          }else if(value.source==='uninstall') out.title=nativeText(title);
        }
        if(language()==='en' && Array.isArray(value.categories) && value.appSupportPath){
          out.categories=out.categories.map(row=>({...row,title:english(row.title)}));
        }
        return out;
      }
      // Presentation diagnostics only. Never touch names, paths, IDs, rules, command arguments or authorization tokens.
      if (typeof value === 'string' && ['reason','detail','message','warning','warnings','notices','error','hint','advice','tierReason','lockReason','evidence','blurb','blockReason','protectionError','preferenceWarning','codeRootWarnings','actionLabel','tierTitle','fromTierTitle','originText'].includes(key)) return nativeText(value);
      return value;
    }
    function applyStatic(doc) {
      if (!doc?.body) return;
      doc.documentElement.lang = language();
      if (language() === 'zh-Hans') return;
      const walker = doc.createTreeWalker(doc.body, 4);
      const nodes = [];
      while (walker.nextNode()) nodes.push(walker.currentNode);
      for (const node of nodes) {
        if (node.parentElement?.closest('script,style,pre,code,kbd,[data-i18n-ignore]')) continue;
        node.nodeValue = english(node.nodeValue);
      }
      for (const node of doc.querySelectorAll('[title],[aria-label],[placeholder],[alt]')) {
        if (node.closest('[data-i18n-ignore]')) continue;
        for (const attribute of ['title', 'aria-label', 'placeholder', 'alt']) {
          if (node.hasAttribute(attribute)) node.setAttribute(attribute, english(node.getAttribute(attribute)));
        }
      }
      // Only authored initial defaults; controllers and user edits have not run yet.
      for (const node of doc.querySelectorAll('input[value]:not([type=password])')) {
        if (!node.closest('[data-i18n-ignore]')) node.value = english(node.getAttribute('value'));
      }
      doc.title = 'Roomy';
    }
    function setSelection(value) {
      if (!choices.includes(value)) throw new Error('Unsupported language');
      selection = value;
      try { storage?.setItem(KEY, value); } catch (_) { /* Native preference also persists explicit choices. */ }
      return language();
    }
    return { msg, nativeText, nativeTitle, payload, applyStatic, setSelection, resolve,
      get selection() { return selection; }, get language() { return language(); },
      get locale() { return language() === 'en' ? 'en-US' : 'zh-CN'; } };
  }
  let storage;
  try { storage = root.localStorage; } catch (_) { /* A denied web store does not disable localization. */ }
  const config = root.RoomyLanguageConfig || {};
  const active = create({storage, selection: config.selection, preferredLanguages: config.language ? [config.language] : root.navigator?.languages || [root.navigator?.language || 'en']});
  active.create = create;
  active.KEY = KEY;
  active.markLanguageReload = () => { try { root.sessionStorage?.setItem(RELOAD, '1'); } catch (_) {} };
  active.consumeLanguageReload = () => {
    try { const value = root.sessionStorage?.getItem(RELOAD) === '1'; root.sessionStorage?.removeItem(RELOAD); return value; }
    catch (_) { return false; }
  };
  return active;
});
