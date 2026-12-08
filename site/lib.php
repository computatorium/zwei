<?php
ini_set('display_errors', '0');
header_remove('X-Powered-By');
header('Cache-Control: no-store');
header('X-Content-Type-Options: nosniff');
header('Referrer-Policy: no-referrer');
header("Content-Security-Policy: default-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'");
set_exception_handler(static function (Throwable $e) {
    error_log('Zwei site request failed: ' . $e->getMessage());
    stop(503);
});
$config = require __DIR__ . '/config.php';
const VERSION_PATTERN = '[0-9]+\.[0-9]+\.[0-9]+(?:-[A-Za-z0-9.-]+)?';

function stop(int $status): void {
    http_response_code($status);
    header('Cache-Control: no-store');
    $why = $status >= 500 ? 'The Zwei server is busy. Try again in a minute.'
        : "The Zwei server returned error $status. Check the address, then try again.";
    if (defined('SHELL_ERRORS')) {
        // `curl … | sh` runs whatever comes back, so even errors are a script that explains itself.
        header('Content-Type: text/x-shellscript; charset=utf-8');
        echo "#!/bin/sh\nprintf '%s\\n' '$why' >&2\nexit 1\n";
    } else {
        header('Content-Type: text/plain; charset=utf-8');
        echo "$why\n";
    }
    exit;
}

/** The folder this site is served from, e.g. "" or "/zwei". */
function base_path(): string {
    return PHP_SAPI === 'cli-server' ? '' : rtrim(dirname($_SERVER['SCRIPT_NAME'] ?? '/'), '/');
}

/** This site's host and base path, from the request, e.g. "example.com" or "example.com/zwei". */
function site_address(): ?string {
    $host = strtolower($_SERVER['HTTP_HOST'] ?? $_SERVER['SERVER_NAME'] ?? '');
    if (!preg_match('~^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)*(?::\d{1,5})?$~D', $host)) return null;
    $host = preg_replace('~:(?:80|443)$~', '', $host);
    $base = base_path();
    return preg_match('~^(?:/[A-Za-z0-9._-]+)*$~D', $base) ? $host . $base : null;
}

function method(string $allowed = 'GET, HEAD'): void {
    if (!in_array($_SERVER['REQUEST_METHOD'], explode(', ', $allowed), true)) {
        header("Allow: $allowed");
        stop(405);
    }
}

function index_type(string $accept, string $agent): ?string {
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
    $shell = $weights['text/x-shellscript'] ?? $any;
    if (max($html, $shell) == 0) return null;
    if ($html != $shell) return $html > $shell ? 'html' : 'shell';
    if (isset($weights['text/x-shellscript']) !== isset($weights['text/html'])) {
        return isset($weights['text/x-shellscript']) ? 'shell' : 'html';
    }
    return preg_match('~^(?:curl|wget(?:2)?|httpie)(?:/|\s|$)~i', $agent) ? 'shell' : 'html';
}

function public_name($name): bool {
    return is_string($name) && strlen($name) <= 160 && ($name === 'zwei.rb' || $name === 'latest.json'
        || preg_match('~^Zwei-' . VERSION_PATTERN . '-macos-(?:arm64|x86_64)\.(?:tar\.gz|dmg)(?:\.sha256)?$~D', $name));
}

function private_dir(string $name): ?string {
    global $config;
    $dir = $config['state'] . '/' . $name;
    if (!is_dir($dir) && !@mkdir($dir, 0700, true) && !is_dir($dir)) return null;
    $dir = realpath($dir);
    $root = realpath(($_SERVER['DOCUMENT_ROOT'] ?? '') ?: __DIR__);
    return $dir && $root && $dir !== $root && !str_starts_with($dir, "$root/") ? $dir : null;
}

function release_file(string $name): ?string {
    if (!public_name($name)) return null;
    foreach ([private_dir('releases'), __DIR__ . '/releases'] as $dir) {
        if ($dir && !is_link("$dir/$name") && is_file("$dir/$name")) return "$dir/$name";
    }
    return null;
}

