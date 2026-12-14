const MAX_IMAGE_BYTES = 2 * 1024 * 1024; // 2 MB cap for ESP32-CAM snapshots
const IMAGE_TTL_SECONDS = 60 * 60 * 24 * 3; // Retain stored snapshots in KV for 3 days
const MAX_HISTORY_ITEMS = 10;

const CORS_HEADERS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, HEAD, POST, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type, X-Bus-Id, X-Push-Firebase",
};

interface DetrBox {
  xmin: number;
  ymin: number;
  xmax: number;
  ymax: number;
}

interface DetrDetection {
  label?: string;
  score?: number;
  box?: DetrBox;
}

interface PersonBox {
  score: number;
  box: DetrBox | null;
}

type OccupancyStatus = "EMPTY" | "LOW" | "MEDIUM" | "HIGH" | "OVERLOADED";

interface StoredSnapshotMeta {
  id: string;
  imageUrl: string;
  personCount: number;
  capacity: number;
  occupancyPercent: number;
  status: OccupancyStatus;
  threshold: number;
  totalObjectsDetected: number;
  imageBytes: number;
  latencyMs: number;
  updatedAt: string;
  people: PersonBox[];
}

interface BusOccupancyRecord extends StoredSnapshotMeta {
  ok: true;
  hasData: true;
  busId: string;
  model: string;
  history: StoredSnapshotMeta[];
}

function jsonResponse(payload: unknown, status = 200): Response {
  return Response.json(payload, {
    status,
    headers: {
      ...CORS_HEADERS,
      "Cache-Control": "no-store",
    },
  });
}

function sanitizeBusId(raw: string | null | undefined): string {
  const cleaned = (raw || "BUS-01")
    .trim()
    .toUpperCase()
    .replace(/[^A-Z0-9_-]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 32);
  return cleaned || "BUS-01";
}

function classifyOccupancy(occupancyPercent: number, rawCount: number, capacity: number): OccupancyStatus {
  if (rawCount <= 0) return "EMPTY";
  if (rawCount > capacity || occupancyPercent >= 93) return "OVERLOADED";
  if (occupancyPercent >= 71) return "HIGH";
  if (occupancyPercent >= 41) return "MEDIUM";
  return "LOW";
}

function getJpegDimensions(bytes: Uint8Array): { width: number; height: number } | null {
  if (bytes.byteLength < 4 || bytes[0] !== 0xff || bytes[1] !== 0xd8) return null;
  let i = 2;
  while (i + 8 < bytes.byteLength) {
    if (bytes[i] !== 0xff) {
      i++;
      continue;
    }
    const marker = bytes[i + 1];
    if (marker === 0xd9 || marker === 0xda) break;
    if (marker === 0xc0 || marker === 0xc1 || marker === 0xc2) {
      const h = (bytes[i + 5] << 8) | bytes[i + 6];
      const w = (bytes[i + 7] << 8) | bytes[i + 8];
      if (w > 0 && h > 0) return { width: w, height: h };
    }
    const segLen = (bytes[i + 2] << 8) | bytes[i + 3];
    if (segLen < 2) break;
    i += 2 + segLen;
  }
  return null;
}

function computeBoxIoU(a: DetrBox, b: DetrBox): number {
  const ix1 = Math.max(a.xmin, b.xmin);
  const iy1 = Math.max(a.ymin, b.ymin);
  const ix2 = Math.min(a.xmax, b.xmax);
  const iy2 = Math.min(a.ymax, b.ymax);
  const iw = Math.max(0, ix2 - ix1);
  const ih = Math.max(0, iy2 - iy1);
  const inter = iw * ih;
  if (inter <= 0) return 0;
  const areaA = Math.max(1, (a.xmax - a.xmin) * (a.ymax - a.ymin));
  const areaB = Math.max(1, (b.xmax - b.xmin) * (b.ymax - b.ymin));
  return inter / (areaA + areaB - inter);
}

