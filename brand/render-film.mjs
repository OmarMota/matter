// Exports film.html as a 1920 × 1080, 30 fps MP4: each frame is drawn with
// FILM.render(t) and captured, then ffmpeg encodes H.264.
// Usage: node brand/render-film.mjs   (needs Playwright, here borrowed from
// Video_Producer, and ffmpeg)
import { chromium } from "/Users/omarmoota/Documents/LowCoding/Omar/Plaimaker/Video_Producer/node_modules/playwright/index.mjs";
import { execFileSync } from "node:child_process";
import { mkdtempSync, mkdirSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const out = path.join(here, "video", "matter-mark-sliders.mp4");
const frames = mkdtempSync(path.join(tmpdir(), "matter-film-"));
const fps = 30;

const browser = await chromium.launch();
const page = await browser.newPage({ viewport: { width: 1920, height: 1080 }, deviceScaleFactor: 1 });
await page.goto("file://" + path.join(here, "film.html"), { waitUntil: "networkidle" });
await page.evaluate(() => document.fonts.ready);
const duration = await page.evaluate(() => FILM.duration);
const total = Math.ceil(duration * fps);
for (let i = 0; i < total; i++) {
  await page.evaluate((t) => FILM.render(t), i / fps);
  await page.screenshot({ path: path.join(frames, `f${String(i).padStart(5, "0")}.png`) });
  if (i % 60 === 0) process.stdout.write(`${i}/${total}\n`);
}
await browser.close();

mkdirSync(path.dirname(out), { recursive: true });
execFileSync("ffmpeg", ["-y", "-loglevel", "error", "-framerate", String(fps), "-i", path.join(frames, "f%05d.png"),
  "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "14", "-preset", "slow", "-movflags", "+faststart", out]);
rmSync(frames, { recursive: true, force: true });
console.log(`${out} (${duration.toFixed(1)} s, ${total} frames)`);
