import Foundation

/// One offline player for the editor and the exported Web project. The only
/// executable page source is this constant. Text enters via JSON. Fragment
/// shader bodies go exclusively to the WebGL compiler.
enum EditorPlayer {
    static func html(_ project: EditorProject? = nil) throws -> String {
        let payload: String
        if let project {
            try project.validate()
            payload = String(decoding: try JSONEncoder().encode(project), as: UTF8.self)
                .replacingOccurrences(of: "<", with: #"\u003c"#)
        } else {
            payload = "null"
        }
        return """
        <!doctype html>
        <html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; media-src data:; base-uri 'none'; form-action 'none'">
        <style>html,body,canvas{margin:0;width:100%;height:100%;overflow:hidden;display:block}canvas{touch-action:none}</style>
        </head><body><canvas id="scene"></canvas>
        <script type="application/json" id="draft">\(payload)</script>
        <script>\(runtime)</script></body></html>
        """
    }

    static let runtime = #"""
    (() => {
      'use strict';
      const canvas = document.querySelector('#scene'), ctx = canvas.getContext('2d', {alpha:false});
      const draft = JSON.parse(document.querySelector('#draft').textContent);
      document.querySelector('#draft').remove();
      const editor = !draft;
      let interactive=!editor, zoom=1, solo=null;
      const guides=editor ? document.body.appendChild(document.createElement('div')) : null;
      const notify = obj => { if (editor) window.webkit?.messageHandlers?.editorEvent?.postMessage(obj); };
      let scene, play=false, cursor=0, last=0, handle=0, clockTimer=0, selected=null, drag=null, beat=0;
      let motion=1, fps=60, audio=false, pointer=[0.5,0.5], overrides={};
      const assets=new Map(), programs=new Map(), errors=new Map(), textures=new Map();
      const glCanvas=document.createElement('canvas');
      let gl;
      const cssColor = n => '#' + n.toString(16).padStart(6,'0');
      const lerp = (a,b,t) => a+(b-a)*t;
      const clamp = (x,low,high) => Math.min(high, Math.max(low,x));
      const random = i => { const v = Math.sin(i * 12.9898 + 4.1414)*43758.545; return v-Math.floor(v); };
      function sample(layer) {
        const keys=layer.keys;
        if (!keys.length) return layer.pose;
        if (cursor<=keys[0].time) return keys[0].pose;
        for (let i=1;i<keys.length;i++) {
          const a=keys[i-1], b=keys[i];
          if (cursor>=b.time) continue;
          let u=(cursor-a.time)/(b.time-a.time);
          if (a.curve==='hold') u=0;
          if (a.curve==='smooth') u=u*u*(3-2*u);
          const result={};
          for (const k of Object.keys(a.pose)) result[k]=lerp(a.pose[k],b.pose[k],u);
          return result;
        }
        return keys[keys.length-1].pose;
      }

      function resize(render=true) {
        if (!scene) return;
        const quality = Math.min(devicePixelRatio || 1, 2, 8192/Math.max(1,innerWidth,innerHeight),
                                 Math.sqrt(16777216/Math.max(1,innerWidth*innerHeight)));
        const w=Math.max(1,Math.round(innerWidth*quality)), h=Math.max(1,Math.round(innerHeight*quality));
        if (canvas.width!==w || canvas.height!==h) { canvas.width=w; canvas.height=h; }
        if(render) draw();
      }
      function bounds(layer) {
        const p=drag?.id===layer.id ? drag.pose : sample(layer);
        const scale=Math.max(canvas.width/scene.width,canvas.height/scene.height);
        const width=scene.width*scale, height=scene.height*scale;
        const shift=interactive ? layer.parallax : 0;
        const pulse=1+beat*layer.audio*0.4;
        return {x:(canvas.width-width)/2+width*(p.x+(pointer[0]-.5)*shift)/100,
                y:(canvas.height-height)/2+height*(p.y-(pointer[1]-.5)*shift)/100,
                w:p.width*width*pulse/100, h:p.height*height*pulse/100,
                angle:p.rotation*Math.PI/180,opacity:p.opacity,scale};
      }
      function report(id,message) {
        if (errors.get(id)===message) return;
        if (message) errors.set(id,message); else errors.delete(id);
        notify({error:[...errors.values()].join(' · ').slice(0,1000)});
      }
      function release(id) {
        const item=programs.get(id);
        if (!item) return;
        if (item.program) gl.deleteProgram(item.program);
        if (item.buffer) gl.deleteBuffer(item.buffer);
        programs.delete(id);
        report(id,null);
      }
      function bindTexture(id,unit) {
        const media=assets.get(id);
        if (!media) return false;
        const video=media instanceof HTMLVideoElement;
        if (video ? media.readyState < 2 : !media.naturalWidth) return false;
        gl.activeTexture(gl.TEXTURE0+unit);
        let texture=textures.get(id);
        if (!texture) {
          texture=gl.createTexture();
          textures.set(id,texture);
          gl.bindTexture(gl.TEXTURE_2D,texture);
          gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_S,gl.CLAMP_TO_EDGE);
          gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_T,gl.CLAMP_TO_EDGE);
          gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MIN_FILTER,gl.LINEAR);
          gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MAG_FILTER,gl.LINEAR);
        } else {
          gl.bindTexture(gl.TEXTURE_2D,texture);
          if (!video) return true;
        }
        gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL,true);
        gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,gl.RGBA,gl.UNSIGNED_BYTE,media);
        return true;
      }
      function programFor(l) {
        const old=programs.get(l.id);
        if (old && old.fragment===l.fragment && old.asset===l.asset && old.mask===l.mask && old.channel===l.maskChannel) return old;
        release(l.id);
        const item={fragment:l.fragment,asset:l.asset,mask:l.mask,channel:l.maskChannel};
        programs.set(l.id,item);
        const model=l.kind==='model';
        const vertex=model ? `
          layout(location=0) in vec3 position;
          layout(location=1) in vec3 normal;
          uniform float yaw,tilt;
          out vec3 N;
          void main(){
            float c=cos(yaw),s=sin(yaw),a=cos(tilt),b=sin(tilt);
            mat3 rot=mat3(1,0,0,0,a,b,0,-b,a)*mat3(c,0,-s,0,1,0,s,0,c);
            vec3 p=rot*position;
            N=rot*normal;
            gl_Position=vec4(p.xy,-p.z*.5,1.12-p.z*.35);
          }` : `
          out vec2 uv;
          void main(){
            uv=vec2((gl_VertexID<<1)&2,gl_VertexID&2);
            gl_Position=vec4(2.*uv-1.,0,1);
          }`;
        const media=l.kind==='image'||l.kind==='video';
        const mask = !l.mask ? '' : `
          vec4 matte=texture(matteImage,uv);
          float gray=dot(matte.rgb,vec3(.2126,.7152,.0722));
          fragment.a*=matte.a * ${l.maskChannel==='alpha'?'1.':l.maskChannel==='inverted'?'(1.-gray)':'gray'};
        `;
        const fragment = model ? `
          in vec3 N; out vec4 fragment; uniform vec3 color;
          void main(){
            vec3 L=normalize(vec3(-.6,.8,.7));
            vec3 n=normalize(N)*(gl_FrontFacing?1.:-1.);
            float diffuse=max(dot(n,L),0.);
            float highlight=pow(max(0.,dot(normalize(L+vec3(0,0,1)),n)),28.);
            fragment=vec4(color*(.22+.78*diffuse)+.38*highlight,1.);
          }` : `
          in vec2 uv;
          out vec4 fragment;
          uniform float time,phase,beat,strength;
          uniform vec3 color;
          uniform vec2 resolution,pointer;
          ${media?'uniform sampler2D source,matteImage;':''}
          void main(){
          #line 1
          ${l.fragment || (media?'fragment=texture(source,uv);':'')}
          // Keep mask locals independent of the authored fragment's variables.
          { ${mask} }
          fragment.rgb*=fragment.a;
          }`;
        let program;
        try {
          if (!gl) gl=glCanvas.getContext('webgl2',{alpha:true,antialias:true});
          if (!gl) throw Error('WebGL 2 is unavailable.');
          program=gl.createProgram();
          for (const [type,body] of [[gl.VERTEX_SHADER,vertex],[gl.FRAGMENT_SHADER,fragment]]) {
            const shader=gl.createShader(type);
            gl.shaderSource(shader,'#version 300 es\nprecision highp float;\n'+body);
            gl.compileShader(shader);
            gl.attachShader(program,shader);
            gl.deleteShader(shader);
            if (!gl.getShaderParameter(shader,gl.COMPILE_STATUS)) throw Error(gl.getShaderInfoLog(shader));
          }
          gl.linkProgram(program);
          if(!gl.getProgramParameter(program,gl.LINK_STATUS)) throw Error(gl.getProgramInfoLog(program));
          if(model) {
            item.buffer=gl.createBuffer();
            gl.bindBuffer(gl.ARRAY_BUFFER,item.buffer);
            const vertices=assets.get(l.asset);
            gl.bufferData(gl.ARRAY_BUFFER,vertices,gl.STATIC_DRAW);
            item.count=vertices.byteLength/24;
          }
          item.program=program;
          item.uniform={};
          for(const name of ['time','phase','beat','color','resolution','pointer','yaw','tilt','source','matteImage','strength']) {
            item.uniform[name]=gl.getUniformLocation(program,name);
          }
        } catch(e) {
          if(program) gl.deleteProgram(program);
          report(l.id,l.name+' — '+e.message);
        }
        return item;
      }
      function gpu(l,w,h,t) {
        const p=programFor(l);
        if (!p.program) return;
        const width=clamp(Math.ceil(w),1,canvas.width), height=clamp(Math.ceil(h),1,canvas.height);
        if (glCanvas.width!==canvas.width || glCanvas.height!==canvas.height) {
          glCanvas.width=canvas.width; glCanvas.height=canvas.height;
        }
        gl.viewport(0,0,width,height);
        gl.clearColor(0,0,0,0); gl.clear(gl.COLOR_BUFFER_BIT|gl.DEPTH_BUFFER_BIT);
        gl.useProgram(p.program);
        const u=p.uniform;
        gl.uniform3f(u.color,(l.color>>16)/255,((l.color>>8)&255)/255,(l.color&255)/255);
        if (p.buffer) {
          gl.enable(gl.DEPTH_TEST);
          gl.bindBuffer(gl.ARRAY_BUFFER,p.buffer);
          for (let i=0;i<2;i++) {
            gl.enableVertexAttribArray(i);
            gl.vertexAttribPointer(i,3,gl.FLOAT,false,24,i*12);
          }
          gl.uniform1f(u.yaw,l.yaw*Math.PI/180+cursor*2*Math.PI*l.speed);
          gl.uniform1f(u.tilt,l.tilt*Math.PI/180);
          gl.drawArrays(gl.TRIANGLES,0,p.count);
          gl.disableVertexAttribArray(0); gl.disableVertexAttribArray(1);
        } else {
          gl.disable(gl.DEPTH_TEST);
          if(l.asset) {
            if(!bindTexture(l.asset,0) || (l.mask && !bindTexture(l.mask,1))) return;
            gl.uniform1i(u.source,0);
            gl.uniform1i(u.matteImage,1);
          }
          gl.uniform1f(u.strength,l.strength);
          gl.uniform1f(u.time,t);
          gl.uniform1f(u.phase,cursor*2*Math.PI*l.speed);
          gl.uniform1f(u.beat,beat*l.audio);
          gl.uniform2f(u.pointer,...pointer);
          gl.uniform2f(u.resolution,width,height);
          gl.drawArrays(gl.TRIANGLES,0,3);
        }
        ctx.drawImage(glCanvas,0,canvas.height-height,width,height,0,0,w,h);
      }
      function particles(l,w,h,scale,t) {
        const rain=l.particle==='rain', stars=l.particle==='stars', up=l.particle==='embers';
        const alpha=ctx.globalAlpha;
        for(let i=0;i<l.count;i++) {
          const depth=.25+random(i*5)*.75, r=depth*scale*l.size;
          const travel=t*depth*(rain?.5:.12);
          const x=(random(i*5+1)+travel*l.wind+(stars||rain?0:Math.sin(t+i)*.018));
          const y=(random(i*5+2)+(stars?0:up?-travel:travel));
          const X=(x-Math.floor(x))*w, Y=(y-Math.floor(y))*h;
          ctx.globalAlpha=alpha*depth*(stars?.6+.4*Math.sin(t*2+i):1);
          ctx.beginPath();
          if(rain) ctx.ellipse(X,Y,Math.max(.3,r*.22),r*6,-l.wind,0,Math.PI*2);
          else ctx.arc(X,Y,r,0,Math.PI*2);
          ctx.fill();
        }
      }
      function layerContent(l,b) {
        const {w,h}=b, t=cursor*scene.duration*l.speed;
        if(l.crop!=='none') {
          ctx.beginPath();
          if(l.crop==='ellipse') ctx.ellipse(w/2,h/2,w/2,h/2,0,0,Math.PI*2);
          else { ctx.moveTo(w/2,0); ctx.lineTo(w,h/2); ctx.lineTo(w/2,h); ctx.lineTo(0,h/2); }
          ctx.clip();
        }
        ctx.fillStyle=cssColor(l.color);
        ctx.globalCompositeOperation=l.blend==='normal'?'source-over':l.blend;
        if(l.glow) { ctx.shadowBlur=l.glow*b.scale; ctx.shadowColor=ctx.fillStyle; }
        switch(l.kind) {
        case 'image': case 'video': {
          if(l.fragment || l.mask) { gpu(l,w,h,t); break; }
          const asset=assets.get(l.asset);
          if (asset && (l.kind==='image'?asset.naturalWidth:asset.readyState>=2)) ctx.drawImage(asset,0,0,w,h);
          break;
        }
        case 'shape':
          if(l.shape==='rectangle') ctx.fillRect(0,0,w,h);
          else {
            ctx.beginPath();
            if(l.shape==='ellipse') ctx.ellipse(w/2,h/2,w/2,h/2,0,0,Math.PI*2);
            else {ctx.moveTo(w/2,0);ctx.lineTo(w,h/2);ctx.lineTo(w/2,h);ctx.lineTo(0,h/2);}
            ctx.fill();
          }
          break;
        case 'text': case 'clock': {
          ctx.textAlign='center';ctx.textBaseline='middle';
          const lines=l.kind==='clock'?[new Date().toLocaleTimeString([],{hour:'2-digit',minute:'2-digit'})]:l.text.split('\n');
          const step=h/lines.length;
          ctx.font='600 '+step*.82+'px '+JSON.stringify(l.font)+', sans-serif';
          lines.forEach((line,i)=>ctx.fillText(line,w/2,step*(i+.5),w));
          break;
        }
        case 'particles': particles(l,w,h,b.scale,t); break;
        case 'shader': case 'model': gpu(l,w,h,t); break;
        }
      }
      const shown=l=>solo ? l.id===solo : (overrides['layer'+l.id.replaceAll('-','')] ?? l.visible);
      function transform(b) {
        ctx.translate(b.x,b.y);
        ctx.rotate(b.angle);
        ctx.translate(-b.w/2,-b.h/2);
      }
      function outsideGuides() {
        if(!guides) return;
        if(play || interactive) { guides.hidden=true; return; }
        guides.hidden=false;
        const r=canvas.getBoundingClientRect(), scale=r.width/canvas.width;
        let count=0;
        for(const l of scene.layers) {
          if(!shown(l) || l.locked) continue;
          const b=bounds(l);
          if(b.x>=0 && b.x<=canvas.width && b.y>=0 && b.y<=canvas.height) continue;
          const guide=guides.children[count++] || guides.appendChild(document.createElement('div'));
          const active=l.id===selected;
          Object.assign(guide.style,{
            position:'fixed',pointerEvents:'none',boxSizing:'border-box',
            left:r.left+scale*b.x+'px',top:r.top+scale*b.y+'px',
            transform:'translate(-50%, -50%) rotate('+b.angle+'rad)',
            width:b.w*scale+'px',height:b.h*scale+'px',
            border:active?'2px solid #55aaff':'1px dashed #aaa'
          });
        }
        while(guides.children.length>count) guides.lastChild.remove();
      }
      function draw() {
        if (!scene) return;
        outsideGuides();
        ctx.fillStyle=cssColor(scene.background);
        ctx.fillRect(0,0,canvas.width,canvas.height);
        for (let i=scene.layers.length-1;i>=0;i--) {
          const l=scene.layers[i];
          if(!shown(l)) continue;
          const b=bounds(l);
          ctx.save();
          try { transform(b); ctx.globalAlpha=b.opacity; layerContent(l,b); }
          finally { ctx.restore(); }
        }
        const active=scene.layers.find(l=>l.id===selected && shown(l) && !l.locked);
        if(editor && active && !play && !interactive) {
          const b=bounds(active), unit=canvas.width/Math.max(1,innerWidth*zoom);
          ctx.save(); transform(b);
          ctx.strokeStyle='#55aaff'; ctx.lineWidth=unit*2;
          ctx.strokeRect(0,0,b.w,b.h);
          ctx.fillStyle='white'; ctx.fillRect(b.w-7*unit,b.h-7*unit,7*unit,7*unit);
          ctx.restore();
        }
      }
      function tick(ms) {
        handle=0;
        if(!play) return;
        if (!last) last=ms;
        if (ms-last>=1000/fps-1) {
          cursor=(cursor+(ms-last)*.001*motion/scene.duration)%1;
          if(editor) beat=audio?.5+.5*Math.cos(ms*.008):0;
          last=ms; draw();
        }
        handle=requestAnimationFrame(tick);
      }
      function scheduleClock(){
        clockTimer=setTimeout(()=>{draw(); scheduleClock();},60010-Date.now()%60000);
      }
      function transport(value,position) {
        play=value; last=0;
        if(position!=null) cursor=position;
        clearTimeout(clockTimer);
        const animate=editor || scene.layers.some(l=>l.keys.length>1 || l.audio || l.parallax || l.fragment ||
          l.kind==='video' || (l.speed && (l.kind==='particles'||l.kind==='model')));
        if(!play || !animate) {
          cancelAnimationFrame(handle); handle=0;
          if(play && scene.layers.some(l=>l.kind==='clock')) scheduleClock();
        } else if(!handle) handle=requestAnimationFrame(tick);
        for(const a of assets.values()) {
          if (!(a instanceof HTMLVideoElement)) continue;
          if(position!=null && Number.isFinite(a.duration)) a.currentTime=(position*scene.duration)%a.duration;
          if(play) a.play().catch(()=>{}); else a.pause();
        }
        draw();
      }
      function update(graph,added,selection,position,running,simulate,preview=false,isolate=null) {
        if(editor) {
          if(running || interactive!==preview || solo!==isolate) drag=null;
          solo=graph.layers.some(l=>l.id===isolate) ? isolate : null;
          interactive=preview;
          if(!interactive) pointer=[.5,.5];
        }
        scene=graph; selected=selection; audio=simulate;
        if(editor && !audio) beat=0;
        for(const id of programs.keys()) {
          if(!scene.layers.some(l=>l.id===id && l.visible && (l.kind==='model'||l.kind==='shader'||l.fragment||l.mask))) release(id);
        }
        for(const [id,texture] of textures) {
          if(!scene.layers.some(l=>l.mask===id || (l.asset===id && (l.fragment||l.mask)))) {
            gl.deleteTexture(texture); textures.delete(id);
          }
        }
        for(const [id,a] of assets) {
          if(!Object.hasOwn(added,id) && scene.layers.some(l=>l.asset===id)) continue;
          if(textures.has(id)) { gl.deleteTexture(textures.get(id)); textures.delete(id); }
          for(const [key,item] of programs) if(item.asset===id) release(key);
          if (a instanceof HTMLVideoElement) { a.pause(); a.removeAttribute('src'); a.load(); }
          assets.delete(id); report(id,null);
        }
        for(const [id,data] of Object.entries(added)) {
          if(data.kind==='model') {
            const binary=atob(data.bytes), bytes=new Uint8Array(binary.length);
            for(let i=0;i<bytes.length;i++) bytes[i]=binary.charCodeAt(i);
            assets.set(id,bytes);
          } else {
            const video=data.kind==='video', a=video?document.createElement('video'):new Image();
            let type=data.bytes.startsWith('/9j/')?'image/jpeg':'image/png';
            if(video) {
              a.muted=true; a.loop=true; a.playsInline=true; a.onloadeddata=draw; a.onseeked=draw;
              type='video/mp4';
            } else a.onload=draw;
            a.onerror=()=>{ if(assets.has(id)) report(id,'Unsupported media on '+scene.layers.find(l=>l.asset===id)?.name); };
            assets.set(id,a); a.src='data:'+type+';base64,'+data.bytes;
          }
        }
        resize(false); transport(running,position);
        return [...errors.values()].join(' · ');
      }
      function point(e) {
        const rect=canvas.getBoundingClientRect();
        return [(e.clientX-rect.left)*canvas.width/rect.width,(e.clientY-rect.top)*canvas.height/rect.height];
      }
      canvas.onpointerdown=e=>{
        if (!editor || interactive || play || !scene || e.button!==0) return;
        const [x,y]=point(e);
        for(const l of scene.layers) {
          if(l.locked || !shown(l)) continue;
          const b=bounds(l), c=Math.cos(b.angle), s=Math.sin(b.angle);
          const u=c*(x-b.x)+s*(y-b.y), v=-s*(x-b.x)+c*(y-b.y);
          if(Math.abs(u)>b.w/2 || Math.abs(v)>b.h/2) continue;
          const pose=sample(l), hit=14*canvas.width/(innerWidth*zoom);
          drag={id:l.id,x,y,pose:{...pose},start:pose,b,c,s,
                size:selected===l.id && u>b.w/2-hit && v>b.h/2-hit};
          selected=l.id;
          canvas.setPointerCapture(e.pointerId); draw(); return;
        }
        selected=null; notify({deselect:true}); draw();
      };
      canvas.onpointermove=e=>{
        if(interactive) {
          if(!editor) pointer=[e.clientX/innerWidth,1-e.clientY/innerHeight];
          else {
            const [x,y]=point(e);
            pointer=[clamp(x/canvas.width,0,1),clamp(1-y/canvas.height,0,1)];
            if(!play) draw();
          }
          return;
        }
        if (!drag) return;
        const {start,pose,b,c,s}=drag, [x,y]=point(e), dx=x-drag.x,dy=y-drag.y;
        const w=scene.width*b.scale/100,h=scene.height*b.scale/100;
        if(drag.size) {
          pose.width=clamp(start.width+2*(dx*c+dy*s)/w,1,400);
          pose.height=clamp(start.height+2*(dy*c-dx*s)/h,1,400);
        } else {
          pose.x=clamp(start.x+dx/w,-100,200);
          pose.y=clamp(start.y+dy/h,-100,200);
        }
        draw();
      };
      canvas.onpointerup=()=>{
        if(!drag) return;
        const {id,pose}=drag;
        drag=null; notify({id,pose});
      };
      canvas.onpointercancel=()=>{ drag=null; draw(); };
      window.addEventListener('resize',resize);
      if(editor) {
        document.body.style.background='#171717';
        // Zooming out reveals origins beyond the wallpaper crop. Route the
        // surrounding pasteboard through the same inverse mapping as the art.
        document.body.onpointerdown=e=>{
          if(e.target!==canvas && !interactive) canvas.onpointerdown(e);
        };
        canvas.onpointerleave=()=>{
          if(interactive) { pointer=[.5,.5]; if(!play) draw(); }
        };
        window.keiraEditor={update,transport,viewport(scale,x,y){
          zoom=scale;
          canvas.style.transform='translate('+x+'px,'+y+'px) scale('+scale+')';
          if(drag) drag=null;
          if(!play) draw();
        },poster(){
          const prev=selected, isolated=solo, previousPointer=pointer;
          selected=null; solo=null; pointer=[.5,.5];
          try {
            draw();
            const target=document.createElement('canvas');
            target.width=640;target.height=Math.min(1280,Math.max(1,Math.round(640*canvas.height/canvas.width)));
            target.getContext('2d').drawImage(canvas,0,0,target.width,target.height);
            return target.toDataURL('image/jpeg',.9).split(',')[1];
          } finally { selected=prev; solo=isolated; pointer=previousPointer; draw(); }
        }};
      } else {
        update(draft.scene,draft.assets,null,0,true,false);
        delete draft.assets;
        if(scene.layers.some(l=>l.audio>0)) window.wallpaperRegisterAudioListener?.(bins=>{
          beat=clamp(Math.max(...bins.slice(0,16)),0,1);
        });
        window.wallpaperPropertyListener={
          applyUserProperties(props){
            if(props.motion) motion=clamp(Number(props.motion.value)||0,0,3);
            for(const key of Object.keys(props)) if(key.startsWith('layer')) overrides[key]=!!props[key].value;
            draw();
          },
          applyGeneralProperties(props){ if(props.fps) fps=clamp(props.fps,1,120); },
          setPaused(value){ transport(!value,null); }
        };
      }
    })();
    """#
}
