<?php
require_once __DIR__ . '/lib.php';
header('Vary: User-Agent, Accept');
method();
$type = index_type($_SERVER['HTTP_ACCEPT'] ?? '', $_SERVER['HTTP_USER_AGENT'] ?? '');
if ($type === null) stop(406);
if ($type === 'shell') {
    require __DIR__ . '/install.php';
    return;
}
header('Content-Type: text/html; charset=utf-8');
$nonce = base64_encode(random_bytes(18));
header("Content-Security-Policy: default-src 'none'; style-src 'nonce-$nonce'; script-src 'nonce-$nonce'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'");
$bootstrap = "https://raw.githubusercontent.com/{$config['repo']}/main/site/install.sh";
?><!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<title>Install Zwei</title>
<style nonce="<?= $nonce ?>">
:root {
  color-scheme: light dark;
  --page: #fafaf9;
  --ink: #242426;
  --muted: #626268;
  --toast: #29292c;
  --toast-ink: #fff;
  font-family: -apple-system, BlinkMacSystemFont, system-ui, sans-serif;
}
@media (prefers-color-scheme: dark) {
  :root { --page: #171719; --ink: #efeff0; --muted: #aaaab0; --toast: #e7e7eb; --toast-ink: #202023; }
}
* { box-sizing: border-box; }
body {
  margin: 0; min-height: 100vh; min-height: 100dvh;
  display: grid; place-items: center; padding: 1rem;
  color: var(--ink); background: var(--page);
}
main { position: relative; text-align: center; width: min(100%, 66rem); }
button {
  max-width: 100%; min-height: 44px; padding: .5rem; border: 0;
  border-radius: .55rem; background: transparent; color: inherit;
  cursor: copy; touch-action: manipulation; -webkit-tap-highlight-color: transparent;
}
button:focus-visible { outline: 2px solid Highlight; outline-offset: 2px; }
code {
  font: 500 clamp(.95rem, 2.1vw, 1.32rem)/1.55 ui-monospace, SFMono-Regular, Menlo, monospace;
  overflow-wrap: anywhere; -webkit-user-select: all; user-select: all;
}
p { margin: .35rem 0 0; color: var(--muted); font-size: .82rem; line-height: 1.5; }
#status {
  position: absolute; inset-inline-start: 50%; bottom: calc(100% + .5rem);
  transform: translateX(-50%); border-radius: 1rem; padding: .3rem .75rem;
  background: var(--toast); color: var(--toast-ink); font-size: .76rem;
  pointer-events: none; opacity: 0; transition: opacity .12s ease;
}
#status:not(:empty) { opacity: 1; }
@media (prefers-reduced-motion: reduce) { #status { transition: none; } }
</style>
</head>
<body>
<main aria-label="Install Zwei">
  <button id="copy" type="button" aria-label="Copy install command" aria-describedby="command hint"><code id="command">curl --proto '=https' -fsSL <?= htmlspecialchars($bootstrap, ENT_QUOTES) ?> | sh</code></button>
  <p id="hint">Click to copy, then paste into Terminal.</p>
  <span id="status" role="status"></span>
</main>
<script nonce="<?= $nonce ?>">
const command = document.getElementById('command');
const button = document.getElementById('copy');
const hint = document.getElementById('hint');
const status = document.getElementById('status');
const local = new URL(window.location.href);
if (local.protocol === 'https:' && !local.username && !local.password) {
  local.search = '';
  local.hash = '';
  local.pathname = local.pathname.replace(/\/index\.php$/, '/').replace(/\/?$/, '/');
  const url = local.href.replace(/'/g, '%27');
  const argument = /^[a-z0-9.:/_%-]+$/i.test(url) ? url : "'" + url + "'";
  command.textContent = "curl --proto '=https' -fsSL " + argument + ' | sh';
}
const touch = matchMedia('(pointer: coarse)').matches || navigator.maxTouchPoints > 0;
const instruction = touch ? 'Tap to copy, then paste into Terminal.' : hint.textContent;
hint.textContent = instruction;
function selectCommand() {
  const range = document.createRange();
  range.selectNodeContents(command);
  const selection = window.getSelection();
  selection.removeAllRanges();
  selection.addRange(range);
}
let timer;
button.addEventListener('click', async () => {
  selectCommand();
  clearTimeout(timer);
  status.textContent = '';
  try {
    await navigator.clipboard.writeText(command.textContent);
  } catch {
    selectCommand();
    try {
      if (!document.execCommand('copy')) throw new Error();
    } catch {
      hint.textContent = touch ? 'Touch and hold to copy, then paste into Terminal.'
        : 'Press ' + (/Mac/.test(navigator.platform) ? '⌘C' : 'Ctrl+C') + ', then paste into Terminal.';
      return;
    }
  }
  hint.textContent = instruction;
  status.textContent = 'Copied';
  timer = setTimeout(() => { status.textContent = ''; }, 1800);
});
</script>
</body>
</html>
