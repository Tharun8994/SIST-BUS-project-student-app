/**
 * Generates self-contained interactive Three.js 3D previewer (`case_preview.html`)
 * supporting BOTH editions (Bus Cutout Edition & Clean Plain Holes-Only Edition).
 */
import fs from 'node:fs';
import zlib from 'node:zlib';

function serializeEdition(ed, specOverrides) {
  return {
    baseB64: zlib.deflateRawSync(ed.baseStlBuffer).toString('base64'),
    lidAsmB64: zlib.deflateRawSync(ed.assembledLidStlBuffer).toString('base64'),
    lidPrintB64: zlib.deflateRawSync(ed.printLidStlBuffer).toString('base64'),
    zipB64: ed.zipBuffer.toString('base64'),
    zipName: ed.zipName,
    tris: ed.baseStats.totalTris + ed.lidStats.totalTris,
    cm3: ed.totalCm3.toFixed(1),
    grams: ed.estGrams,
    labInr: ed.estFilamentInr,
    shopInrLow: ed.estInrLow,
    shopInrHigh: ed.estInrHigh,
    ...specOverrides,
  };
}

export function generatePreviewHtml({
  outHtmlPath,
  params,
  busEdition,
  cleanEdition,
}) {
  const editionsPayload = {
    bus: serializeEdition(busEdition, {
      title: 'SISTCAP 3D Enclosure (Bus Cutout Edition)',
      subtitle: 'Lightweight case with Bus / GPS cutouts &middot; <strong>0 supports</strong>',
      frontSpec: 'Centered 12.4 mm Camera + Bus Headlights &amp; Front Grille',
      backSpec: 'GPS Pin + Waves + Side Bus Speed Grille &amp; Beacons',
      topSpec: 'Solid lid with Bus Stencil + 21 buzzer holes + snug fit',
    }),
    clean: serializeEdition(cleanEdition, {
      title: 'SISTCAP 3D Enclosure (Clean Holes-Only)',
      subtitle: 'Solid flat walls &amp; lid &mdash; <strong>functional component holes only</strong>',
      frontSpec: 'Smooth flat wall with centered 12.4 mm Camera hole ONLY',
      backSpec: 'Solid flat closed wall (0 cutouts)',
      topSpec: 'Solid closed lid with 21 buzzer holes ONLY + snug fit',
    }),
  };

  const html = `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>SISTCAP 3D Printable Case — Dual-Edition Preview</title>
  <style>
    * { box-sizing: border-box; font-family: 'Segoe UI', system-ui, -apple-system, sans-serif; }
    body { margin: 0; overflow: hidden; background: #0f172a; color: #f8fafc; }
    #viewport { position: fixed; inset: 0; }
    .hud {
      position: fixed; top: 16px; left: 16px; width: 344px; max-height: calc(100vh - 32px);
      overflow-y: auto; background: rgba(15, 23, 42, 0.9); backdrop-filter: blur(12px);
      border: 1px solid rgba(148, 163, 184, 0.22); border-radius: 16px; padding: 16px;
      box-shadow: 0 20px 45px rgba(0,0,0,0.45);
    }
    .title { font-size: 15.5px; font-weight: 800; letter-spacing: -0.01em; margin: 0 0 4px; }
    .sub { font-size: 12px; color: #94a3b8; margin-bottom: 10px; line-height: 1.4; }
    .edition-tabs { display: grid; grid-template-columns: 1fr 1fr; gap: 6px; margin-bottom: 10px; }
    .edition-tabs button { padding: 8px 6px; font-size: 11.5px; border-radius: 10px; }
    .edition-tabs button.active { background: linear-gradient(135deg, #0284c7, #2563eb); border-color: #38bdf8; }
    .badge-row { display: flex; flex-wrap: wrap; gap: 6px; margin-bottom: 12px; }
    .badge {
      font-size: 11px; font-weight: 700; padding: 3px 8px; border-radius: 999px;
      background: rgba(56, 189, 248, 0.14); color: #7dd3fc; border: 1px solid rgba(56, 189, 248, 0.3);
    }
    .ctrl { margin-bottom: 12px; }
    .ctrl label { display: flex; justify-content: space-between; font-size: 12.5px; font-weight: 700; margin-bottom: 5px; }
    input[type="range"] { width: 100%; accent-color: #38bdf8; cursor: pointer; }
    .btn-row { display: grid; grid-template-columns: 1fr 1fr; gap: 8px; margin-bottom: 10px; }
    button {
      border: 1px solid rgba(148, 163, 184, 0.25); background: #1e293b; color: #f8fafc;
      border-radius: 10px; padding: 8px 10px; font-size: 12px; font-weight: 700; cursor: pointer;
    }
    button:hover { background: #334155; }
    button.active { background: #0284c7; border-color: #38bdf8; }
    button.primary {
      grid-column: 1 / -1; background: linear-gradient(135deg, #0ea5e9, #2563eb);
      border: none; padding: 10px 12px; font-size: 12.5px;
    }
    .specs {
      font-size: 11.5px; color: #cbd5e1; background: rgba(30, 41, 59, 0.68);
      border-radius: 10px; padding: 10px 12px; line-height: 1.55; margin-top: 8px;
    }
    .specs strong { color: #f8fafc; }
    .cost-box {
      margin-top: 8px; padding: 10px 12px; border-radius: 10px;
      background: rgba(16, 185, 129, 0.12); border: 1px solid rgba(16, 185, 129, 0.35);
      font-size: 11.5px; color: #d1fae5; line-height: 1.5;
    }
    .legend {
      position: fixed; bottom: 16px; right: 16px; background: rgba(15, 23, 42, 0.84);
      border: 1px solid rgba(148, 163, 184, 0.2); border-radius: 12px; padding: 10px 14px;
      font-size: 11.5px; color: #cbd5e1;
    }
  </style>
  <script type="importmap">
    {
      "imports": {
        "three": "https://cdn.jsdelivr.net/npm/three@0.170.0/build/three.module.js",
        "three/addons/": "https://cdn.jsdelivr.net/npm/three@0.170.0/examples/jsm/"
      }
    }
  </script>
</head>
<body>
  <div id="viewport"></div>

  <div class="hud">
    <h1 id="hudTitle" class="title"></h1>
    <div id="hudSub" class="sub"></div>

    <div class="edition-tabs">
      <button id="tabBus" class="active">1. Bus Cutouts</button>
      <button id="tabClean">2. Clean (Holes Only)</button>
    </div>

    <div class="badge-row">
      <span class="badge">${params.BOX_L.toFixed(1)} &times; ${params.BOX_W.toFixed(1)} &times; ${(params.BASE_H + params.LID_T).toFixed(1)} mm</span>
      <span id="badgeGrams" class="badge"></span>
      <span id="badgeTris" class="badge"></span>
    </div>

    <div class="ctrl">
      <label><span>Lift / Remove Top Lid</span><span id="lidLiftVal">0 mm</span></label>
      <input id="lidSlider" type="range" min="0" max="75" value="0" />
    </div>

    <div class="btn-row">
      <button id="btnPrintBed">Print Bed View</button>
      <button id="btnXray">X-Ray Case</button>
      <button id="btnFront">Front (Cam)</button>
      <button id="btnBack">Back View</button>
      <button id="btnLeft">Left (Eyes)</button>
      <button id="btnRight">Right (USB-C)</button>
      <button id="btnTop">Top Lid</button>
      <button id="btnIso">3D Isometric</button>
      <button id="btnDownloadZip" class="primary">Download Active .ZIP (STLs)</button>
    </div>

    <div id="costBox" class="cost-box"></div>

    <div class="specs">
      <div><strong>Breadboard:</strong> 175 &times; 67 &times; 8 mm (+36 mm upright wire clearance)</div>
      <div><strong>Left Wall:</strong> HC-SR04 2&times;16.6 mm sensor eye holes</div>
      <div><strong>Right Wall:</strong> 18 &times; 13 mm rectangular USB-C opening</div>
      <div><strong>Front Wall:</strong> <span id="specFront"></span></div>
      <div><strong>Back Wall:</strong> <span id="specBack"></span></div>
      <div><strong>Top Lid:</strong> <span id="specTop"></span></div>
    </div>
  </div>

  <div class="legend">Drag: Orbit &middot; Scroll: Zoom &middot; Right-drag: Pan</div>

  <script type="module">
    import * as THREE from 'three';
    import { OrbitControls } from 'three/addons/controls/OrbitControls.js';

    const EDITIONS = ${JSON.stringify(editionsPayload)};

    async function inflateB64ToBytes(b64) {
      const bin = Uint8Array.from(atob(b64), c => c.charCodeAt(0));
      const ds = new DecompressionStream('deflate-raw');
      const stream = new Blob([bin]).stream().pipeThrough(ds);
      const ab = await new Response(stream).arrayBuffer();
      return new DataView(ab);
    }

    function parseBinaryStl(view) {
      const tris = view.getUint32(80, true);
      const pos = new Float32Array(tris * 9);
      const norm = new Float32Array(tris * 9);
      let off = 84;
      for (let i = 0; i < tris; i++) {
        const nx = view.getFloat32(off, true);
        const ny = view.getFloat32(off + 4, true);
        const nz = view.getFloat32(off + 8, true);
        off += 12;
        for (let k = 0; k < 3; k++) {
          const idx = i * 9 + k * 3;
          pos[idx] = view.getFloat32(off, true);
          pos[idx + 1] = view.getFloat32(off + 4, true);
          pos[idx + 2] = view.getFloat32(off + 8, true);
          norm[idx] = nx; norm[idx + 1] = ny; norm[idx + 2] = nz;
          off += 12;
        }
        off += 2;
      }
      const geom = new THREE.BufferGeometry();
      geom.setAttribute('position', new THREE.BufferAttribute(pos, 3));
      geom.setAttribute('normal', new THREE.BufferAttribute(norm, 3));
      return geom;
    }

    const scene = new THREE.Scene();
    scene.background = new THREE.Color('#0f172a');

    const camera = new THREE.PerspectiveCamera(42, innerWidth / innerHeight, 1, 2000);
    camera.position.set(170, 155, 225);

    const renderer = new THREE.WebGLRenderer({ antialias: true });
    renderer.setSize(innerWidth, innerHeight);
    renderer.setPixelRatio(Math.min(devicePixelRatio, 2));
    renderer.shadowMap.enabled = true;
    document.getElementById('viewport').appendChild(renderer.domElement);

    const controls = new OrbitControls(camera, renderer.domElement);
    controls.enableDamping = true;
    controls.target.set(0, 26, 0);

    scene.add(new THREE.AmbientLight('#ffffff', 0.65));
    const keyLight = new THREE.DirectionalLight('#fff7ed', 1.45);
    keyLight.position.set(180, 260, 190);
    keyLight.castShadow = true;
    scene.add(keyLight);
    const fillLight = new THREE.DirectionalLight('#bae6fd', 0.95);
    fillLight.position.set(-160, 140, -210);
    scene.add(fillLight);

    scene.add(new THREE.GridHelper(360, 36, '#334155', '#1e293b'));

    const cadRoot = new THREE.Group();
    cadRoot.rotation.x = -Math.PI / 2;
    cadRoot.position.set(-${params.BOX_L / 2}, 0, ${params.BOX_W / 2});
    scene.add(cadRoot);

    const baseMat = new THREE.MeshStandardMaterial({
      color: '#475569', roughness: 0.46, metalness: 0.08, transparent: false, opacity: 1
    });
    const lidMat = new THREE.MeshStandardMaterial({
      color: '#0ea5e9', roughness: 0.4, metalness: 0.1, transparent: false, opacity: 1
    });

    const decoded = {};
    for (const key of ['bus', 'clean']) {
      const [bv, lav, lpv] = await Promise.all([
        inflateB64ToBytes(EDITIONS[key].baseB64),
        inflateB64ToBytes(EDITIONS[key].lidAsmB64),
        inflateB64ToBytes(EDITIONS[key].lidPrintB64),
      ]);
      decoded[key] = {
        baseGeom: parseBinaryStl(bv),
        lidAsmGeom: parseBinaryStl(lav),
        lidPrintGeom: parseBinaryStl(lpv),
      };
    }

    let activeKey = 'bus';
    const baseMesh = new THREE.Mesh(decoded.bus.baseGeom, baseMat);
    baseMesh.castShadow = true; baseMesh.receiveShadow = true;
    cadRoot.add(baseMesh);

    const lidAsmMesh = new THREE.Mesh(decoded.bus.lidAsmGeom, lidMat);
    lidAsmMesh.castShadow = true;
    cadRoot.add(lidAsmMesh);

    const lidPrintMesh = new THREE.Mesh(decoded.bus.lidPrintGeom, lidMat);
    lidPrintMesh.position.set(0, -108, 0);
    lidPrintMesh.visible = false;
    cadRoot.add(lidPrintMesh);

    function selectEdition(key) {
      activeKey = key;
      const meta = EDITIONS[key];
      baseMesh.geometry = decoded[key].baseGeom;
      lidAsmMesh.geometry = decoded[key].lidAsmGeom;
      lidPrintMesh.geometry = decoded[key].lidPrintGeom;

      document.getElementById('tabBus').classList.toggle('active', key === 'bus');
      document.getElementById('tabClean').classList.toggle('active', key === 'clean');
      document.getElementById('hudTitle').textContent = meta.title;
      document.getElementById('hudSub').innerHTML = meta.subtitle;
      document.getElementById('badgeGrams').textContent = '~' + meta.grams + ' g PLA';
      document.getElementById('badgeTris').textContent = meta.tris + ' Tris';
      document.getElementById('specFront').innerHTML = meta.frontSpec;
      document.getElementById('specBack').innerHTML = meta.backSpec;
      document.getElementById('specTop').innerHTML = meta.topSpec;
      document.getElementById('btnDownloadZip').textContent = 'Download ' + meta.zipName;
      document.getElementById('costBox').innerHTML =
        '<div><strong>Active Filament:</strong> ~' + meta.grams + ' g PLA (' + meta.cm3 + ' cm&sup3;)</div>' +
        '<div><strong>College Lab (raw spool):</strong> ~&#8377;' + meta.labInr + '</div>' +
        '<div><strong>3D Print Shop (India):</strong> ~&#8377;' + meta.shopInrLow + ' &ndash; &#8377;' + meta.shopInrHigh + '</div>' +
        '<div style="margin-top:4px;opacity:0.85;"><em>Bus Edition: ~' + EDITIONS.bus.grams + ' g vs Clean Edition: ~' + EDITIONS.clean.grams + ' g</em></div>';
    }

    selectEdition('bus');
    document.getElementById('tabBus').onclick = () => selectEdition('bus');
    document.getElementById('tabClean').onclick = () => selectEdition('clean');

    let printBedMode = false;
    const lidSlider = document.getElementById('lidSlider');
    const setLidLift = (mm) => {
      document.getElementById('lidLiftVal').textContent = mm + ' mm';
      lidAsmMesh.position.z = Number(mm);
    };
    setLidLift(0);

    lidSlider.addEventListener('input', (e) => {
      if (printBedMode) togglePrintBed(false);
      setLidLift(e.target.value);
    });

    const togglePrintBed = (forceVal) => {
      printBedMode = forceVal !== undefined ? forceVal : !printBedMode;
      document.getElementById('btnPrintBed').classList.toggle('active', printBedMode);
      lidAsmMesh.visible = !printBedMode;
      lidPrintMesh.visible = printBedMode;
      if (printBedMode) {
        cadRoot.position.set(-${params.BOX_L / 2}, 0, -4);
        moveCam(180, 210, 250, 0, 15, 0);
      } else {
        cadRoot.position.set(-${params.BOX_L / 2}, 0, ${params.BOX_W / 2});
        moveCam(170, 155, 225, 0, 26, 0);
      }
    };

    document.getElementById('btnPrintBed').onclick = () => togglePrintBed();
    document.getElementById('btnXray').onclick = (e) => {
      const xray = !baseMat.transparent;
      baseMat.transparent = xray; baseMat.opacity = xray ? 0.35 : 1;
      lidMat.transparent = xray; lidMat.opacity = xray ? 0.45 : 1;
      e.target.classList.toggle('active', xray);
    };

    const moveCam = (px, py, pz, tx = 0, ty = 26, tz = 0) => {
      camera.position.set(px, py, pz);
      controls.target.set(tx, ty, tz);
      controls.update();
    };
    document.getElementById('btnFront').onclick = () => { if (printBedMode) togglePrintBed(false); moveCam(54, 72, 238); };
    document.getElementById('btnBack').onclick = () => { if (printBedMode) togglePrintBed(false); moveCam(-58, 72, -238); };
    document.getElementById('btnLeft').onclick = () => { if (printBedMode) togglePrintBed(false); moveCam(-250, 45, 0); };
    document.getElementById('btnRight').onclick = () => { if (printBedMode) togglePrintBed(false); moveCam(250, 45, 0); };
    document.getElementById('btnTop').onclick = () => { if (printBedMode) togglePrintBed(false); moveCam(0, 280, 20); };
    document.getElementById('btnIso').onclick = () => { if (printBedMode) togglePrintBed(false); moveCam(170, 155, 225); };

    document.getElementById('btnDownloadZip').onclick = () => {
      const meta = EDITIONS[activeKey];
      const bin = Uint8Array.from(atob(meta.zipB64), c => c.charCodeAt(0));
      const a = document.createElement('a');
      a.href = URL.createObjectURL(new Blob([bin], { type: 'application/zip' }));
      a.download = meta.zipName;
      a.click();
    };

    addEventListener('resize', () => {
      camera.aspect = innerWidth / innerHeight;
      camera.updateProjectionMatrix();
      renderer.setSize(innerWidth, innerHeight);
    });

    function animate() {
      requestAnimationFrame(animate);
      controls.update();
      renderer.render(scene, camera);
    }
    animate();
  </script>
</body>
</html>`;

  fs.writeFileSync(outHtmlPath, html, 'utf8');
}
