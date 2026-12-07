<?php
require_once __DIR__ . '/lib.php';
method();
$m = manifest();
if (!$m) stop(503);
header('Content-Type: application/json');
header('Cache-Control: public, max-age=300');
echo json_encode($m, JSON_UNESCAPED_SLASHES | JSON_PRETTY_PRINT);
