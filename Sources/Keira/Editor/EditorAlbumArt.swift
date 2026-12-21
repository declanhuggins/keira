import Foundation

extension EditorPlayer {
    /// Thumbnail callbacks may come from another Web host. Only accept small
    /// embedded images. Never resolve a URL, file reference or active format.
    static let albumArt = #"""
    let cover=null, pendingCover=null, listening=false, artworkAllowed=false;
    function clearCover() {
      if(pendingCover) {
        pendingCover.onload=pendingCover.onerror=null;
        pendingCover.removeAttribute('src');
        pendingCover=null;
      }
      if(cover) { cover.width=cover.height=0; cover=null; }
    }
    function validCover(uri) {
      if(typeof uri!=='string' || uri.length>2796300) return false;
      const png=uri.startsWith('data:image/png;base64,');
      if(!png && !uri.startsWith('data:image/jpeg;base64,')) return false;
      const data=uri.slice(uri.indexOf(',')+1);
      if(!data.length || data.length%4 || !/^[A-Za-z0-9+/]+={0,2}$/.test(data)) return false;
      let bytes;
      try { bytes=atob(data); } catch { return false; }
      if(bytes.length>2097152) return false;
      const word=i=>bytes.charCodeAt(i)*256+bytes.charCodeAt(i+1);
      const bounded=(w,h)=>w>0 && h>0 && w<=2048 && h<=2048;
      if(png) {
        if(!bytes.startsWith('\x89PNG\r\n\x1a\n\0\0\0\rIHDR')) return false;
        return bounded(word(16)*65536+word(18),word(20)*65536+word(22));
      }
      if(word(0)!==0xffd8) return false;
      for(let i=2;i+9<bytes.length;) {
        const marker=word(i), size=word(i+2);
        if(marker<0xff00 || marker===0xffda || size<2 || i+2+size>bytes.length) break;
        if(marker>=0xffc0 && marker<=0xffc2) return size>=8 && bounded(word(i+7),word(i+5));
        i+=size+2;
      }
      return false;
    }
    function loadCover(event) {
      if(!listening) return;
      clearCover();
      draw();
      if(!validCover(event?.thumbnail)) return;
      const image=pendingCover=new Image();
      image.onerror=()=>{ if(pendingCover===image) clearCover(); };
      image.onload=()=>{
        if(pendingCover!==image || !listening) return;
        const w=image.naturalWidth,h=image.naturalHeight;
        if(w>0 && h>0 && w<=2048 && h<=2048) {
          const bitmap=document.createElement('canvas');
          bitmap.width=w; bitmap.height=h;
          bitmap.getContext('2d').drawImage(image,0,0);
          clearCover();
          cover=bitmap;
          draw();
        } else clearCover();
      };
      image.src=event.thumbnail;
    }
    function syncCover() {
      const needed=!editor && artworkAllowed && !stopped &&
        scene.layers.some(l=>l.kind==='nowPlaying' && l.mediaField==='albumArt' && l.visible);
      if(needed===listening) return;
      listening=needed;
      if(!needed) clearCover();
      window.wallpaperRegisterMediaThumbnailListener?.(needed?loadCover:null);
    }
    function drawCover(w,h) {
      const side=Math.min(w,h);
      if(editor) {
        ctx.save();
        ctx.translate((w-side)/2,(h-side)/2); ctx.scale(side,side);
        const sky=ctx.createLinearGradient(0,0,.2,1);
        sky.addColorStop(0,'#261348'); sky.addColorStop(.65,'#f06487'); sky.addColorStop(1,'#ffb963');
        ctx.fillStyle=sky; ctx.fillRect(0,0,1,1);
        ctx.fillStyle='#ffe3ab'; ctx.beginPath(); ctx.arc(.59,.48,.21,0,Math.PI*2); ctx.fill();
        for(let i=0;i<3;i++) {
          ctx.fillStyle=['#9d3562','#57214f','#281634'][i];
          ctx.beginPath(); ctx.moveTo(0,1);
          for(let x=0;x<=32;x++) ctx.lineTo(x/32,.60+.11*i+.08*Math.sin(x*.2+i*2)+.03*random(x+100*i));
          ctx.lineTo(1,1); ctx.closePath(); ctx.fill();
        }
        ctx.restore();
        return true;
      }
      if(!cover || !listening) return false;
      const crop=Math.min(cover.width,cover.height);
      ctx.drawImage(cover,(cover.width-crop)/2,(cover.height-crop)/2,crop,crop,(w-side)/2,(h-side)/2,side,side);
      return true;
    }
    """#
}