function deduplicatePeople(items: PersonBox[]): PersonBox[] {
  const sorted = [...items].sort((a, b) => b.score - a.score);
  const kept: PersonBox[] = [];
  for (const cand of sorted) {
    if (!cand.box) {
      kept.push(cand);
      continue;
    }
    const isDup = kept.some((k) => k.box && computeBoxIoU(k.box, cand.box!) > 0.65);
    if (!isDup) kept.push(cand);
  }
  return kept;
}

function estimateFrameCoverage(people: PersonBox[], imgSize: { width: number; height: number } | null): number {
  if (people.length === 0) return 0;
  let maxW = imgSize?.width || 0;
  let maxH = imgSize?.height || 0;
  for (const p of people) {
    if (!p.box) continue;
    if (p.box.xmax > maxW) maxW = p.box.xmax;
    if (p.box.ymax > maxH) maxH = p.box.ymax;
  }
  if (maxW <= 0 || maxH <= 0) return 0;

  const cols = 16;
  const rows = 12;
  const grid = new Uint8Array(cols * rows);
  for (const p of people) {
    if (!p.box) continue;
    const c0 = Math.max(0, Math.floor((p.box.xmin / maxW) * cols));
    const c1 = Math.min(cols - 1, Math.floor((p.box.xmax / maxW) * cols));
    const r0 = Math.max(0, Math.floor((p.box.ymin / maxH) * rows));
    const r1 = Math.min(rows - 1, Math.floor((p.box.ymax / maxH) * rows));
    for (let r = r0; r <= r1; r++) {
      for (let c = c0; c <= c1; c++) {
        grid[r * cols + c] = 1;
      }
    }
  }
  let filled = 0;
  for (let i = 0; i < grid.length; i++) filled += grid[i];
  return filled / grid.length;
}

function detectMimeType(bytes: Uint8Array): string | null {
  if (bytes.byteLength < 12) return null;
  if (bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return "image/jpeg";
  if (bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47) return "image/png";
  if (
    bytes[0] === 0x52 && bytes[1] === 0x49 && bytes[2] === 0x46 && bytes[3] === 0x46 &&
    bytes[8] === 0x57 && bytes[9] === 0x45 && bytes[10] === 0x42 && bytes[11] === 0x50
  ) {
    return "image/webp";
  }
  return null;
}

async function readBoundedBytes(stream: ReadableStream<Uint8Array>, maxBytes: number): Promise<Uint8Array> {
  const reader = stream.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;

  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    if (!value) continue;
    total += value.byteLength;
    if (total > maxBytes) {
      await reader.cancel();
      throw new Error("PAYLOAD_TOO_LARGE");
    }
    chunks.push(value);
  }

  const merged = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    merged.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return merged;
}

async function extractImageBytes(request: Request): Promise<Uint8Array> {
  const contentLength = Number(request.headers.get("content-length") || "0");
  if (Number.isFinite(contentLength) && contentLength > MAX_IMAGE_BYTES) {
    throw new Error("PAYLOAD_TOO_LARGE");
  }

  const contentType = (request.headers.get("content-type") || "").toLowerCase();
  if (contentType.includes("multipart/form-data")) {
    const form = await request.formData();
    const entry = form.get("file") || form.get("image");
    if (!(entry instanceof File)) {
      throw new Error("MISSING_IMAGE");
    }
    if (entry.size > MAX_IMAGE_BYTES) {
      throw new Error("PAYLOAD_TOO_LARGE");
    }
    return new Uint8Array(await entry.arrayBuffer());
  }

  if (!request.body) {
    throw new Error("MISSING_IMAGE");
  }
  return readBoundedBytes(request.body, MAX_IMAGE_BYTES);
}

