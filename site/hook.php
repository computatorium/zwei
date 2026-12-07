<?php
require_once __DIR__ . '/lib.php';
method('POST');
$sig = $_SERVER['HTTP_X_HUB_SIGNATURE_256'] ?? '';
if ($config['secret'] === '' || !preg_match('/^sha256=[a-f0-9]{64}$/D', $sig)) stop(401);
$limit = 1048576;
$body = file_get_contents('php://input', false, null, 0, $limit + 1);
if ($body === false || strlen($body) > $limit) stop(413);
if (!hash_equals('sha256=' . hash_hmac('sha256', $body, $config['secret']), $sig)) stop(401);
$data = json_decode($body, true);
if (!is_array($data)) stop(400);
if (($_SERVER['HTTP_X_GITHUB_EVENT'] ?? '') === 'release'
    && in_array($data['action'] ?? '', ['published', 'released', 'edited', 'created'], true)) {
    $tag = $data['release']['tag_name'] ?? '';
    if (!is_string($tag) || !preg_match('~^v?' . VERSION_PATTERN . '$~D', $tag)) stop(400);
    $cache = private_dir('cache');
    if (!$cache) stop(503);
    $lock = fopen("$cache/mirror.lock", 'c');
    if (!$lock || !flock($lock, LOCK_EX)) stop(503);
    $rel = release(true);
    if (!$rel) stop(503);
    if (version_compare(ltrim($tag, 'v'), ltrim($rel['tag_name'], 'v'), '>')) stop(503);
    $cached = "$cache/feed-" . $rel['tag_name'] . '.json';
    if (is_file($cached)) unlink($cached);
    if ($config['mirror'] && isset($rel['assets']['latest.json']) && !mirror($rel)) stop(503);
}
header('Content-Type: application/json');
echo '{"ok":true}';
