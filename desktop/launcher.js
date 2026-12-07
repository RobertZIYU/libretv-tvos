// Starts the bundled LibreTV server on 127.0.0.1 and opens the TV-style UI.
// Windows: an Edge/Chrome app window (no address bar), console hidden; closing the window quits.
// macOS: started by LibreTV.app (LTV_NO_BROWSER), which shows the UI in its own window.
const fs = require("fs");
const net = require("net");
const os = require("os");
const path = require("path");
const { exec, spawn } = require("child_process");

const PORT = Number(process.env.LTV_PORT) || 18080; // override only for testing; the apps expect 18080
const HOME_URL = `http://127.0.0.1:${PORT}/autologin.html`;
// Injected by build.sh. The server only listens on 127.0.0.1; its search API refuses to run without a password.
const PASSWORD = "__LTV_PASSWORD__";
const isWindows = process.platform === "win32";
const dataDir = isWindows ? path.join(process.env.LOCALAPPDATA || os.homedir(), "LibreTV") : path.join(os.homedir(), "Library", "Application Support", "LibreTV");

function log(...args) {
  const line = `[${new Date().toISOString()}] ${args.join(" ")}`;
  if (process.stdout.isTTY) console.log(args.join(" "));
  try {
    fs.mkdirSync(dataDir, { recursive: true });
    fs.appendFileSync(path.join(dataDir, "launcher.log"), line + "\n");
  } catch {}
}

/** An installed Chromium browser that can open an app window, preferring Edge (always present on Windows 10/11). */
function findAppBrowser() {
  if (!isWindows) return null;
  const roots = [process.env["ProgramFiles(x86)"], process.env.ProgramFiles, process.env.LOCALAPPDATA].filter(Boolean);
  const candidates = [
    ...roots.map((r) => path.join(r, "Microsoft", "Edge", "Application", "msedge.exe")),
    ...roots.map((r) => path.join(r, "Google", "Chrome", "Application", "chrome.exe")),
  ];
  return candidates.find((p) => fs.existsSync(p)) || null;
}

function openDefaultBrowser() {
  const cmd = isWindows ? `start "" "${HOME_URL}"` : process.platform === "darwin" ? `open "${HOME_URL}"` : `xdg-open "${HOME_URL}"`;
  exec(cmd);
}

/** Opens the app window; resolves when the user closes it (or immediately if an existing window took over). */
function openAppWindow(browser) {
  const profile = path.join(dataDir, "browser");
  fs.mkdirSync(profile, { recursive: true });
  // Skips the browser's welcome pages in this private profile.
  try { fs.closeSync(fs.openSync(path.join(profile, "First Run"), "a")); } catch {}
  const started = Date.now();
  const child = spawn(browser, [
    `--app=${HOME_URL}`,
    `--user-data-dir=${profile}`,
    "--no-first-run",
    "--no-default-browser-check",
    "--disable-background-mode",
    "--disable-features=msEdgeStartupBoost,Translate",
    "--autoplay-policy=no-user-gesture-required",
    "--window-size=1440,900",
  ], { stdio: "ignore" });
  return new Promise((resolve) => {
    child.on("error", (err) => { log("browser failed:", err.message); resolve({ handedOff: true }); });
    // A quick exit means a window from an earlier run took the request.
    child.on("exit", () => resolve({ handedOff: Date.now() - started < 5000 }));
  });
}

function portInUse() {
  return new Promise((resolve) => {
    const socket = net.connect(PORT, "127.0.0.1");
    socket.once("connect", () => { socket.destroy(); resolve(true); });
    socket.once("error", () => resolve(false));
  });
}

async function waitUntilReady() {
  for (let i = 0; i < 150; i++) {
    try {
      if ((await fetch(`http://127.0.0.1:${PORT}/api/status`)).ok) return true;
    } catch {}
    await new Promise((r) => setTimeout(r, 200));
  }
  return false;
}

function installHint() {
  if (!isWindows) return;
  const installed = path.join(process.env.LOCALAPPDATA || "", "Programs", "LibreTV");
  if (__dirname.toLowerCase() !== installed.toLowerCase()) console.log("  提示：双击 INSTALL.bat 可以安装到电脑，桌面上会出现 LibreTV 图标。\n");
}

function startServer() {
  let sources = "[]";
  try {
    sources = JSON.stringify(JSON.parse(fs.readFileSync(path.join(__dirname, "sources.json"), "utf8")));
  } catch (e) {
    log("sources.json 读取失败，将不带片源启动：" + e.message);
  }
  Object.assign(process.env, {
    PORT: String(PORT),
    HOSTNAME: "127.0.0.1",
    NODE_ENV: "production",
    PASSWORD,
    DEFAULT_SOURCES: sources,
  });
  require(path.join(__dirname, "app", "server.js"));
}

async function main() {
  const browser = process.env.LTV_NO_BROWSER ? null : findAppBrowser();

  // From START.bat: hand over to a copy without a console window, so only the app window shows.
  if (browser && !process.env.LTV_DETACHED) {
    spawn(process.execPath, [__filename], {
      cwd: __dirname,
      detached: true,
      windowsHide: true,
      stdio: "ignore",
      env: { ...process.env, LTV_DETACHED: "1" },
    }).unref();
    return;
  }

  if (await portInUse()) {
    log("LibreTV 已经在运行，打开窗口");
    if (browser) await openAppWindow(browser);
    else if (!process.env.LTV_NO_BROWSER) openDefaultBrowser();
    return;
  }

  // Started by the Mac app: exit with it, even if it is force quit.
  const parent = Number(process.env.LTV_PARENT_PID);
  if (parent) {
    setInterval(() => {
      try { process.kill(parent, 0); } catch { process.exit(0); }
    }, 2000).unref();
  }

  log("正在启动 LibreTV……");
  startServer();
  if (!(await waitUntilReady())) {
    log("启动超时");
    if (!browser) console.log("启动超时，请把这个窗口的内容截图发给帮你装的人。");
    process.exitCode = 1;
    return;
  }
  log("LibreTV 已启动：http://127.0.0.1:" + PORT);

  if (browser) {
    const { handedOff } = await openAppWindow(browser);
    // The user closed the window: quit. If an older window took over, keep serving it.
    if (!handedOff) process.exit(0);
    return;
  }
  if (process.env.LTV_NO_BROWSER) return;
  console.log("");
  console.log("  LibreTV 已启动：http://127.0.0.1:" + PORT);
  console.log("  浏览器没有自动打开的话，手动打开上面的地址。");
  console.log("");
  console.log("  看完关掉这个窗口就会退出。");
  console.log("");
  installHint();
  openDefaultBrowser();
}

process.title = "LibreTV";
main();