async function pushToFirebaseRtdb(env: Env, busId: string, record: BusOccupancyRecord): Promise<void> {
  const baseUrl = env.FIREBASE_RTDB_URL.replace(/\/+$/, "");
  const pathPrefix = env.FIREBASE_OCCUPANCY_PATH.replace(/\/+$/, "");
  const targetUrl = `${baseUrl}${pathPrefix}/${busId}.json`;

  const res = await fetch(targetUrl, {
    method: "PATCH",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      busId: record.busId,
      personCount: record.personCount,
      capacity: record.capacity,
      occupancyPercent: record.occupancyPercent,
      status: record.status,
      threshold: record.threshold,
      latestImageUrl: record.imageUrl,
      snapshotId: record.id,
      captureRequested: false,
      updatedAt: record.updatedAt,
      latencyMs: record.latencyMs,
      source: "cloudflare-detr-resnet-50",
    }),
  });

  if (!res.ok) {
    console.error(JSON.stringify({
      event: "firebase_rtdb_push_failed",
      status: res.status,
      busId,
    }));
  }
}

async function serveStoredImage(env: Env, key: string, cacheControl: string): Promise<Response> {
  const { value, metadata } = await env.FRAME_STORE.getWithMetadata<{ contentType?: string }>(key, "arrayBuffer");
  if (!value) {
    return jsonResponse({ ok: false, error: "Snapshot not found or expired." }, 404);
  }
  return new Response(value, {
    status: 200,
    headers: {
      ...CORS_HEADERS,
      "Content-Type": metadata?.contentType || "image/jpeg",
      "Cache-Control": cacheControl,
    },
  });
}

