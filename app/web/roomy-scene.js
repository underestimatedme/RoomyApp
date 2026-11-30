(function (root, factory) {
  const api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  if (root) root.RoomyScene = api;
})(typeof window !== 'undefined' ? window : globalThis, function () {
  'use strict';
  const UNIT = {x:0,y:0,width:1,height:1};
  const palette = ['#4ea382','#668ad5','#d99a5f','#be6e75','#8b75ae','#839486','#4f95a1'];
  const keyOf = node => node.path || node.id;
  const lerp = (a,b,t) => a+(b-a)*t;
  const mixRect = (a,b,t) => Object.fromEntries(Object.keys(UNIT).map(k=>[k,lerp(a[k],b[k],t)]));
  const transform = (rect,from,to) => ({
    x:to.x+(rect.x-from.x)*to.width/Math.max(1e-9,from.width),
    y:to.y+(rect.y-from.y)*to.height/Math.max(1e-9,from.height),
    width:rect.width*to.width/Math.max(1e-9,from.width),
    height:rect.height*to.height/Math.max(1e-9,from.height),
  });
  function camera(value) {
    const z=Math.max(1,Math.min(8,Number(value.z)||1));
    return {x:Math.max(0,Math.min(1-1/z,Number(value.x)||0)),
      y:Math.max(0,Math.min(1-1/z,Number(value.y)||0)),z};
  }
  const project = (r,c) => ({x:(r.x-c.x)*c.z,y:(r.y-c.y)*c.z,width:r.width*c.z,height:r.height*c.z});
  function hash(s){let n=2166136261;for(const c of s)n=Math.imul(n^c.charCodeAt(0),16777619);return n>>>0;}

  // The scene uses normalized rectangles. Only the renderer converts them to pixels;
  // text and hit testing therefore never inherit a canvas zoom transform.
  class Scene {
    constructor(root) {
      this.width=1000;this.height=700;this.camera=camera({z:1});this.query='';
      this.history=[];this.future=[];this.topologies=new Map();this.colors=new Map();
      this.reducedMotion=false;this.motion=null;this.gesture=null;this.pendingRoot=null;this.pendingSize=null;
      this.indexTree(root);this.currentKey=keyOf(root);this.display=this.build();
    }
    indexTree(root) {
      this.root=root;this.index=new Map();this.parents=new Map();this.depths=new Map();
      const walk=(node,parent,depth,branch)=>{
        const key=keyOf(node);this.index.set(key,node);this.parents.set(key,parent);this.depths.set(key,depth);
        if(!this.colors.has(key))this.colors.set(key,palette[hash(branch||key)%palette.length]);
        for(const child of node.children||[])walk(child,key,depth+1,depth===0?keyOf(child):branch);
      };
      walk(root,null,0,null);
      for(const key of this.topologies.keys())if(!this.index.has(key))this.topologies.delete(key);
      for(const key of this.colors.keys())if(!this.index.has(key))this.colors.delete(key);
    }
    get current(){return this.index.get(this.currentKey);}
    get isAnimating(){return !!this.motion;}
    node(key){return this.index.get(key)||null;}
    key(node){return keyOf(node);}
    ancestors(key=this.currentKey){const keys=[];while(key){keys.unshift(key);key=this.parents.get(key);}return keys;}
    state(){return {key:this.currentKey,camera:{...this.camera},query:this.query};}
    // Keep the split topology between scans. Changing sizes adjusts boundaries,
    // rather than sorting siblings into new positions on every snapshot.
    layout(parent,rect,query='') {
      let candidates=parent.children||[];
      if(query){const matches=[],q=query.toLocaleLowerCase();const search=nodes=>{for(const n of nodes){if(`${n.name} ${n.path||''}`.toLocaleLowerCase().includes(q))matches.push(n);else search(n.children||[]);}};search(candidates);candidates=matches;}
      const nodes=candidates.filter(n=>n.size>0);
      const map=new Map(nodes.map(n=>[keyOf(n),n]));
      const cacheKey=keyOf(parent)+(query?'\0'+query:'');
      const prune=t=>!t?null:typeof t==='string'?(map.has(t)?t:null):(()=>{const a=prune(t.a),b=prune(t.b);return a&&b?{...t,a,b}:a||b;})();
      let tree=prune(this.topologies.get(cacheKey));const included=new Set();
      const collect=t=>{if(typeof t==='string')included.add(t);else if(t){collect(t.a);collect(t.b);}};collect(tree);
      const make=(list,r)=>{
        if(!list.length)return null;if(list.length===1)return keyOf(list[0]);
        const half=list.reduce((s,n)=>s+n.size,0)/2;let sum=0,i=0;
        while(i<list.length-1&&sum<half)sum+=list[i++].size;
        const axis=r.width*this.width>=r.height*this.height?'x':'y';
        const sub={...r,[axis==='x'?'width':'height']:r[axis==='x'?'width':'height']/2};
        return {a:make(list.slice(0,i),sub),b:make(list.slice(i),sub),axis};
      };
      const added=nodes.filter(n=>!included.has(keyOf(n))).sort((a,b)=>b.size-a.size);
      if(added.length)tree=tree?{a:tree,b:make(added,rect),axis:rect.width*this.width>=rect.height*this.height?'x':'y'}:make(added,rect);
      if(!query)this.topologies.set(cacheKey,tree);
      const sizes=new Map();const weigh=t=>{if(!t)return 0;const size=typeof t==='string'?map.get(t).size:weigh(t.a)+weigh(t.b);sizes.set(t,size);return size;};weigh(tree);
      const out=[];const split=(t,r)=>{
        if(!t)return;if(typeof t==='string'){out.push({node:map.get(t),rect:r});return;}
        const ratio=sizes.get(t.a)/sizes.get(t),horizontal=t.axis==='x',dim=horizontal?'width':'height',pos=horizontal?'x':'y';
        const gap=Math.min(6/(horizontal?this.width:this.height),r[dim]*.1),length=r[dim]-gap;
        split(t.a,{...r,[dim]:length*ratio});split(t.b,{...r,[pos]:r[pos]+length*ratio+gap,[dim]:length*(1-ratio)});
      };split(tree,rect);return out;
    }
    build() {
      const result=[],padX=8/this.width,padY=8/this.height;
      const add=(node,rect,parentKey,interactive,preview)=>{
        const key=keyOf(node);result.push({key,node,rect:project(rect,this.camera),parentKey,interactive,
          opacity:1,label:preview ? .72 : 1,preview:!!preview,color:this.colors.get(key),depth:this.depths.get(key)});
      };
      for(const box of this.layout(this.current,{x:padX,y:padY,width:1-2*padX,height:1-2*padY},this.query)){
        add(box.node,box.rect,this.currentKey,true,false);
        const r=box.rect;
        if(r.width*this.width*this.camera.z<90||r.height*this.height*this.camera.z<85)continue;
        const inner={x:r.x+padX,y:r.y+38/this.height,width:Math.max(0,r.width-2*padX),height:Math.max(0,r.height-46/this.height)};
        for(const child of this.layout(box.node,inner).slice(0,32))add(child.node,child.rect,keyOf(box.node),false,true);
      }
      return result;
    }
    frame(now) {
      if(!this.motion)return this.display;
      if(this.gesture)now=this.gesture.started;
      const m=this.motion,t=Math.min(1,Math.max(0,(now-m.start)/420));
      // Critically damped response, normalized to arrive exactly at the target.
      const response=x=>1-(1+8*x)*Math.exp(-8*x),p=response(t)/response(1);
      this.display=m.pairs.map(({a,b})=>({...b,rect:mixRect(a.rect,b.rect,p),opacity:lerp(a.opacity,b.opacity,p),label:lerp(a.label,b.label,p)}));
      if(t===1){this.display=m.target;this.motion=null;}
      return this.display;
    }
    retarget(target,now,context={}) {
      const source=this.frame(now),old=new Map(source.map(e=>[e.key,e])),next=new Map(target.map(e=>[e.key,e]));
      const planned=this.motion?.target||source;
      const unchanged=planned.length===target.length&&planned.every(e=>{
        const n=next.get(e.key);return n&&n.preview===e.preview&&n.label===e.label&&Object.keys(UNIT).every(k=>Math.abs(n.rect[k]-e.rect[k])<1e-10);
      });
      if(unchanged){
        if(this.motion){this.motion.target=target;for(const pair of this.motion.pairs){const n=next.get(pair.b.key);if(n)pair.b={...pair.b,node:n.node};}if(this.reducedMotion)this.settle();}
        else this.display=target;
        return;
      }
      const anchorIn=old.get(context.to),anchorOut=next.get(context.from);
      const pairs=[];
      for(const b of target){
        let a=old.get(b.key);
        if(!a){
          let ancestor=this.parents.get(b.key),sourceParent=null,targetParent=null;
          while(ancestor&&!sourceParent){sourceParent=old.get(ancestor);targetParent=next.get(ancestor);ancestor=this.parents.get(ancestor);}
          const r=sourceParent&&targetParent?transform(b.rect,targetParent.rect,sourceParent.rect):anchorIn?transform(b.rect,UNIT,anchorIn.rect):anchorOut?transform(b.rect,anchorOut.rect,UNIT):b.rect;
          a={...b,rect:r,opacity:0,label:0};
        }
        pairs.push({a,b});
      }
      for(const a of source){if(next.has(a.key)||a.opacity<.001)continue;
        const r=anchorIn?transform(a.rect,anchorIn.rect,UNIT):anchorOut?transform(a.rect,UNIT,anchorOut.rect):a.rect;
        pairs.push({a,b:{...a,rect:r,opacity:0,label:0,interactive:false}});
      }
      pairs.sort((a,b)=>a.b.depth-b.b.depth);
      if(this.reducedMotion){this.motion=null;this.display=target;return;}
      this.motion={start:now,pairs,target};this.frame(now);
    }
    navigate(key,now) {
      if(key===this.currentKey||!this.node(key)?.children?.length||this.gesture)return false;
      this.history.push(this.state());this.future=[];this.go({key,camera:camera({z:1}),query:''},now);return true;
    }
    go(state,now){const from=this.currentKey;this.frame(now);this.currentKey=state.key;this.camera={...state.camera};this.query=state.query;this.retarget(this.build(),now,{from,to:state.key});}
    travel(from,to,now){if(this.gesture)return false;let state;while(from.length){const s=from.pop();if(this.node(s.key)&&s.key!==this.currentKey){state=s;break;}}if(!state)return false;to.push(this.state());this.go(state,now);return true;}
    back(now){return this.travel(this.history,this.future,now);}
    forward(now){return this.travel(this.future,this.history,now);}
    setCamera(value,now){
      const next=camera(value),prev=this.camera,convert=r=>({x:(r.x/prev.z+prev.x-next.x)*next.z,y:(r.y/prev.z+prev.y-next.y)*next.z,width:r.width/prev.z*next.z,height:r.height/prev.z*next.z});
      this.frame(now);this.display=this.display.map(e=>({...e,rect:convert(e.rect)}));
      if(this.motion)for(const pair of this.motion.pairs){pair.a={...pair.a,rect:convert(pair.a.rect)};pair.b={...pair.b,rect:convert(pair.b.rect)};}
      this.camera=next;
      if(this.motion)this.motion.target=this.build();else this.display=this.build();
    }
    setQuery(query,now){this.query=query;this.camera=camera({z:1});this.retarget(this.build(),now);}
    setSize(width,height,now){if(this.gesture){this.pendingSize={width,height};return;}if(width===this.width&&height===this.height)return;this.width=Math.max(100,width);this.height=Math.max(100,height);this.retarget(this.build(),now);}
    replaceTree(root,now){
      if(this.gesture){this.pendingRoot=root;return;}
      const chain=this.ancestors(),previous=this.currentKey;this.frame(now);this.indexTree(root);
      this.currentKey=chain.reverse().find(k=>this.node(k))||keyOf(root);
      if(previous!==this.currentKey){this.camera=camera({z:1});this.query='';}
      const valid=s=>this.node(s.key)&&s.key!==this.currentKey;
      this.history=this.history.filter(valid);this.future=this.future.filter(valid);
      this.retarget(this.build(),now);
    }
    beginGesture(key,now=0){if(this.gesture)return false;this.frame(now);this.gesture={key,started:now};return true;}
    endGesture(now){if(this.gesture&&this.motion)this.motion.start+=now-this.gesture.started;this.gesture=null;if(this.pendingRoot){const root=this.pendingRoot;this.pendingRoot=null;this.replaceTree(root,now);}if(this.pendingSize){const size=this.pendingSize;this.pendingSize=null;this.setSize(size.width,size.height,now);}}
    settle(){if(this.motion){this.display=this.motion.target;this.motion=null;}}
    interactive(now){return this.frame(now).filter(e=>e.interactive&&e.opacity>.05&&e.rect.width>0&&e.rect.height>0);}
    hit(x,y,now){if(x<0||y<0||x>1||y>1)return null;return this.interactive(now).findLast(e=>x>=e.rect.x&&x<=e.rect.x+e.rect.width&&y>=e.rect.y&&y<=e.rect.y+e.rect.height)||null;}
  }
  return {Scene,keyOf};
});
