<?php
require_once __DIR__ . '/lib.php';

$path = explode('?', $_SERVER['REQUEST_URI'], 2)[0];
if (PHP_SAPI !== 'cli-server') {
    $dir = rtrim(dirname($_SERVER['SCRIPT_NAME']), '/');
    if ($dir !== '' && str_starts_with($path, "$dir/")) $path = substr($path, strlen($dir));
}
$routes = [
    '/' => 'index', '/index.php' => 'index', '/install.sh' => 'install',
    '/install' => 'install', '/install.php' => 'install', '/latest.json' => 'latest', '/latest.php' => 'latest',
    '/download.php' => 'download', '/hook.php' => 'hook',
];
$route = $routes[$path] ?? null;
if (preg_match('~^/download/([A-Za-z0-9._-]+)$~D', $path, $match)) {
    $_GET['f'] = $match[1];
    $route = 'download';
}
if ($route === null) stop(404);
require __DIR__ . "/$route.php";
