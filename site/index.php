<?php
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
    header('Content-Type: ' . ($shell ? 'text/x-shellscript' : 'text/plain') . '; charset=utf-8');
    echo $shell ? "#!/bin/sh\nprintf '%s\\n' '$why' >&2\nexit 1\n" : "$why\n";
    exit;
}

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

$command = $repo === 'computatorium/zwei'
    ? 'curl -fsSL https://zwei.cesa.casa | sh'
    : 'installer=$(curl -qfsSL --proto =https ' . $script . ') && sh -c "$installer" sh --repo ' . $repo;
$logo = file_get_contents(__DIR__ . '/logo.svg') ?: '';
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
  --page: #fbfbfd; --ink: #1d1d1f; --well: #f0f0f3; --well-hover: #e8e8ed; --edge: rgb(0 0 0 / .06);
  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", system-ui, sans-serif;
  -webkit-font-smoothing: antialiased;
}
@media (prefers-color-scheme: dark) {
  :root { --page: #000; --ink: #f5f5f7; --well: #1c1c1e; --well-hover: #232326; --edge: rgb(255 255 255 / .08); }
}
* { box-sizing: border-box; }
body {
  margin: 0; min-height: 100vh; min-height: 100svh; display: grid; place-items: center;
  color: var(--ink); background: var(--page); padding: 1rem 2vw;
}
main { min-width: 0; max-width: 41rem; display: flex; flex-direction: column; align-items: center; }
.logo svg { display: block; width: clamp(6rem, 24vw, 7.5rem); }
h1 { margin: .5rem 0 2rem; font-size: clamp(2.75rem, 7vw, 4rem); font-weight: 700; letter-spacing: -.035em; line-height: 1.05; }
button {
  display: flex; align-items: center; gap: min(3vw, 1.1rem); max-width: 100%;
  padding: .95rem min(3vw, 1.25rem); border: 1px solid var(--edge); border-radius: 1rem;
  background: var(--well); color: inherit; font: inherit; cursor: pointer;
  transition: background .2s, transform .2s cubic-bezier(.2, .8, .2, 1);
  -webkit-tap-highlight-color: transparent;
}
button:hover { background: var(--well-hover); }
button:active { transform: scale(.985); }
button:focus-visible { outline: 3px solid color-mix(in srgb, #0071e3 60%, transparent); outline-offset: 3px; }
code { min-width: 0; font: 500 clamp(.6875rem, 3.3vw, 1rem)/1.4 ui-monospace, "SF Mono", Menlo, monospace; overflow-wrap: anywhere; text-align: start; user-select: all; -webkit-user-select: all; }
.icon { position: relative; flex: none; width: 1.25rem; height: 1.25rem; }
.icon svg { position: absolute; inset: 0; transition: opacity .2s, transform .25s cubic-bezier(.2, .8, .2, 1); }
.icon .done { opacity: 0; transform: scale(.6); color: #30d158; }
.copied .icon .copy { opacity: 0; transform: scale(.6); }
.copied .icon .done { opacity: 1; transform: none; }
.sr { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); white-space: nowrap; }
@media (prefers-reduced-motion: reduce) { button, .icon svg { transition: none; } }
</style>
</head>
<body>
<main>
  <div class="logo" aria-hidden="true"><?= $logo ?></div>
  <h1>Zwei</h1>
  <button id="copy" type="button" aria-label="Copy install command" aria-describedby="command">
    <code id="command"><?= htmlspecialchars($command, ENT_QUOTES) ?></code>
    <span class="icon" aria-hidden="true">
      <svg class="copy" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round"><rect x="6.5" y="6.5" width="10" height="10" rx="2.4"/><path d="M13.5 6.5V5.4a1.9 1.9 0 0 0-1.9-1.9H5.4a1.9 1.9 0 0 0-1.9 1.9v6.2a1.9 1.9 0 0 0 1.9 1.9h1.1"/></svg>
      <svg class="done" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m4.5 10.5 3.5 3.5 7.5-8"/></svg>
    </span>
  </button>
  <span class="sr" id="status" role="status"></span>
</main>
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
      getSelection().removeAllRanges();
    } catch { return; }
  }
  button.classList.add('copied');
  status.textContent = 'Copied.';
  timer = setTimeout(() => { button.classList.remove('copied'); status.textContent = ''; }, 2000);
});
</script>
</body>
</html>
