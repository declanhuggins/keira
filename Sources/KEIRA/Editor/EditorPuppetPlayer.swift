import Foundation

extension EditorPuppet {
    /// Bind the mesh once for each rig. Vertex motion uses linear blend
    /// skinning with a normalized inverse-distance field and local overrides.
    static let runtime = #"""
    const puppetVertex = 'layout(location=0) in vec4 point; out vec2 uv; void main(){uv=point.zw;gl_Position=vec4(point.xy,0.,1.);}';
    function makeSkin(r,aspect) {
      const n=r.grid,m=n+1,size=m*m, points=new Float32Array(size*4);
      const rest=r.bones.map(b=>{
        const a=b.parent<0?{x:r.rootX,y:r.rootY}:r.bones[b.parent];
        const dx=(b.x-a.x)*aspect,dy=b.y-a.y;
        return {x:a.x*aspect,y:a.y,dx,dy,d2:Math.max(1e-10,dx*dx+dy*dy)};
      });
      const weights=new Float32Array(size*rest.length),indices=new Uint16Array(n*n*6);
      let next=0;
      for(let i=0;i<size;i++) {
        const x=(i%m)/n,y=Math.floor(i/m)/n;
        points[4*i+2]=x; points[4*i+3]=1-y;
        if(x<1&&y<1) {
          indices.set([i,i+m,i+1,i+1,i+m,i+m+1],next); next+=6;
        }
        const off=i*rest.length;
        let total=0;
        for(let j=0;j<rest.length;j++) {
          const b=rest[j],u=x*aspect-b.x,v=y-b.y,t=clamp((u*b.dx+v*b.dy)/b.d2,0,1);
          const distance=(u-t*b.dx)**2+(v-t*b.dy)**2+r.softness**2;
          total+=(weights[off+j]=1/(distance*distance));
        }
        const manual=r.weights[i]||0;
        for(let j=0;j<rest.length;j++)
          weights[off+j]=weights[off+j]/total*(1-manual)+(r.owners[i]===j?manual:0);
      }
      return {rig:r,aspect,points,weights,rest,indices};
    }
    function puppetAngle(b,time) {
      const keys=b.keys;
      let angle=keys.length?keys[0].angle:0;
      for(let i=1;i<keys.length;i++){
        const a=keys[i-1],z=keys[i],t=clamp((time-a.time)/(z.time-a.time),0,1);
        angle=lerp(a.angle,z.angle,t*t*(3-2*t)); if(t<1) break;
      }
      const q=b.cycles/b.stiffness,s=1-q*q,d=2*b.damping*q;
      const gust=b.force*Math.sin(2*Math.PI*(b.cycles*time+b.phase)-Math.atan2(d,s))/Math.hypot(s,d);
      return clamp(angle+gust,-b.limit,b.limit)*Math.PI/180;
    }
    function puppetSkinPose(skin,time) {
      const {rig,points,rest,weights,aspect}=skin, world=[];
      for(let j=0;j<rest.length;j++) {
        const b=rig.bones[j],a=rest[j],parent=world[b.parent];
        const x=parent?parent.tx:a.x,y=parent?parent.ty:a.y;
        const angle=(parent?.angle??0)+puppetAngle(b,time),c=Math.cos(angle),s=Math.sin(angle);
        world.push({x,y,c,s,angle,tx:x+c*a.dx-s*a.dy,ty:y+s*a.dx+c*a.dy});
      }
      for(let i=0,k=0;i<points.length;i+=4) {
        let x=0,y=0;
        for(let j=0;j<world.length;j++,k++) {
          const w=weights[k],b=world[j],u=points[i+2]*aspect-rest[j].x,v=1-points[i+3]-rest[j].y;
          x+=w*(b.x+b.c*u-b.s*v); y+=w*(b.y+b.s*u+b.c*v);
        }
        points[i]=(2*x/aspect-1)/1.5; points[i+1]=(1-2*y)/1.5;
      }
    }
    function drawPuppet(p,l,w,h) {
      if(!p.warp) { p.warp=gl.createBuffer(); p.faces=gl.createBuffer(); }
      gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER,p.faces);
      if(p.skin?.rig!==l.puppet) {
        p.skin=makeSkin(l.puppet,w/h);
        gl.bufferData(gl.ELEMENT_ARRAY_BUFFER,p.skin.indices,gl.STATIC_DRAW);
      }
      puppetSkinPose(p.skin,cursor);
      gl.bindBuffer(gl.ARRAY_BUFFER,p.warp);
      gl.bufferData(gl.ARRAY_BUFFER,p.skin.points,gl.DYNAMIC_DRAW);
      gl.enableVertexAttribArray(0);
      gl.vertexAttribPointer(0,4,gl.FLOAT,false,16,0);
      gl.drawElements(gl.TRIANGLES,p.skin.indices.length,gl.UNSIGNED_SHORT,0);
      gl.disableVertexAttribArray(0);
      gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER,null);
    }
    """#
}
