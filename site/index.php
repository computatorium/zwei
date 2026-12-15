<?php
// Shell clients get a redirect to the installer on GitHub; browsers get a page with the install command.
ini_set('display_errors', '0');
header_remove('X-Powered-By');
header('Cache-Control: no-store');
header('Vary: User-Agent, Accept');
header('X-Content-Type-Options: nosniff');
header('Referrer-Policy: no-referrer');

$base = PHP_SAPI === 'cli-server' ? '' : rtrim(dirname($_SERVER['SCRIPT_NAME'] ?? '/'), '/');
$path = explode('?', $_SERVER['REQUEST_URI'] ?? '/', 2)[0];
if (PHP_SAPI === 'cli-server' && $path === '/logo.svg') return false;
$repo = getenv('ZWEI_REPO') ?: 'computatorium/zwei';
$shell = wants_shell($_SERVER['HTTP_ACCEPT'] ?? '', $_SERVER['HTTP_USER_AGENT'] ?? '');

function stop(int $status, bool $shell): void {
    http_response_code($status);
    $why = $status >= 500 ? 'The Zwei site is misconfigured. Try again later.'
        : "The Zwei site returned error $status. Check the address, then try again.";
    // `curl … | sh` runs whatever comes back, so even errors are a script that explains itself.
    header('Content-Type: ' . ($shell ? 'text/x-shellscript' : 'text/plain') . '; charset=utf-8');
    echo $shell ? "#!/bin/sh\nprintf '%s\\n' '$why' >&2\nexit 1\n" : "$why\n";
    exit;
}

/** Whether the client prefers a shell script (curl, wget) over a page. */
function wants_shell(string $accept, string $agent): bool {
    $weights = [];
    foreach (explode(',', strtolower($accept ?: '*/*')) as $entry) {
        $parts = array_map('trim', explode(';', $entry));
        $type = array_shift($parts);
        $q = 1.0;
        foreach ($parts as $param) {
            if (str_starts_with($param, 'q=')) {
                $value = substr($param, 2);
                $q = is_numeric($value) && $value >= 0 && $value <= 1 ? (float) $value : 0.0;
            }
        }
        $weights[$type] = max($weights[$type] ?? 0, $q);
    }
    $any = $weights['text/*'] ?? $weights['*/*'] ?? 0;
    $html = $weights['text/html'] ?? $any;
    $script = $weights['text/x-shellscript'] ?? $any;
    if ($html != $script) return $script > $html;
    if (isset($weights['text/x-shellscript']) !== isset($weights['text/html'])) return isset($weights['text/x-shellscript']);
    return (bool) preg_match('~^(?:curl|wget2?|fetch|httpie)(?:/|\s|$)~i', $agent);
}

if (!in_array($_SERVER['REQUEST_METHOD'] ?? '', ['GET', 'HEAD'], true)) {
    header('Allow: GET, HEAD');
    stop(405, $shell);
}
if (!in_array($path, [$base, "$base/", "$base/index.php", "$base/install.sh"], true)) stop(404, $shell);
if (!preg_match('~^[\w-]+/[\w-][\w.-]*$~D', $repo)) stop(503, $shell);
$script = "https://raw.githubusercontent.com/$repo/main/site/install.sh";
if ($shell || $path === "$base/install.sh") {
    header("Location: $script", true, 302);
    exit;
}

