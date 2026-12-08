<?php
require_once __DIR__ . '/lib.php';
const SHELL_ERRORS = true;
method();
if ($config['repo'] === '') stop(503);
$script = file_get_contents(__DIR__ . '/install.sh');
if ($script === false) stop(503);
header('Content-Type: text/x-shellscript; charset=utf-8');
// The page at / answers browsers and curl alike, so shared caches must not keep either answer.
header('Cache-Control: ' . (isset($negotiated) ? 'private, no-store' : 'public, max-age=300'));
header('Vary: User-Agent, Accept');
$script = preg_replace("~^repo='[^']*'$~m", "repo='{$config['repo']}'", $script, 1);
try { $m = manifest(); } catch (Throwable) { $m = null; }
if (isset($m['commit'])) $script = preg_replace("~^pin=''$~m", "pin='v{$m['version']} {$m['commit']}'", $script, 1);
echo $script;
