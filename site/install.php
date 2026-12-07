<?php
require_once __DIR__ . '/lib.php';
method();
if ($config['repo'] === '') stop(503);
$script = file_get_contents(__DIR__ . '/install.sh');
if ($script === false) stop(503);
header('Content-Type: text/x-shellscript; charset=utf-8');
header('Cache-Control: public, max-age=300');
echo str_replace("repo='computatorium/zwei'", "repo='{$config['repo']}'", $script);
