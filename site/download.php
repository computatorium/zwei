<?php
require_once __DIR__ . '/lib.php';
method();
$name = $_GET['f'] ?? null;
if (!public_name($name)) stop(404);
if ($name === 'latest.json') {
    header('Content-Disposition: attachment; filename="latest.json"');
    require __DIR__ . '/latest.php';
    return;
}
$local = release_file($name);
if ($local && time() - filemtime($local) >= $config['ttl']) {
    $asset = release()['assets'][$name] ?? null;
    if ($asset) {
        if ($asset['digest'] === '' || $asset['digest'] !== 'sha256:' . hash_file('sha256', $local)) {
            $local = null;
        } elseif (is_writable($local)) {
            // Recheck a verified mirror at the next cache expiry.
            touch($local);
        }
    }
}
if ($local !== null) {
    $stream = fopen($local, 'rb');
    if (!$stream) stop(503);
    header('Content-Type: application/octet-stream');
    header('Content-Disposition: attachment; filename="' . $name . '"');
    header('Content-Length: ' . fstat($stream)['size']);
    header('Cache-Control: no-cache');
    if ($_SERVER['REQUEST_METHOD'] !== 'HEAD') fpassthru($stream);
    fclose($stream);
    return;
}
$url = release()['assets'][$name]['browser_download_url'] ?? null;
if ($url === null) stop(404);
header('Location: ' . $url, true, 302);
