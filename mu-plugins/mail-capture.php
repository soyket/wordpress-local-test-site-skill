<?php
/**
 * Test-site mail capture: records outgoing mail to a log file instead of
 * delivering it, so email features can be tested safely.
 */
add_filter('pre_wp_mail', function ($pre, $atts) {
    $log = dirname(ABSPATH) . '/logs/mail-capture.jsonl';
    $record = [
        'time' => gmdate('c'),
        'to' => $atts['to'] ?? null,
        'subject' => $atts['subject'] ?? null,
        'message' => $atts['message'] ?? null,
        'headers' => $atts['headers'] ?? null,
    ];
    @file_put_contents($log, wp_json_encode($record) . "\n", FILE_APPEND);
    return true;
}, 10, 2);
