<?php
$env = [];
foreach ([__DIR__ . '/release.env', dirname(__DIR__) . '/release.env'] as $f) {
    if (is_file($f)) {
        $env = parse_ini_file($f, false, INI_SCANNER_RAW) ?: [];
        break;
    }
}
$pick = static function (string $key, string $default = '') use ($env): string {
    $value = getenv($key);
    if ($value === false || $value === '') $value = $env[$key] ?? '';
    return $value === '' ? $default : $value;
};
$repo = $pick('ZWEI_REPO', 'computatorium/zwei');
$tap = $pick('ZWEI_TAP');
$root = realpath(($_SERVER['DOCUMENT_ROOT'] ?? '') ?: __DIR__) ?: __DIR__;
// Give PHP a writable private directory outside the document root for webhook mirroring.
$state = $pick('ZWEI_SITE_DATA', dirname($root) . '/.zwei-site-' . substr(hash('sha256', __DIR__), 0, 12));
return [
    'state' => $state,
    'repo' => preg_match('~^[\w.-]+/[\w.-]+$~D', $repo) ? $repo : '',
    'tap' => preg_match('~^[\w-]+/[\w-]+$~D', $tap) ? $tap : '',
    'token' => $pick('GITHUB_TOKEN'),
    'secret' => $pick('ZWEI_HOOK_SECRET'),
    // Set ZWEI_MIRROR=1 to keep a private copy of release assets.
    'mirror' => $pick('ZWEI_MIRROR') === '1',
    'ttl' => 600,
];