$command = 'installer=$(curl -qfsSL --proto =https ' . $script . ') && sh -c "$installer" sh';
if ($repo !== 'computatorium/zwei') $command .= ' --repo ' . $repo;
$logo = file_get_contents(__DIR__ . '/logo.svg') ?: '';
$e = static fn(string $s): string => htmlspecialchars($s, ENT_QUOTES);
header('Content-Type: text/html; charset=utf-8');
$nonce = base64_encode(random_bytes(18));
header("Content-Security-Policy: default-src 'none'; img-src 'self'; style-src 'nonce-$nonce'; script-src 'nonce-$nonce'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'");
?><!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<meta name="description" content="Zwei, the keyboard launcher for macOS.">
<link rel="icon" href="logo.svg" type="image/svg+xml">
<title>Zwei</title>
<style nonce="<?= $nonce ?>">
:root {
  --page: #fbfbfd; --ink: #1d1d1f; --muted: #6e6e73; --well: #f0f0f3; --well-hover: #e8e8ed; --edge: rgb(0 0 0 / .06);
  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", system-ui, sans-serif;
  -webkit-font-smoothing: antialiased;
}
@media (prefers-color-scheme: dark) {
  :root { --page: #000; --ink: #f5f5f7; --muted: #86868b; --well: #1c1c1e; --well-hover: #232326; --edge: rgb(255 255 255 / .08); }
}
* { box-sizing: border-box; }
html, body { height: 100%; }
body {
  margin: 0; display: grid; grid-template-rows: 1fr auto; place-items: center;
  color: var(--ink); background: var(--page); padding: 1.5rem;
}
main { width: min(100%, 41rem); min-width: 0; display: grid; grid-template-columns: minmax(0, 1fr); justify-items: center; text-align: center; animation: rise .7s cubic-bezier(.2, .8, .2, 1) both; }
.logo svg { display: block; width: 7.5rem; height: 7.5rem; }
h1 { margin: 1.25rem 0 0; font-size: clamp(2.75rem, 7vw, 4rem); font-weight: 700; letter-spacing: -.035em; line-height: 1.05; }
.tag { margin: .6rem 0 1.6rem; font-size: clamp(1.1rem, 2.4vw, 1.35rem); color: var(--muted); letter-spacing: -.01em; }
.info, #status { color: var(--muted); font-size: .95rem; line-height: 1.5; max-width: 36rem; margin: .6rem 0 1rem; }
#status { min-height: 1.5em; color: var(--ink); }
button {
  display: inline-flex; align-items: center; gap: 1.1rem; max-width: 100%;
  padding: .95rem 1rem .95rem 1.35rem; border: 1px solid var(--edge); border-radius: 1rem;
  background: var(--well); color: inherit; font: inherit; cursor: pointer;
  transition: background .2s, transform .2s cubic-bezier(.2, .8, .2, 1);
  -webkit-tap-highlight-color: transparent;
}
button:hover { background: var(--well-hover); }
button:active { transform: scale(.985); }
button:focus-visible { outline: 3px solid color-mix(in srgb, #0071e3 60%, transparent); outline-offset: 3px; }
code { min-width: 0; font: 500 clamp(.875rem, 2.3vw, 1rem)/1.4 ui-monospace, "SF Mono", Menlo, monospace; overflow-wrap: anywhere; text-align: start; user-select: all; -webkit-user-select: all; }
.prompt { color: var(--muted); user-select: none; -webkit-user-select: none; margin-inline-end: .55em; }
.icon { position: relative; flex: none; width: 1.25rem; height: 1.25rem; color: var(--muted); }
.icon svg { position: absolute; inset: 0; transition: opacity .2s, transform .25s cubic-bezier(.2, .8, .2, 1); }
.icon .done { opacity: 0; transform: scale(.6); color: #30d158; }
.copied .icon .copy { opacity: 0; transform: scale(.6); }
.copied .icon .done { opacity: 1; transform: none; }
footer { padding-top: 2rem; font-size: .8rem; color: var(--muted); }
footer a { color: inherit; text-decoration: none; }
footer a:hover { color: var(--ink); }
.sr { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); white-space: nowrap; }
@keyframes rise { from { opacity: 0; transform: translateY(.75rem); } }
@media (prefers-reduced-motion: reduce) { main, button, .icon svg { animation: none; transition: none; } }
</style>
</head>
<body>
<main>
  <div class="logo" aria-hidden="true"><?= $logo ?></div>
  <h1>Zwei</h1>
  <p class="tag">The keyboard launcher for macOS.</p>
  <p class="info">Build from source in Terminal on macOS 26 or later. Allow a few minutes and 4 GB free. You’ll need Apple’s Command Line Tools with Swift 6.2 and the macOS 26 SDK, plus Rust 1.88 or later with rust-docs.</p>
  <button id="copy" type="button">
    <span class="sr">Copy the install command: </span><code><span class="prompt" aria-hidden="true">$</span><span id="command"><?= $e($command) ?></span></code>
    <span class="icon" aria-hidden="true">
      <svg class="copy" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round"><rect x="6.5" y="6.5" width="10" height="10" rx="2.4"/><path d="M13.5 6.5V5.4a1.9 1.9 0 0 0-1.9-1.9H5.4a1.9 1.9 0 0 0-1.9 1.9v6.2a1.9 1.9 0 0 0 1.9 1.9h1.1"/></svg>
      <svg class="done" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m4.5 10.5 3.5 3.5 7.5-8"/></svg>
    </span>
  </button>
  <span id="status" role="status">Copy the command and paste it into Terminal.</span>
  <p class="info">After installation, open Settings from the Zwei menu bar icon to check your shortcut. Run the same command again to repair or update.</p>
  <p class="info">Upgrading to 0.3.0 resets init.lua and init.lua.bak once. Find the old files in Trash or your configuration folder. Workflows, packages and data stay in place.</p>
</main>
<footer><a href="https://github.com/<?= $e($repo) ?>">GitHub</a> · <a href="https://github.com/<?= $e($repo) ?>/releases">Releases</a></footer>
<script nonce="<?= $nonce ?>">
const button = document.getElementById('copy');
const command = document.getElementById('command');
const status = document.getElementById('status');
let timer;
function select() {
  const range = document.createRange();
  range.selectNodeContents(command);
  getSelection().removeAllRanges();
  getSelection().addRange(range);
}
button.addEventListener('click', async () => {
  clearTimeout(timer);
  button.classList.remove('copied');
  try {
    await navigator.clipboard.writeText(command.textContent);
  } catch {
    status.textContent = 'Select the command and press ⌘C to copy it.';
    try {
      select();
      if (!document.execCommand('copy')) return;
    } catch { return; }
  }
  button.classList.add('copied');
  status.textContent = 'Copied. Paste it into Terminal.';
  timer = setTimeout(() => { button.classList.remove('copied'); status.textContent = 'Copy the command and paste it into Terminal.'; }, 3500);
});
</script>
</body>
</html>
