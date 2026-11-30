(function(root){
  'use strict';
  const {formatBytes}=root.RoomyCore;
  class MapView {
    constructor(options){
      Object.assign(this,options);this.ctx=this.canvas.getContext('2d');this.pendingFrame=0;
      this.hover=null;this.pointer=null;this.space=false;this.spacePanned=false;this.samples=[];
      this.motionPreference=matchMedia('(prefers-reduced-motion: reduce)');
      this.motionPreference.addEventListener('change',()=>{const s=this.getScene();if(s){s.reducedMotion=this.motionPreference.matches;if(s.reducedMotion)s.settle();}this.invalidate();});
      this.bind();this.observer=new ResizeObserver(()=>this.resize());this.observer.observe(this.shell);
    }
    resize(){const r=this.shell.getBoundingClientRect();this.width=Math.max(1,r.width);this.height=Math.max(1,r.height);const d=devicePixelRatio||1;
      this.canvas.width=Math.round(this.width*d);this.canvas.height=Math.round(this.height*d);
      const s=this.getScene();if(s)s.setSize(this.width,this.height,performance.now());this.invalidate();}
    invalidate(){if(!this.pendingFrame)this.pendingFrame=requestAnimationFrame(t=>{this.pendingFrame=0;this.draw(t);});}
    rect(r){return {x:r.x*this.width,y:r.y*this.height,width:r.width*this.width,height:r.height*this.height};}
    point(e){const r=this.canvas.getBoundingClientRect();return {x:(e.clientX-r.left)/r.width,y:(e.clientY-r.top)/r.height};}
    hit(e){const p=this.point(e);return this.getScene()?.hit(p.x,p.y,performance.now());}
    draw(now){
      const start=performance.now(),s=this.getScene();if(!s)return;
      s.reducedMotion=this.motionPreference.matches;
      const c=this.ctx,d=devicePixelRatio||1;c.setTransform(d,0,0,d,0,0);c.clearRect(0,0,this.width,this.height);
      const frame=s.frame(now),selected=this.selected(),previewParents=new Set(frame.filter(e=>e.preview&&e.opacity>.1).map(e=>e.parentKey));
      for(const e of frame){const r=this.rect(e.rect),{x,y,width:w,height:h}=r;
        if(e.opacity<.005||w<.5||h<.5||x>this.width||y>this.height||x+w<0||y+h<0)continue;
        const active=selected&&s.key(selected)===e.key,hot=this.hover===e.key;
        c.save();c.globalAlpha=e.opacity*(e.preview ? .76 : 1);c.beginPath();c.roundRect(x,y,w,h,Math.min(e.preview?5:10,w/3,h/3));
        c.fillStyle=e.color||'#607984';c.fill();
        c.fillStyle=e.preview?'rgba(8,16,23,.16)':'rgba(8,16,23,.06)';c.fill();
        c.lineWidth=active?2:1;c.strokeStyle=active?'rgba(255,255,255,.9)':hot?'rgba(255,255,255,.75)':'rgba(255,255,255,.13)';c.stroke();c.clip();
        if(hot){c.fillStyle='rgba(255,255,255,.07)';c.fillRect(x,y,w,h);}
        // Screen-space labels keep their size at every camera scale.
        const labelAlpha=e.label*Math.min(1,Math.max(0,(w-45)/55))*Math.min(1,Math.max(0,(h-22)/24));
        if(labelAlpha>.01){const px=e.preview?8:13,py=e.preview?8:11;
          c.globalAlpha=e.opacity*labelAlpha;c.textBaseline='top';c.fillStyle='#f4f8fa';
          c.font=`${e.preview?550:650} ${e.preview?11:15}px -apple-system,"PingFang SC",sans-serif`;
          c.fillText(this.fitText(e.node.name||'未命名',w-px*2),x+px,y+py);
          const hasPreview=previewParents.has(e.key);
          if(h>(e.preview?49:58)&&!hasPreview){c.font=`500 ${e.preview?10:12}px -apple-system,"PingFang SC",sans-serif`;c.fillStyle='rgba(255,255,255,.75)';c.fillText(formatBytes(e.node.size),x+px,y+py+(e.preview?19:24));}
          else if(!e.preview&&w>160){c.font='500 11px -apple-system,sans-serif';const size=formatBytes(e.node.size);c.fillStyle='rgba(255,255,255,.7)';c.fillText(size,x+w-c.measureText(size).width-12,y+14);}
        }
        if(this.isCollected(e.node)&&!e.preview){c.globalAlpha=e.opacity;c.fillStyle='#d3ff91';c.beginPath();c.arc(x+w-12,y+h-12,3,0,Math.PI*2);c.fill();}
        c.restore();
      }
      this.canvas.dataset.location=s.currentKey;this.canvas.dataset.motion=s.isAnimating?'moving':'idle';
      this.onFrame?.(s);
      this.samples.push(performance.now()-start);if(this.samples.length>120)this.samples.shift();
      if(s.isAnimating&&!s.gesture)this.invalidate();
    }
    fitText(text,width){const c=this.ctx;if(width<=0)return '';if(c.measureText(text).width<=width)return text;let end=text.length;while(end>0&&c.measureText(text.slice(0,end)+'…').width>width)end--;return text.slice(0,end)+'…';}
    metrics(){const sorted=[...this.samples].sort((a,b)=>a-b);return {frames:sorted.length,p95DrawMs:sorted[Math.floor(sorted.length*.95)]||0};}
    setCamera(value){const s=this.getScene();if(!s)return;s.setCamera(value,performance.now());this.onCamera?.();this.invalidate();}
    zoom(factor,p={x:.5,y:.5}){const s=this.getScene();if(!s||this.pointer?.mode==='collect')return;const old=s.camera,z=Math.min(8,Math.max(1,old.z*factor));this.setCamera({z,x:old.x+p.x/old.z-p.x/z,y:old.y+p.y/old.z-p.y/z});}
    pan(dx,dy){const s=this.getScene();if(!s)return;const v=s.camera;this.setCamera({z:v.z,x:v.x-dx/this.width/v.z,y:v.y-dy/this.height/v.z});}
    moveGhost(e){if(!this.pointer?.ghost)return;this.pointer.ghost.style.transform=`translate3d(${e.clientX+14}px,${e.clientY+14}px,0)`;this.shelf.classList.toggle('drop-ready',this.overShelf(e));}
    overShelf(e){const r=this.shelf.getBoundingClientRect();return e.clientX>=r.left&&e.clientX<=r.right&&e.clientY>=r.top&&e.clientY<=r.bottom;}
    cancel(){this.finish(null,true);this.space=false;this.spacePanned=false;}
    finish(e,cancelled=false){
      const g=this.pointer;if(!g)return;if(e&&e.pointerId!==g.id)return;
      this.pointer=null;g.ghost?.remove();this.shelf.classList.remove('drop-ready');this.shell.classList.remove('panning');
      if(this.canvas.hasPointerCapture(g.id))this.canvas.releasePointerCapture(g.id);
      this.getScene()?.endGesture(performance.now());this.onGestureEnd?.();
      if(!cancelled){
        if(g.mode==='collect'&&this.overShelf(e))this.onCollect(g.node);
        else if(g.mode==='pending'&&!g.moved){this.onSelect(g.node);const last=this.lastClick;
          if(last&&last.key===g.key&&performance.now()-last.time<360&&Math.hypot(e.clientX-last.x,e.clientY-last.y)<6){this.lastClick=null;this.onNavigate(g.node);}
          else this.lastClick={key:g.key,time:performance.now(),x:e.clientX,y:e.clientY};
        }else this.lastClick=null;
      }else this.lastClick=null;
      this.invalidate();
    }
    bind(){
      this.canvas.addEventListener('wheel',e=>{e.preventDefault();if(e.shiftKey&&!e.ctrlKey)this.pan(-(e.deltaX||e.deltaY),0);else this.zoom(Math.exp(-e.deltaY*(e.ctrlKey ? .008 : .0017)),this.point(e));},{passive:false});
      this.canvas.addEventListener('pointerdown',e=>{
        if(this.pointer||![0,1].includes(e.button)||!this.getScene())return;
        const box=this.hit(e),pan=e.button===1||this.space||!box;
        if(!this.getScene().beginGesture(box?.key,performance.now()))return;
        this.pointer={id:e.pointerId,node:box?.node,key:box?.key,mode:pan?'pan':'pending',x:e.clientX,y:e.clientY,startX:e.clientX,startY:e.clientY,moved:false};
        if(pan&&this.space)this.spacePanned=true;
        this.onHover?.(null,e);this.canvas.focus({preventScroll:true});
        try{this.canvas.setPointerCapture(e.pointerId);}catch{this.cancel();return;}e.preventDefault();
      });
      this.canvas.addEventListener('pointermove',e=>{
        const g=this.pointer;if(!g){const box=this.hit(e);this.hover=box?.key||null;this.canvas.style.cursor=this.space?'grab':'default';this.onHover?.(box?.node,e);this.invalidate();return;}
        if(g.id!==e.pointerId)return;const dx=e.clientX-g.x,dy=e.clientY-g.y;
        if(Math.hypot(e.clientX-g.startX,e.clientY-g.startY)>6)g.moved=true;
        if(g.mode==='pending'&&g.moved){
          if(this.canCollect(g.node)){g.mode='collect';const ghost=document.createElement('div');ghost.className='drag-ghost';ghost.textContent=`${g.node.name} · ${formatBytes(g.node.size)}`;ghost.style.left='0';ghost.style.top='0';ghost.style.borderColor=this.getScene().colors.get(g.key);document.body.append(ghost);g.ghost=ghost;}
          else g.mode='pan';
        }
        if(g.mode==='pan'&&g.moved){this.shell.classList.add('panning');this.pan(dx,dy);}
        if(g.mode==='collect')this.moveGhost(e);g.x=e.clientX;g.y=e.clientY;
      });
      this.canvas.addEventListener('pointerup',e=>this.finish(e));
      this.canvas.addEventListener('pointercancel',e=>this.finish(e,true));
      this.canvas.addEventListener('lostpointercapture',e=>this.finish(e,true));
      this.canvas.addEventListener('pointerleave',e=>{if(!this.pointer){this.hover=null;this.onHover?.(null,e);this.invalidate();}});
      this.canvas.addEventListener('keydown',e=>{
        const s=this.getScene();if(!s)return;
        document.documentElement.classList.add('keyboard-navigation');
        if(e.key===' '){e.preventDefault();this.space=true;return;}
        if(['+','=','-','0'].includes(e.key)){e.preventDefault();if(e.key==='0')this.setCamera({z:1,x:0,y:0});else this.zoom(e.key==='-'?1/1.5:1.5);return;}
        const boxes=s.interactive(performance.now());
        if(e.key.startsWith('Arrow')){e.preventDefault();if(!boxes.length)return;const i=boxes.findIndex(b=>b.key===(this.selected()&&s.key(this.selected()))),step=['ArrowRight','ArrowDown'].includes(e.key)?1:-1;const b=boxes[i<0?0:(i+step+boxes.length)%boxes.length];this.onSelect(b.node);
          if(b.rect.x<0||b.rect.y<0||b.rect.x+b.rect.width>1||b.rect.y+b.rect.height>1){const v=s.camera;this.setCamera({...v,x:v.x+(b.rect.x+b.rect.width/2-.5)/v.z,y:v.y+(b.rect.y+b.rect.height/2-.5)/v.z});}this.invalidate();
        }else if(e.key==='Enter'){e.preventDefault();if(this.selected())this.onNavigate(this.selected());}
      });
      addEventListener('keyup',e=>{if(e.key===' '&&this.space){e.preventDefault();if(!this.spacePanned&&document.activeElement===this.canvas&&this.selected())this.onToggle(this.selected());this.space=false;this.spacePanned=false;}});
      addEventListener('blur',()=>this.cancel());
      document.addEventListener('visibilitychange',()=>{if(document.hidden)this.cancel();});
    }
  }
  root.RoomyMapView=MapView;
})(window);
