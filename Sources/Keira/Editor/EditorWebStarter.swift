/// A runnable starting point with independent HTML, CSS and JavaScript files.
enum EditorWebStarter {
    static let files = [
        "project.json": """
        {
          "title": "Afterglow",
          "type": "web",
          "file": "index.html",
          "contentrating": "Everyone",
          "general": {
            "supportsaudioprocessing": true,
            "properties": {
              "ink": { "type": "color", "text": "Ink", "value": "0.29 0.85 1", "order": 0 },
              "speed": { "type": "slider", "text": "Speed", "min": 0, "max": 3, "value": 1, "step": 0.1, "precision": 2, "order": 1 },
              "caption": { "type": "textinput", "text": "Caption", "value": "Afterglow", "order": 2 }
            }
          }
        }
        """,
        "index.html": """
        <!doctype html>
        <html lang="en">
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Afterglow</title>
        <link rel="stylesheet" href="style.css">
        <canvas></canvas>
        <h1>Afterglow</h1>
        <script src="motion.js"></script>
        </html>
        """,
        "style.css": """
        body {
          margin: 0;
          background: radial-gradient(ellipse at 70% 60%, #281746, #060919 75%);
          color: white;
          overflow: hidden;
        }
        h1 {
          position: absolute;
          left: 8vw;
          top: 20vh;
          margin: 0;
          font: 300 7vmin system-ui;
          letter-spacing: .12em;
          max-width: 84vw;
          overflow-wrap: anywhere;
        }
        """,
        "motion.js": """
        const canvas = document.querySelector('canvas');
        const ctx = canvas.getContext('2d');
        let ink = 'rgb(74,217,255)', speed = 1, wave = 0, pointer = 0;
        let fps = 60, paused = false, last = 0, bins = [];

        window.wallpaperPropertyListener = {
          applyUserProperties(p) {
            if (p.speed) speed = p.speed.value;
            if (p.ink) {
              const rgb = p.ink.value.split(' ').map(x => Math.round(x * 255));
              ink = 'rgb(' + rgb.join(',') + ')';
            }
            if (p.caption) document.querySelector('h1').textContent = p.caption.value;
          },
          applyGeneralProperties(p) {
            if (p.fps) fps = Math.max(1, Number(p.fps));
          },
          setPaused(value) { paused = value; last = 0; }
        };
        window.wallpaperRegisterAudioListener?.(values => { bins = values; });
        window.addEventListener('pointermove', e => { pointer = e.clientX / innerWidth - .5; });

        function draw(now) {
          requestAnimationFrame(draw);
          if (paused || now - last < 1000 / fps - .5) return;
          wave += Math.min(.1, (now - last) / 1000) * speed;
          last = now;
          if (canvas.width !== innerWidth || canvas.height !== innerHeight) {
            canvas.width = innerWidth;
            canvas.height = innerHeight;
          }
          ctx.clearRect(0, 0, innerWidth, innerHeight);
          ctx.strokeStyle = ink;
          for (let i = 0; i < 32; ++i) {
            ctx.globalAlpha = .08 + .4 * (i / 32);
            ctx.beginPath();
            for (let x = 0; x <= 256; ++x) {
              const u = x / 256;
              const amplitude = .12 + .2 * (bins[x % 64] || 0);
              const y = .54 + .006 * i + amplitude * Math.sin(7 * u + wave + i * .08 + pointer);
              ctx.lineTo(u * innerWidth, y * innerHeight);
            }
            ctx.stroke();
          }
        }
        requestAnimationFrame(draw);
        """
    ]
}
