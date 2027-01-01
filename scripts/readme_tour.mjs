// Records the animated tour of the README (docs/screenshots/demo-tour.gif).
//
// Expects the app running with the demo data, see scripts/demo_server.exs,
// plus Playwright and ffmpeg (brew install ffmpeg):
//
//   npm install --no-save playwright   # once, in the repo root
//   node scripts/readme_tour.mjs
//
// Playwright records video with its own ffmpeg build; if that is missing,
// link the Homebrew one, e.g.
//   ln -sf /opt/homebrew/bin/ffmpeg ~/Library/Caches/ms-playwright/ffmpeg-1013/ffmpeg-mac
//
// BASE_URL (default http://localhost:4100), OUT_DIR (default docs/screenshots)
// and CHROME_PATH (a local Chrome) can be set in the environment.
import { chromium } from "playwright";
import { execFileSync } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const base = process.env.BASE_URL || "http://localhost:4100";
const out = process.env.OUT_DIR || fileURLToPath(new URL("../docs/screenshots/", import.meta.url));
const W = 1280, H = 800;

// Headless video shows no mouse pointer, so the page draws its own.
const cursor = `
  window.addEventListener("DOMContentLoaded", () => {
    const c = document.createElement("div");
    Object.assign(c.style, {position:"fixed", width:"18px", height:"18px", borderRadius:"50%",
      background:"rgba(99,102,241,.55)", border:"2px solid white", boxShadow:"0 1px 4px rgba(0,0,0,.4)",
      zIndex:2147483647, pointerEvents:"none", left:"-50px", top:"-50px", transform:"translate(-50%,-50%)",
      transition:"width .15s, height .15s"});
    document.documentElement.appendChild(c);
    document.addEventListener("mousemove", e => { c.style.left = e.clientX+"px"; c.style.top = e.clientY+"px"; }, true);
    document.addEventListener("mousedown", () => { c.style.width = c.style.height = "12px"; }, true);
    document.addEventListener("mouseup", () => { c.style.width = c.style.height = "18px"; }, true);
  });`;

let pos = { x: W / 2, y: H / 2 };

async function moveTo(page, sel) {
  const box = await page.locator(sel).first().boundingBox();
  const x = box.x + box.width / 2, y = box.y + box.height / 2;
  await page.mouse.move(x, y, { steps: 25 });
  pos = { x, y };
  await page.waitForTimeout(250);
}

async function click(page, sel) {
  await moveTo(page, sel);
  await page.mouse.down();
  await page.mouse.up();
}

// Early in a month the current one has only a few bookings; the transaction
// list shows the previous full month instead.
const monthStart = new Date(new Date().getFullYear(), new Date().getMonth() - 1, 1);
const monthEnd = new Date(monthStart.getFullYear(), monthStart.getMonth() + 1, 0);
const isoDate = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
const prevMonth = `?from=${isoDate(monthStart)}&to=${isoDate(monthEnd)}`;

async function nav(page, href) {
  await click(page, `#app-sidebar a[href="${href}"]`);
  await page.waitForURL((u) => u.pathname === href);
  await page.waitForLoadState("networkidle");
  await page.mouse.move(pos.x, pos.y);
}

async function scroll(page, dy, steps = 30) {
  await page.mouse.move(W * 0.6, H * 0.5, { steps: 15 });
  for (let i = 0; i < steps; i++) { await page.mouse.wheel(0, dy / steps); await page.waitForTimeout(40); }
}

const videoDir = mkdtempSync(join(tmpdir(), "finance-tour-"));
const browser = await chromium.launch(process.env.CHROME_PATH ? { executablePath: process.env.CHROME_PATH } : {});
const ctx = await browser.newContext({ viewport: { width: W, height: H }, locale: "de-DE", colorScheme: "light", recordVideo: { dir: videoDir, size: { width: W, height: H } } });
const tStart = Date.now();
await ctx.addInitScript(cursor);
const page = await ctx.newPage();

// The login is recorded too and cut off below.
await page.goto(base + "/users/log-in");
await page.waitForSelector(".phx-connected");
await page.fill("#login_form_password_email", "demo@finance.local");
await page.fill("#user_password", "demo-passwort-2026");
await Promise.all([page.waitForURL((u) => !u.pathname.includes("log-in")), page.click("#login_form_password button")]);
await page.goto(base + "/dashboard");
await page.waitForSelector(".phx-connected");
await page.waitForLoadState("networkidle");
await page.waitForTimeout(500);
await page.mouse.move(pos.x, pos.y);
const offset = (Date.now() - tStart) / 1000;

await page.waitForTimeout(2500);
await scroll(page, 700); await page.waitForTimeout(1500);
await scroll(page, -700, 15); await page.waitForTimeout(500);

// Point the sidebar link at the previous month, so the live navigation opens it.
await page.evaluate((q) => document.querySelector('#app-sidebar a[href="/transactions"]').setAttribute("href", "/transactions" + q), prevMonth);
await click(page, `#app-sidebar a[href="/transactions${prevMonth}"]`);
await page.waitForURL((u) => u.pathname === "/transactions");
await page.waitForLoadState("networkidle"); await page.mouse.move(pos.x, pos.y);
await page.waitForTimeout(2500);
await scroll(page, 500); await page.waitForTimeout(1200);

await nav(page, "/reports"); await page.waitForTimeout(1500);
// December has no income yet in the demo data; show November.
await click(page, "#period-prev");
await page.waitForLoadState("networkidle"); await page.waitForTimeout(2200);
await scroll(page, 600); await page.waitForTimeout(1500);

await nav(page, "/liquiditaet"); await page.waitForTimeout(3000);
await nav(page, "/dashboard"); await page.waitForTimeout(1500);

const video = page.video();
await ctx.close();
const webm = await video.path();
await browser.close();

// 960 px wide, 10 fps and a 128-colour palette keep the GIF near 5 MB.
const gif = join(out, "demo-tour.gif");
execFileSync("ffmpeg", ["-y", "-v", "error", "-ss", offset.toFixed(1), "-i", webm, "-vf",
  "fps=10,scale=960:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=128:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle",
  gif], { stdio: "inherit" });
rmSync(videoDir, { recursive: true, force: true });
console.log("saved", gif);
