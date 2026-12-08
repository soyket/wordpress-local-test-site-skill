<?php
$asset_cache_bust = function ($src) {
    $path = wp_parse_url($src, PHP_URL_PATH);
    $home_path = trim((string) wp_parse_url(home_url('/'), PHP_URL_PATH), '/');
    $relative = ltrim((string) $path, '/');
    if ($home_path !== '' && strpos($relative, $home_path . '/') === 0) {
        $relative = substr($relative, strlen($home_path) + 1);
    }
    $file = $relative !== '' ? ABSPATH . $relative : '';
    $cb = ($file && file_exists($file)) ? (string) filemtime($file) : '1';
    return add_query_arg('cb', $cb, $src);
};
add_filter('script_loader_src', $asset_cache_bust);
add_filter('style_loader_src', $asset_cache_bust);
