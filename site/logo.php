<?php
require_once __DIR__ . '/lib.php';
method();
header('Content-Type: image/svg+xml');
header('Cache-Control: public, max-age=86400');
readfile(__DIR__ . '/logo.svg');
