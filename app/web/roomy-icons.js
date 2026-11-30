(function(root){
 'use strict';
 const paths={
  history:'M3 11a9 9 0 1 1 2.7 7M3 4v7h7M12 7v5l3 2',
  log:'M6 3h12v18H6zM9 7h6M9 11h6M9 15h4',
  shield:'M12 3 3 7v5c0 5 9 9 9 9s9-4 9-9V7zM8 12l3 3 5-6',
  disk:'M5 4h14l3 12v4H2v-4zM2 16h20M16 18h.01M19 18h.01',
  cache:'M7 5h10v14H7zM10 2v3M14 2v3M10 19v3M14 19v3M4 8h3M4 12h3M4 16h3M17 8h3M17 12h3M17 16h3',
  folder:'M3 6h6l2 2h10v12H3z',
  check:'m5 12 4 4L19 6',
  review:'M12 3 2 21h20zM12 9v5M12 17h.01',
  trash:'M3 6h18M9 6V3h6v3M6 6l1 15h10l1-15M10 10v7M14 10v7',
  search:'M10 17a7 7 0 1 0 0-14 7 7 0 0 0 0 14m5-2 6 6',
  info:'M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20m0-12v7m0-11h.01',
  model:'m12 2 10 5v10l-10 5L2 17V7zm-10 5 10 5 10-5M12 12v10',
  clear:'m6 6 12 12M6 18 18 6',
  spark:'m12 3 2.5 6.5L21 12l-6.5 2.5L12 21l-2.5-6.5L3 12l6.5-2.5z'
 };
 function icon(name){const svg=document.createElementNS('http://www.w3.org/2000/svg','svg');svg.setAttribute('viewBox','0 0 24 24');svg.setAttribute('class','ui-icon');svg.setAttribute('aria-hidden','true');svg.setAttribute('focusable','false');const p=document.createElementNS(svg.namespaceURI,'path');p.setAttribute('d',paths[name]||paths.folder);svg.append(p);return svg;}
 root.RoomyIcons={icon};
})(window);
