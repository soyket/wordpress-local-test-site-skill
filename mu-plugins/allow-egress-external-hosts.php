<?php
/**
 * Plugin Name: Allow egress-proxy external hosts (local test site only)
 * Description: The local VM egress proxy answers DNS with 198.18.x.x addresses (198.18.0.0/15, benchmarking range). WordPress wp_http_validate_url() rejects that range, so wp_safe_remote_get() / download_url() fail with "A valid URL was not provided" and normal plugin installs from wordpress.org fail. This mu-plugin allows only hosts resolving into 198.18.0.0/15, via the http_request_host_is_external filter. Test-site only — do NOT copy to a remote host or production.
 */

add_filter(
	'http_request_host_is_external',
	function ( $external, $host, $url ) {
		if ( $external ) {
			return $external;
		}
		$ip = gethostbyname( $host );
		if ( $ip === $host ) {
			return $external;
		}
		$parts = array_map( 'intval', explode( '.', $ip ) );
		if ( 198 === $parts[0] && 18 <= $parts[1] && 19 >= $parts[1] ) {
			return true;
		}
		return $external;
	},
	10,
	3
);
