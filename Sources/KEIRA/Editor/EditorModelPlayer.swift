import Foundation

extension EditorPlayer {
    /// glTF uses column-major transforms and xyzw quaternions. Sample node
    /// tracks once per frame and upload one matrix per joint to WebGL 2.
    static let modelPlayer = #"""
    const skinDeclarations=`
      layout(location=2) in vec4 joint;
      layout(location=3) in vec4 weight;
      uniform highp sampler2D palette;
      uniform vec4 localFrame, worldFrame;
      mat4 bone(int i) {
        return mat4(texelFetch(palette,ivec2(0,i),0),texelFetch(palette,ivec2(1,i),0),
                    texelFetch(palette,ivec2(2,i),0),texelFetch(palette,ivec2(3,i),0));
      }`;
    const skinPosition=`
      mat4 skin=bone(int(joint.x))*weight.x + bone(int(joint.y))*weight.y +
                bone(int(joint.z))*weight.z + bone(int(joint.w))*weight.w;
      vec4 point=skin*vec4(position*localFrame.w+localFrame.xyz,1.);
      p=rot*((point.xyz/point.w-worldFrame.xyz)/worldFrame.w);
      mat3 linear=mat3(skin);
      if(abs(determinant(linear))>1.e-12) N=rot*transpose(inverse(linear))*normal;
    `;
    function mul(a,b) {
      const out=new Array(16);
      for(let j=0;j<16;j+=4) for(let k=0;k<4;k++)
        out[j+k]=a[k]*b[j]+a[4+k]*b[j+1]+a[8+k]*b[j+2]+a[12+k]*b[j+3];
      return out;
    }
    function localMatrix(n) {
      if(n.matrix) return n.matrix;
      const [x,y,z,w]=n.rotation, [a,b,c]=n.scale;
      return [(1-2*(y*y+z*z))*a,2*(x*y+w*z)*a,2*(x*z-w*y)*a,0,
              2*(x*y-w*z)*b,(1-2*(x*x+z*z))*b,2*(y*z+w*x)*b,0,
              2*(x*z+w*y)*c,2*(y*z-w*x)*c,(1-2*(x*x+y*y))*c,0,...n.translation,1];
    }
    function trackValue(track,t) {
      const {times,values,path,interpolation}=track;
      const rotation=path==='rotation', cubic=interpolation==='CUBICSPLINE', n=rotation?4:3;
      let lo=0,hi=times.length-1;
      while(lo<hi) {
        const mid=(lo+hi+1)>>1;
        if(times[mid]<=t) lo=mid; else hi=mid-1;
      }
      const i=cubic?(3*lo+1)*n:lo*n, j=i+(cubic?3:1)*n;
      if(t<=times[lo] || lo===times.length-1 || interpolation==='STEP') return values.slice(i,i+n);
      const dt=times[lo+1]-times[lo], u=(t-times[lo])/dt;
      const result=values.slice(i,i+n);
      let a=1-u,b=u;
      if(cubic) {
        a=2*u*u*u-3*u*u+1; b=1-a;
      } else if(rotation) {
        let dot=0;
        for(let k=0;k<4;k++) dot+=values[i+k]*values[j+k];
        const theta=Math.acos(Math.min(1,Math.abs(dot)));
        if(theta>.001) { a=Math.sin((1-u)*theta)/Math.sin(theta); b=Math.sin(u*theta)/Math.sin(theta); }
        if(dot<0) b=-b;
      }
      for(let k=0;k<n;k++) {
        result[k]=a*values[i+k]+b*values[j+k];
        if(cubic) result[k]+=dt*u*(u-1)*((u-1)*values[i+n+k]+u*values[j-n+k]);
      }
      if(!rotation) return result;
      const magnitude=Math.hypot(...result);
      return magnitude>1e-9 ? result.map(v=>v/magnitude) : values.slice(i,i+n);
    }
    function skinPose(rig,motion) {
      const nodes=rig.nodes.map(n=>({...n})), clip=rig.clips[motion?.clip];
      if(clip) {
        let t=cursor*scene.duration*motion.rate+motion.offset*clip.duration;
        if(motion.mode==='once' || !clip.duration) t=clamp(t,0,clip.duration);
        else {
          const period=clip.duration*(motion.mode==='alternate'?2:1);
          t=((t%period)+period)%period;
          if(t>clip.duration) t=period-t;
        }
        for(const track of clip.tracks) nodes[track.node][track.path]=trackValue(track,t);
      }
      const world=[];
      for(const node of nodes) {
        const local=localMatrix(node);
        world.push(node.parent<0?local:mul(world[node.parent],local));
      }
      const data=new Float32Array(rig.bones.length*16);
      for(let i=0;i<rig.bones.length;i++) {
        const bone=rig.bones[i];
        data.set(mul(world[bone.node],bone.inverse),i*16);
      }
      return data;
    }
    function setupRig(item,rig) {
      item.rig=rig;
      item.weights=gl.createBuffer();
      gl.bindBuffer(gl.ARRAY_BUFFER,item.weights);
      gl.bufferData(gl.ARRAY_BUFFER,rig.influences,gl.STATIC_DRAW);
      item.palette=gl.createTexture();
      gl.activeTexture(gl.TEXTURE2);
      gl.bindTexture(gl.TEXTURE_2D,item.palette);
      gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MIN_FILTER,gl.NEAREST);
      gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MAG_FILTER,gl.NEAREST);
      gl.texStorage2D(gl.TEXTURE_2D,1,gl.RGBA32F,4,rig.bones.length);
    }
    function bindRig(p,l) {
      const rig=p.rig;
      gl.activeTexture(gl.TEXTURE2);
      gl.bindTexture(gl.TEXTURE_2D,p.palette);
      gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL,false);
      gl.texSubImage2D(gl.TEXTURE_2D,0,0,0,4,rig.bones.length,gl.RGBA,gl.FLOAT,skinPose(rig,l.modelMotion));
      gl.uniform1i(p.uniform.palette,2);
      gl.uniform4fv(p.uniform.localFrame,rig.localFrame);
      gl.uniform4fv(p.uniform.worldFrame,rig.worldFrame);
      gl.bindBuffer(gl.ARRAY_BUFFER,p.weights);
      gl.enableVertexAttribArray(2); gl.enableVertexAttribArray(3);
      gl.vertexAttribPointer(2,4,gl.UNSIGNED_SHORT,false,16,0);
      gl.vertexAttribPointer(3,4,gl.UNSIGNED_SHORT,true,16,8);
    }
    """#
}
