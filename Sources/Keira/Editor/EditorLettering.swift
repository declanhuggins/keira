import SwiftUI

struct EditorLettering: Codable, Equatable, Sendable {
    enum Shape: String, Codable, CaseIterable, Sendable { case curve, ellipse, wave }
    var shape = Shape.curve
    var bend = 0.6
    var offset = 0.0
    var scale = 0.36
    var spacing = 0.0
    var scroll = false
    var align = true
    var reverse = false

    var isValid: Bool {
        (-1...1).contains(bend) && (0...1).contains(offset) &&
        (0.04...1).contains(scale) && (0...1).contains(spacing)
    }

    static let runtime = #"""
    function drawLettering(l,w,h,text) {
      const path=l.lettering, points=[];
      let total=0;
      for(let i=0;i<=256;i++) {
        const u=i/256,angle=2*Math.PI*u;
        let x=u*w, y=h*(.5+path.bend*(.44-3.52*u*(1-u)));
        if(path.shape==='ellipse') { x=w*(.5-.42*Math.sin(angle)); y=h*(.5+.39*Math.cos(angle)); }
        if(path.shape==='wave') y=h*(.5+.39*path.bend*Math.sin(angle));
        if(i) total+=Math.hypot(x-points[i-1].x,y-points[i-1].y);
        points.push({x,y,d:total});
      }
      const value=text.replace(/[\n\r]/g,' ');
      const chars=typeof Intl.Segmenter==='undefined' ? Array.from(value) :
        Array.from(new Intl.Segmenter(undefined,{granularity:'grapheme'}).segment(value), s=>s.segment);
      const setFont=scale=>{ctx.font='600 '+scale+'px '+JSON.stringify(l.font)+', sans-serif';};
      const size=h*path.scale;
      setFont(size);
      const widths=chars.map(ch=>ctx.measureText(ch).width+size*path.spacing);
      const length=widths.reduce((a,b)=>a+b,0);
      const scale=Math.min(1,total/Math.max(length,1));
      setFont(Math.max(size*scale,.1));
      let distance=(total-length*scale)/2+total*(path.offset+(path.scroll?cursor:0));
      for(let i=0;i<chars.length;i++) {
        const step=widths[i]*scale;
        let d=(distance+step/2)%total;
        distance+=step;
        if(path.reverse) d=total-d;
        let low=1,high=256;
        while(low<high) {
          let mid=(low+high)>>1;
          if(points[mid].d<d) low=mid+1; else high=mid;
        }
        const a=points[low-1],b=points[low],mix=(d-a.d)/Math.max(1e-8,b.d-a.d);
        ctx.save(); ctx.translate(lerp(a.x,b.x,mix),lerp(a.y,b.y,mix));
        if(path.align) ctx.rotate(Math.atan2(b.y-a.y,b.x-a.x)+(path.reverse?Math.PI:0));
        ctx.fillText(chars[i],0,0);
        ctx.restore();
      }
    }
    """#
}

struct EditorLetteringControls: View {
    let session: EditorSession
    let layer: EditorLayer
    var body: some View {
        Toggle("Text on Path", isOn: Binding(get: { layer.lettering != nil }, set: { enabled in
            session.edit("Toggle Text Path") { $0.lettering = enabled ? .init() : nil }
        }))
        if layer.lettering != nil {
            let style = Binding<EditorLettering>(get: { layer.lettering ?? .init() }, set: { value in
                session.edit("Edit Text Path", key: "lettering") { $0.lettering = value }
            })
            Picker("Path", selection: style.shape) {
                ForEach(EditorLettering.Shape.allCases, id: \.self) { Text($0.rawValue.capitalized) }
            }
            if layer.lettering?.shape != .ellipse { EditorSliderRow("Bend", value: style.bend, in: -1...1) }
            EditorSliderRow("Offset", value: style.offset, in: 0...1)
            EditorSliderRow("Font Size", value: style.scale, in: 0.04...1)
            EditorSliderRow("Tracking", value: style.spacing, in: 0...1)
            Toggle("Align to Tangent", isOn: style.align)
            Toggle("Reverse Direction", isOn: style.reverse)
            Toggle("Travel Along Path", isOn: style.scroll)
        }
    }
}
