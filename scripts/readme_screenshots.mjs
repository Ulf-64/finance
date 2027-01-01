// Takes the still screenshots of the README (docs/screenshots/*.png).
//
// Expects the app running with the demo data, see scripts/demo_server.exs:
//
//   npm install --no-save playwright   # once, in the repo root
//   node scripts/readme_screenshots.mjs
//
// BASE_URL (default http://localhost:4100), OUT_DIR (default docs/screenshots)
// and CHROME_PATH (a local Chrome if Playwright's own browser is missing)
// can be set in the environment.
import { chromium } from "playwright";
import { fileURLToPath } from "node:url";

const base = process.env.BASE_URL || "http://localhost:4100";
const out = process.env.OUT_DIR || fileURLToPath(new URL("../docs/screenshots/", import.meta.url));

// Early in a month the current one has only a few bookings; the transaction
// list shows the previous full month instead.
const monthStart = new Date(new Date().getFullYear(), new Date().getMonth() - 1, 1);
const monthEnd = new Date(monthStart.getFullYear(), monthStart.getMonth() + 1, 0);
const isoDate = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
const prevMonth = `?from=${isoDate(monthStart)}&to=${isoDate(monthEnd)}`;

const SHOTS = [
  { path: "/dashboard", name: "dashboard-dark", dark: true },
  { path: "/transactions" + prevMonth, name: "transactions" },
  // December has no income yet in the demo data; show November.
  { path: "/reports", name: "reports", act: (p) => p.click("#period-prev") },
  { path: "/liquiditaet", name: "liquidity" },
  // Monthly demo history: the 12-month view shows it as a curve, not steps.
  { path: "/depots", name: "depots", act: (p) => p.click('[phx-click="portfolio_range"][phx-value-days="365"]') },
  { path: "/depots/steuern", name: "tax" },
];

async function login(browser, dark) {
  const ctx = await browser.newContext({ viewport: { width: 1440, height: 900 }, deviceScaleFactor: 2, locale: "de-DE", colorScheme: dark ? "dark" : "light" });
  const page = await ctx.newPage();
  await page.goto(base + "/users/log-in");
  // Typing before LiveView connects loses the submit.
  await page.waitForSelector(".phx-connected");
  await page.fill("#login_form_password_email", "demo@finance.local");
  await page.fill("#user_password", "demo-passwort-2026");
  await Promise.all([page.waitForURL((u) => !u.pathname.includes("log-in")), page.click("#login_form_password button")]);
  return page;
}

const browser = await chromium.launch(process.env.CHROME_PATH ? { executablePath: process.env.CHROME_PATH } : {});
const light = await login(browser, false);
const dark = await login(browser, true);
for (const shot of SHOTS) {
  const page = shot.dark ? dark : light;
  await page.goto(base + shot.path);
  await page.waitForSelector(".phx-connected");
  if (shot.act) await shot.act(page);
  await page.waitForLoadState("networkidle");
  await page.waitForTimeout(1500);
  await page.screenshot({ path: `${out}/${shot.name}.png` });
  console.log("saved", shot.name);
}
await browser.close();