function github_get(string $url, $write, bool $api = false, ?int &$status = null): bool {
    global $config;
    if (!function_exists('curl_init')) return false;
    $headers = $api ? ['Accept: application/vnd.github+json'] : [];
    if ($api && $config['token'] !== '') $headers[] = 'Authorization: Bearer ' . $config['token'];
    $ch = curl_init($url);
    curl_setopt_array($ch, [
        CURLOPT_USERAGENT => 'zwei-site', CURLOPT_HTTPHEADER => $headers,
        CURLOPT_FOLLOWLOCATION => !$api, CURLOPT_MAXREDIRS => 3,
        CURLOPT_CONNECTTIMEOUT => 5, CURLOPT_TIMEOUT => $api ? 15 : 120,
        CURLOPT_WRITEFUNCTION => $write, CURLOPT_FAILONERROR => true,
    ]);
    if (defined('CURLOPT_REDIR_PROTOCOLS_STR')) curl_setopt($ch, CURLOPT_REDIR_PROTOCOLS_STR, 'https');
    else curl_setopt($ch, CURLOPT_REDIR_PROTOCOLS, CURLPROTO_HTTPS);
    $ok = curl_exec($ch) === true;
    $status = curl_getinfo($ch, CURLINFO_HTTP_CODE);
    return $ok && $status === 200;
}

function github_json(string $url, bool $api = false, string $digest = '', ?int &$status = null): ?array {
    $body = '';
    $ok = github_get($url, static function ($ch, string $part) use (&$body): int {
        if (strlen($body) + strlen($part) > 2097152) return 0;
        $body .= $part;
        return strlen($part);
    }, $api, $status);
    if (!$ok || ($digest !== '' && $digest !== 'sha256:' . hash('sha256', $body))) return null;
    $data = json_decode($body, true);
    return is_array($data) ? $data : null;
}

function read_json(string $file): ?array {
    if (is_link($file) || !is_file($file)) return null;
    $body = file_get_contents($file, false, null, 0, 2097153);
    $data = $body !== false && strlen($body) <= 2097152 ? json_decode($body, true) : null;
    return is_array($data) ? $data : null;
}

function save_json(string $file, array $data): bool {
    $tmp = tempnam(dirname($file), '.json-');
    if ($tmp === false) return false;
    $json = json_encode($data, JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR);
    if (file_put_contents($tmp, $json) === strlen($json) && rename($tmp, $file)) return true;
    unlink($tmp);
    return false;
}

function public_release(?array $raw): ?array {
    global $config;
    $tag = $raw['tag_name'] ?? '';
    if (!is_string($tag) || strlen($tag) > 100 || !preg_match('~^v?' . VERSION_PATTERN . '$~D', $tag)
        || ($raw['draft'] ?? true) || ($raw['prerelease'] ?? true) || !is_array($raw['assets'] ?? null)) return null;
    $prefix = 'Zwei-' . ltrim($tag, 'v') . '-macos-';
    $assets = [];
    foreach ($raw['assets'] as $asset) {
        $name = $asset['name'] ?? null;
        if (!public_name($name) || (str_starts_with($name, 'Zwei-') && !str_starts_with($name, $prefix))) continue;
        $url = "https://github.com/{$config['repo']}/releases/download/$tag/$name";
        if (($asset['browser_download_url'] ?? null) !== $url) continue;
        $digest = $asset['digest'] ?? '';
        if ($digest !== '' && (!is_string($digest) || !preg_match('/^sha256:[a-f0-9]{64}$/D', $digest))) continue;
        $assets[$name] = ['name' => $name, 'browser_download_url' => $url, 'digest' => $digest];
    }
    return ['tag_name' => $tag, 'draft' => false, 'prerelease' => false, 'assets' => $assets];
}

function release(bool $fresh = false): ?array {
    global $config;
    static $seen = null;
    if (!$fresh && $seen !== null) return $seen ?: null;
    $cache = private_dir('cache');
    $file = $cache ? "$cache/public-release.json" : null;
    $stored = $file ? read_json($file) : null;
    $cached = public_release($stored);
    if (!$fresh && $stored && time() - filemtime($file) < $config['ttl']) {
        if ($cached) return $seen = $cached;
        if (($stored['unpublished'] ?? null) === $config['repo']) { $seen = []; return null; }
    }
    $repo = $config['repo'];
    $status = null;
    $raw = $repo ? github_json("https://api.github.com/repos/$repo/releases/latest", true, '', $status) : null;
    if ($raw === null) {
        if ($file && !$cached) save_json($file, ['unpublished' => $repo]);
        if ($file && $status !== 404) back_off($file);
        $seen = $fresh ? [] : ($cached ?? []);
        return $seen ?: null;
    }
    $seen = public_release($raw) ?? [];
    if ($file && $seen) save_json($file, $seen);
    return $seen ?: null;
}