function buildViewerHtml(busId: string): string {
  const escaped = busId.replace(/[^A-Z0-9_-]/g, "");
  return `<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>SISTCAP Live Occupancy — ${escaped}</title>
  <style>
    * { box-sizing: border-box; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }
    body { margin: 0; background: #f8fafc; color: #0f172a; padding: 20px; }
    .wrap { max-width: 820px; margin: 0 auto; }
    .card { background: #fff; border: 1px solid #e2e8f0; border-radius: 20px; padding: 20px; box-shadow: 0 6px 24px rgba(15,23,42,0.06); }
    .top { display: flex; justify-content: space-between; align-items: center; gap: 12px; flex-wrap: wrap; }
    .pill { background: #eff6ff; color: #1d4ed8; font-weight: 800; padding: 6px 12px; border-radius: 999px; font-size: 13px; }
    .pct { font-size: 38px; font-weight: 900; margin: 12px 0 4px; }
    .bar { height: 10px; background: #e2e8f0; border-radius: 999px; overflow: hidden; margin: 10px 0 18px; }
    .fill { height: 100%; background: #16a34a; width: 0%; transition: width 0.3s ease; }
    .stage { position: relative; background: #0f172a; border-radius: 14px; overflow: hidden; min-height: 240px; display: flex; align-items: center; justify-content: center; }
    .stage img { width: 100%; height: auto; display: block; }
    .stage canvas { position: absolute; inset: 0; width: 100%; height: 100%; pointer-events: none; }
    .strip { display: flex; gap: 10px; overflow-x: auto; padding-top: 14px; }
    .thumb { border: 2px solid transparent; border-radius: 10px; cursor: pointer; overflow: hidden; width: 112px; flex: 0 0 auto; background: #f1f5f9; text-align: left; padding: 0; }
    .thumb.active { border-color: #2563eb; }
    .thumb img { width: 100%; height: 68px; object-fit: cover; display: block; }
    .thumb span { display: block; padding: 4px 6px; font-size: 11px; font-weight: 700; color: #334155; }
  </style>
</head>
<body>
  <div class="wrap">
    <div class="card">
      <div class="top">
        <span class="pill" id="bus-badge">BUS ${escaped} · LIVE</span>
        <button onclick="loadData()" style="padding:8px 14px;border-radius:10px;border:1px solid #cbd5e1;background:#fff;font-weight:700;cursor:pointer;">Refresh</button>
      </div>
      <div class="pct" id="pct-text">--%</div>
      <div id="sub-text" style="color:#475569;font-size:14px;font-weight:600;">Waiting for snapshot...</div>
      <div class="bar"><div class="fill" id="bar-fill"></div></div>
      <div class="stage">
        <img id="main-img" alt="Captured Bus Frame" />
        <canvas id="overlay"></canvas>
      </div>
      <div class="strip" id="history-strip"></div>
    </div>
  </div>
  <script>
    const busId = ${JSON.stringify(escaped)};
    let activeRecord = null;
    function drawBoxes(item) {
      const img = document.getElementById('main-img');
      const canvas = document.getElementById('overlay');
      const rect = img.getBoundingClientRect();
      canvas.width = rect.width || img.naturalWidth || 640;
      canvas.height = rect.height || img.naturalHeight || 480;
      const ctx = canvas.getContext('2d');
      ctx.clearRect(0, 0, canvas.width, canvas.height);
      const sx = canvas.width / (img.naturalWidth || canvas.width);
      const sy = canvas.height / (img.naturalHeight || canvas.height);
      for (const p of (item.people || [])) {
        if (!p.box) continue;
        const x = p.box.xmin * sx;
        const y = p.box.ymin * sy;
        const w = (p.box.xmax - p.box.xmin) * sx;
        const h = (p.box.ymax - p.box.ymin) * sy;
        ctx.strokeStyle = '#22c55e';
        ctx.lineWidth = 2.5;
        ctx.strokeRect(x, y, w, h);
        ctx.fillStyle = '#16a34a';
        ctx.font = 'bold 11px sans-serif';
        ctx.fillRect(x, Math.max(0, y - 16), 62, 16);
        ctx.fillStyle = '#fff';
        ctx.fillText('person ' + Math.round(p.score * 100) + '%', x + 4, Math.max(12, y - 4));
      }
    }
    function selectSnapshot(item) {
      activeRecord = item;
      document.getElementById('pct-text').textContent = item.occupancyPercent + '% Occupied';
      document.getElementById('sub-text').textContent =
        item.personCount + ' / ' + item.capacity + ' passengers · ' + item.status + ' · ' + new Date(item.updatedAt).toLocaleString();
      const fill = document.getElementById('bar-fill');
      fill.style.width = item.occupancyPercent + '%';
      fill.style.background = item.occupancyPercent >= 85 ? '#dc2626' : (item.occupancyPercent >= 50 ? '#f59e0b' : '#16a34a');
      const img = document.getElementById('main-img');
      img.onload = () => drawBoxes(item);
      img.src = item.imageUrl + '?t=' + Date.now();
    }
    async function loadData() {
      const res = await fetch('/status?busId=' + encodeURIComponent(busId));
      const data = await res.json();
      if (!data.hasData) {
        document.getElementById('sub-text').textContent = 'No camera snapshot stored yet for ' + busId;
        return;
      }
      selectSnapshot(data);
      const strip = document.getElementById('history-strip');
      strip.innerHTML = '';
      for (const h of (data.history || [])) {
        const btn = document.createElement('button');
        btn.className = 'thumb' + (h.id === data.id ? ' active' : '');
        btn.innerHTML = '<img src="' + h.imageUrl + '" /><span>' + h.occupancyPercent + '% (' + h.personCount + ')</span>';
        btn.onclick = () => selectSnapshot(h);
        strip.appendChild(btn);
      }
    }
    loadData();
  </script>
</body>
</html>`;
}

