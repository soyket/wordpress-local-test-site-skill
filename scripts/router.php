<?php
$uri = urldecode(parse_url($_SERVER['REQUEST_URI'], PHP_URL_PATH));
$prefix = '';
$docroot = __DIR__ . '/site';

if ($uri === '/original' || strpos($uri, '/original/') === 0) {
    $prefix = '/original';
    $docroot = __DIR__ . '/site-original';
}

$path = $prefix === '' ? $uri : substr($uri, strlen($prefix));
if ($path === '' || $path === false) {
    $path = '/';
}
$file = $docroot . $path;
$target = $docroot . '/index.php';
$_SERVER['SCRIPT_NAME'] = $prefix . '/index.php';

if ($path !== '/' && file_exists($file)) {
    if (is_dir($file) && file_exists($file . '/index.php')) {
        $target = $file . '/index.php';
        $_SERVER['SCRIPT_NAME'] = $prefix . rtrim($path, '/') . '/index.php';
    } elseif (is_file($file)) {
        if (substr($file, -4) !== '.php') {
            $ext = strtolower(pathinfo($file, PATHINFO_EXTENSION));
            $mimes = array(
                'css' => 'text/css; charset=UTF-8',
                'js' => 'application/javascript; charset=UTF-8',
                'mjs' => 'application/javascript; charset=UTF-8',
                'json' => 'application/json; charset=UTF-8',
                'svg' => 'image/svg+xml',
                'png' => 'image/png',
                'jpg' => 'image/jpeg',
                'jpeg' => 'image/jpeg',
                'gif' => 'image/gif',
                'webp' => 'image/webp',
                'ico' => 'image/x-icon',
                'woff' => 'font/woff',
                'woff2' => 'font/woff2',
                'ttf' => 'font/ttf',
                'eot' => 'application/vnd.ms-fontobject',
                'txt' => 'text/plain; charset=UTF-8',
                'html' => 'text/html; charset=UTF-8',
                'xml' => 'application/xml; charset=UTF-8',
            );
            $mime = isset($mimes[$ext]) ? $mimes[$ext] : mime_content_type($file);
            if ($mime) {
                header('Content-Type: ' . $mime);
            }
            header('Content-Length: ' . filesize($file));
            readfile($file);
            return true;
        }
        $target = $file;
        $_SERVER['SCRIPT_NAME'] = $prefix . $path;
    }
}

$_SERVER['SCRIPT_FILENAME'] = $target;
chdir(dirname($target));
require $target;