/** Makes a failed GitHub request wait a minute before the next try, keeping what the cache holds. */
function back_off(string $file): void {
    global $config;
    if (is_file($file)) touch($file, time() - $config['ttl'] + 60);
}

function public_manifest(?array $data, ?string $tag = null): ?array {
    $version = $data['version'] ?? '';
    if (!is_string($version) || strlen($version) > 100 || !preg_match('~^' . VERSION_PATTERN . '$~D', $version)) return null;
    if ($tag !== null && ltrim($tag, 'v') !== $version) return null;
    $assets = [];
    foreach (['arm64', 'x86_64'] as $arch) {
        $asset = $data['assets'][$arch] ?? null;
        if ($asset === null) continue;
        $url = "download/Zwei-$version-macos-$arch.tar.gz";
        $sha = $asset['sha256'] ?? '';
        if (($asset['url'] ?? null) !== $url || !is_string($sha) || !preg_match('/^[a-f0-9]{64}$/iD', $sha)) return null;
        $assets[$arch] = ['url' => $url, 'sha256' => strtolower($sha)];
    }
    if (!$assets) return null;
    $out = ['version' => $version, 'notes' => is_string($data['notes'] ?? null) ? $data['notes'] : '', 'assets' => $assets];
    $commit = $data['commit'] ?? '';
    if (is_string($commit) && preg_match('/^[a-f0-9]{40}$/D', $commit)) $out['commit'] = $commit;
    return $out;
}

function remote_manifest(array $rel): ?array {
    $asset = $rel['assets']['latest.json'] ?? null;
    if (!$asset) return null;
    $feed = public_manifest(github_json($asset['browser_download_url'], false, $asset['digest']), $rel['tag_name']);
    foreach ($feed['assets'] ?? [] as $archive) {
        $releaseAsset = $rel['assets'][basename($archive['url'])] ?? null;
        if (!$releaseAsset || ($releaseAsset['digest'] !== '' && $releaseAsset['digest'] !== 'sha256:' . $archive['sha256'])) return null;
    }
    return $feed;
}

function manifest(): ?array {
    global $config;
    $local = release_file('latest.json');
    $saved = $local ? public_manifest(read_json($local)) : null;
    if ($saved && time() - filemtime($local) < $config['ttl']) return $saved;
    $rel = release();
    if (!$rel) return $saved;
    if (!isset($rel['assets']['latest.json'])) {
        $tag = $rel['tag_name'];
        return ['version' => ltrim($tag, 'v'), 'notes' => '',
            'source' => "https://github.com/{$config['repo']}/releases/tag/$tag"];
    }
    $cache = private_dir('cache');
    $file = $cache ? "$cache/feed-" . $rel['tag_name'] . '.json' : null;
    $cached = $file ? public_manifest(read_json($file), $rel['tag_name']) : null;
    if ($cached && time() - filemtime($file) < $config['ttl']) return $cached;
    $feed = remote_manifest($rel);
    if ($file && $feed) save_json($file, $feed);
    elseif ($cached) back_off($file);
    return $feed ?? $cached ?? $saved;
}

function mirror(array $rel): bool {
    $feed = remote_manifest($rel);
    if (!$feed) return false;
    $digests = [];
    foreach ($feed['assets'] as $asset) {
        $name = basename($asset['url']);
        if (!isset($rel['assets'][$name])) return false;
        $digests[$name] = $asset['sha256'];
    }
    $dir = private_dir('releases');
    if (!$dir) return false;
    $staged = [];
    try {
        foreach ($rel['assets'] as $name => $asset) {
            if ($name === 'latest.json') continue;
            $tmp = tempnam($dir, '.asset-');
            if ($tmp === false) return false;
            $staged[$name] = $tmp;
            $out = fopen($tmp, 'wb');
            if (!$out) return false;
            try {
                $ok = github_get($asset['browser_download_url'], static fn($ch, $part) => fwrite($out, $part));
            } finally {
                fclose($out);
            }
            if (!$ok) return false;
            $sha = hash_file('sha256', $tmp);
            if (isset($digests[$name]) && $digests[$name] !== $sha) return false;
            if ($asset['digest'] !== '' && $asset['digest'] !== "sha256:$sha") return false;
        }
        foreach ($staged as $name => $tmp) {
            if (!rename($tmp, "$dir/$name")) return false;
        }
        return save_json("$dir/latest.json", $feed);
    } finally {
        foreach ($staged as $tmp) if (is_file($tmp)) unlink($tmp);
    }
}