export default {
  async fetch(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: CORS_HEADERS });
    }

    const url = new URL(request.url);
    const defaultCapacity = Number(env.DEFAULT_BUS_CAPACITY) || 28;
    const defaultConfidence = Number(env.DEFAULT_CONFIDENCE) || 0.35;
    const busId = sanitizeBusId(url.searchParams.get("busId") || request.headers.get("x-bus-id"));

    if (request.method === "GET" || request.method === "HEAD") {
      if (url.pathname === "/" || url.pathname === "/health") {
        return jsonResponse({
          ok: true,
          service: "sistcap-occupancy",
          model: "@cf/facebook/detr-resnet-50",
          storage: "Cloudflare Workers KV (FRAME_STORE)",
          defaultCapacity,
          defaultConfidence,
          endpoints: {
            analyze: "POST /analyze?busId=BUS-01&push=1",
            requestCapture: "POST /request-capture?busId=BUS-01",
            pollCapture: "GET /poll?busId=BUS-01",
            status: "GET /status?busId=BUS-01",
            images: "GET /images?busId=BUS-01",
            latestImage: "GET /latest.jpg?busId=BUS-01",
            snapshotImage: "GET /image/<snapshotId>",
            viewer: "GET /viewer?busId=BUS-01",
          },
        });
      }

      if (url.pathname === "/poll") {
        const pending = await env.FRAME_STORE.get(`cmd:${busId}`);
        return new Response(pending === "1" ? "1" : "0", {
          status: 200,
          headers: { ...CORS_HEADERS, "Content-Type": "text/plain", "Cache-Control": "no-store" },
        });
      }

      if (url.pathname === "/viewer") {
        return new Response(buildViewerHtml(busId), {
          status: 200,
          headers: { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" },
        });
      }

      if (url.pathname === "/status" || url.pathname === "/images") {
        const stored = await env.FRAME_STORE.get<BusOccupancyRecord>(`meta:${busId}`, "json");
        if (!stored) {
          return jsonResponse({
            ok: true,
            hasData: false,
            busId,
            occupancyPercent: 0,
            personCount: 0,
            capacity: defaultCapacity,
            status: "EMPTY",
            history: [],
          });
        }
        return jsonResponse(stored);
      }

      if (url.pathname === "/latest.jpg") {
        const stored = await env.FRAME_STORE.get<BusOccupancyRecord>(`meta:${busId}`, "json");
        if (!stored?.id) {
          return jsonResponse({ ok: false, error: `No snapshot stored for ${busId}` }, 404);
        }
        return serveStoredImage(env, stored.id, "no-store");
      }

      if (url.pathname.startsWith("/image/")) {
        const key = decodeURIComponent(url.pathname.slice("/image/".length)).replace(/^\/+/, "");
        if (!key.startsWith("snap:")) {
          return jsonResponse({ ok: false, error: "Invalid snapshot key." }, 400);
        }
        return serveStoredImage(env, key, "public, max-age=3600");
      }

      return jsonResponse({ ok: false, error: "Not found." }, 404);
    }

    if (request.method === "POST" && url.pathname === "/request-capture") {
      const requestedAt = new Date().toISOString();
      await env.FRAME_STORE.put(`cmd:${busId}`, "1", { expirationTtl: 120 });
      if (env.FIREBASE_RTDB_URL) {
        const baseUrl = env.FIREBASE_RTDB_URL.replace(/\/+$/, "");
        const pathPrefix = env.FIREBASE_OCCUPANCY_PATH.replace(/\/+$/, "");
        ctx.waitUntil(
          fetch(`${baseUrl}${pathPrefix}/${busId}.json`, {
            method: "PATCH",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({ captureRequested: true, captureRequestedAt: requestedAt }),
          })
        );
      }
      return jsonResponse({ ok: true, busId, captureRequested: true, requestedAt });
    }

    if (request.method !== "POST" || (url.pathname !== "/" && url.pathname !== "/analyze")) {
      return jsonResponse({ ok: false, error: "Not found. Use POST /analyze or POST /request-capture." }, 404);
    }

    const startedAt = Date.now();
    let imageBytes: Uint8Array;
    try {
      imageBytes = await extractImageBytes(request);
    } catch (err) {
      const code = err instanceof Error ? err.message : "INVALID_IMAGE";
      if (code === "PAYLOAD_TOO_LARGE") {
        return jsonResponse({ ok: false, error: "Image exceeds 2 MB limit." }, 413);
      }
      return jsonResponse({ ok: false, error: "Missing image payload in request body." }, 400);
    }

    const mimeType = detectMimeType(imageBytes);
    if (!mimeType) {
      return jsonResponse({ ok: false, error: "Invalid image format. Send JPEG, PNG, or WebP bytes." }, 400);
    }

    const capacityParam = Number(url.searchParams.get("capacity") || defaultCapacity);
    const capacity = Number.isFinite(capacityParam) && capacityParam > 0 ? Math.round(capacityParam) : defaultCapacity;
    const thresholdParam = Number(url.searchParams.get("threshold") || defaultConfidence);
    const threshold =
      Number.isFinite(thresholdParam) && thresholdParam > 0 && thresholdParam < 1
        ? thresholdParam
        : defaultConfidence;

    const shouldPushRtdb =
      url.searchParams.get("push") === "1" || request.headers.get("x-push-firebase") === "1";

    try {
      // Store raw photo first so every model run has an inspectable archived frame
      const snapId = `snap:${busId}:${Date.now()}`;
      const imageUrl = `${url.origin}/image/${encodeURIComponent(snapId)}`;
      await env.FRAME_STORE.put(snapId, imageBytes, {
        expirationTtl: IMAGE_TTL_SECONDS,
        metadata: { contentType: mimeType, busId },
      });

      const rawOutput = await env.AI.run("@cf/facebook/detr-resnet-50", {
        image: [...imageBytes],
      });

      const detections: DetrDetection[] = Array.isArray(rawOutput) ? rawOutput : [];
      const rawPeople: PersonBox[] = detections
        .filter((d) => d.label === "person" && (d.score ?? 0) >= threshold)
        .map((d) => ({
          score: Number((d.score ?? 0).toFixed(3)),
          box: d.box ?? null,
        }));

      const people = deduplicatePeople(rawPeople);
      const personCount = people.length;
      const countPct = (personCount / capacity) * 100;
      const coverage = estimateFrameCoverage(people, getJpegDimensions(imageBytes));
      // Dense aisle standing coverage boosts percentage when foreground riders occlude rear seats
      const densityBoost = personCount >= Math.round(capacity * 0.55) && coverage >= 0.7 ? Math.round((coverage - 0.65) * 40) : 0;
      const occupancyPercent = Math.min(100, Math.max(0, Math.round(countPct + densityBoost)));
      const status = classifyOccupancy(occupancyPercent, personCount, capacity);
      const latencyMs = Date.now() - startedAt;
      const updatedAt = new Date().toISOString();

      const prevMeta = await env.FRAME_STORE.get<BusOccupancyRecord>(`meta:${busId}`, "json");
      const currentSnapshot: StoredSnapshotMeta = {
        id: snapId,
        imageUrl,
        personCount,
        capacity,
        occupancyPercent,
        status,
        threshold,
        totalObjectsDetected: detections.length,
        imageBytes: imageBytes.byteLength,
        latencyMs,
        updatedAt,
        people,
      };
      const prevHistory = Array.isArray(prevMeta?.history) ? prevMeta.history : [];
      const history = [currentSnapshot, ...prevHistory].slice(0, MAX_HISTORY_ITEMS);

      const record: BusOccupancyRecord = {
        ok: true,
        hasData: true,
        busId,
        model: "@cf/facebook/detr-resnet-50",
        ...currentSnapshot,
        history,
      };

      ctx.waitUntil(
        Promise.all([
          env.FRAME_STORE.put(`meta:${busId}`, JSON.stringify(record), {
            expirationTtl: IMAGE_TTL_SECONDS,
          }),
          env.FRAME_STORE.delete(`cmd:${busId}`),
        ])
      );

      if (shouldPushRtdb && env.FIREBASE_RTDB_URL) {
        ctx.waitUntil(pushToFirebaseRtdb(env, busId, record));
      }

      console.log(JSON.stringify({
        event: "occupancy_analyzed_and_stored",
        busId,
        snapId,
        personCount,
        occupancyPercent,
        status,
        latencyMs,
      }));

      return jsonResponse({
        ...record,
        viewerUrl: `${url.origin}/viewer?busId=${encodeURIComponent(busId)}`,
      });
    } catch (err) {
      const message = err instanceof Error ? err.message : "Inference failure";
      console.error(JSON.stringify({ event: "inference_error", busId, message }));
      return jsonResponse({ ok: false, error: message }, 502);
    }
  },
} satisfies ExportedHandler<Env>;
