// The app's pictures of the plush seal: the icon set, the stills that stand in
// for the live one, and the frames of the seal at the edge of the screen.
// Run from the repo root, with Playwright installed:  node Brand/plush/make.js
const { chromium } = require('playwright'), fs = require('fs'), path = require('path');
const out = 'Support/Assets.xcassets';
const uri = f => `data:image/${f.endsWith('svg') ? 'svg+xml' : 'png'};base64,` + fs.readFileSync(f).toString('base64');
const save = (f, data) => { fs.mkdirSync(path.dirname(f), { recursive: true }); fs.writeFileSync(f, Buffer.from(data.split(',')[1], 'base64')); };
const set = (name, one, two) => {
  save(`${out}/${name}.imageset/${name}.png`, one); save(`${out}/${name}.imageset/${name}@2x.png`, two);
  const images = ['', '@2x'].map((s, i) => ({ filename: `${name}${s}.png`, idiom: 'universal', scale: `${i + 1}x` }));
  fs.writeFileSync(`${out}/${name}.imageset/Contents.json`, JSON.stringify({ images, info: { author: 'xcode', version: 1 } }, null, 2) + '\n');
};

(async () => {
  const browser = await chromium.launch({ args: ['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader'] });
  const page = await browser.newPage();
  page.on('pageerror', e => { throw e; });
  await page.addScriptTag({ path: 'Support/Mascot/seal.js' });
  await page.evaluate(() => {
    window.canvas = (w, h) => { const c = document.createElement('canvas'); c.width = w; c.height = h; const x = c.getContext('2d'); x.imageSmoothingQuality = 'high'; return [c, x]; };
    // Halved step by step: one big jump down turns fur into noise.
    window.shrink = (c, w, h) => { while (c.width / 2 >= w) { const [n, x] = canvas(c.width / 2, c.height / 2); x.drawImage(c, 0, 0, n.width, n.height); c = n; } const [n, x] = canvas(w, h); x.drawImage(c, 0, 0, w, h); return n; };
    window.picture = async src => { const i = new Image(); i.src = src; await i.decode(); return i; };
    window.pose = (side, o, frames, level) => {
      const c = document.createElement('canvas'); c.width = c.height = side;
      const s = new Seal(c, { manual: true, fixed: true, keep: true, interactive: false, ...o });
      s.nextBlink = s.nextLook = 99; for (let i = 0; i < 45; i++) s.step(.033);
      const [all, x] = canvas(side * frames, side);
      // One full ripple of the fur, so the last frame runs into the first.
      for (let i = 0; i < frames; i++) { if (level) s.st.level = level; s.t = i / frames * 2 * Math.PI / 9; s.draw(); x.drawImage(c, side * i, 0); }
      s.gl.getExtension('WEBGL_lose_context').loseContext();
      return all;
    };
  });

  // Icons: the seal's own face looking out of the forest green, so its fur has an
  // edge to show. The art is a rounded square of 824/1024 in the middle, as macOS wants.
  const face = await page.evaluate(() => {
    const [c, x] = canvas(2048, 2048), light = x.createRadialGradient(1024, 700, 0, 1024, 700, 1500);
    light.addColorStop(0, '#1F6650'); light.addColorStop(1, '#0A2A21'); x.fillStyle = light; x.fillRect(0, 0, 2048, 2048);
    x.drawImage(pose(2048, { mode: 'idle', zoom: 1.7, cy: .40, shells: 64, detail: 1.2, shadow: false }, 1), 0, 0);
    return shrink(c, 1024, 1024).toDataURL();
  });
  save('Brand/plush/icon.png', face);
  for (const px of [16, 32, 64, 128, 256, 512, 1024]) {
    save(`${out}/AppIcon.appiconset/icon_${px}.png`, await page.evaluate(async ([px, src]) => {
      const [c, x] = canvas(px, px), side = Math.round(px * 824 / 1024), at = Math.round((px - side) / 2);
      const [art, a] = canvas(1024, 1024); a.drawImage(await picture(src), 0, 0, 1024, 1024);
      x.beginPath(); x.roundRect(at, at, side, side, side * .2237); x.clip();
      x.drawImage(shrink(art, side, side), at, at); return c.toDataURL();
    }, [px, px > 32 ? face : uri('Brand/plush/mark-flat.svg')]));
  }

  const draw = (o, size, frames = 1, level = 0) => page.evaluate(([o, size, frames, level]) => {
    const big = pose(size * 4, o, frames, level);
    return [1, 2].map(k => shrink(big, size * k * frames, size * k).toDataURL());
  }, [o, size, frames, level]);
  const small = { shells: 22, detail: .5, shadow: false };
  for (const mood of ['idle', 'sleep']) set(`Seal-${mood}`, ...await draw({ mode: mood, zoom: .84, shells: 40, detail: .8 }, 210));
  set('Seal-write', ...await draw({ mode: 'write', ...small }, 64));
  // At the edge it is a head and shoulders, a little closer, and over to the right:
  // the screen's edge may cut the far flipper, but the near one has to be whole.
  const edge = { shadow: false, shells: 26 };
  set('SealEdge', ...await draw({ mode: 'listen', ...edge, zoom: 1.14, cy: .14, cx: -.09 }, 42, 12, .8));
  // Lying down it is wider, so it is further over.
  set('SealEdgeAsleep', ...await draw({ mode: 'sleep', ...edge, zoom: 1.02, cy: .05, cx: -.30 }, 42));
  await browser.close();
})();
