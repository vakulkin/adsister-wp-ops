<?php
/**
 * Plugin Name: adsister.com — Universal Environment Guard
 * Description: Strict no-op on production. On non-production (local/staging/development): traps wp_mail & PHPMailer with JSON logging, blocks WooCommerce webhooks, optionally blocks configured outbound HTTP hosts, sends X-Robots-Tag noindex, forces blog_public=0, renders an Admin Bar badge, optionally rewrites production links in browser, and fixes WoodMart OTF missing local upload URLs.
 * Version: 1.0.0
 * Author: adsister.com
 *
 * Optional wp-config.php constants:
 *   define( 'ADSISTER_ENV_PROD_DOMAINS', 'example.com,www.example.com' ); // string CSV or array
 *   define( 'ADSISTER_ENV_BLOCKED_HOSTS', 'stripe.com,mailerlite.com' );  // string CSV or array
 *   define( 'ADSISTER_ENV_MAIL_TRAP_LOG', '/path/to/mail-trap.log' );     // custom log path
 *   define( 'ADSISTER_ENV_REWRITE_PROD_LINKS', true );                    // default true when prod domains set
 *   define( 'ADSISTER_ENV_FIX_OTF_IMAGES', true );                        // default true
 *   define( 'ADSISTER_ENV_DEFAULT', 'production' );                       // fallback when undetected
 *
 * @package Adsister\MuPlugins
 */

if ( ! defined( 'ABSPATH' ) ) {
	exit;
}

if ( ! defined( 'ADSISTER_ENV_GUARD_LOADED' ) ) {
	define( 'ADSISTER_ENV_GUARD_LOADED', true );
}

if ( ! function_exists( 'adsister_env_guard_parse_list' ) ) {
	/**
	 * Parse a CSV string or array config value into a normalized lowercase string list.
	 *
	 * @param mixed $raw Raw constant value.
	 * @return array<int, string>
	 */
	function adsister_env_guard_parse_list( $raw ): array {
		if ( is_string( $raw ) ) {
			$items = explode( ',', $raw );
		} elseif ( is_array( $raw ) ) {
			$items = $raw;
		} else {
			return array();
		}

		$result = array();
		foreach ( $items as $item ) {
			if ( ! is_string( $item ) ) {
				continue;
			}
			$clean = strtolower( trim( $item ) );
			if ( '' !== $clean ) {
				$result[] = $clean;
			}
		}

		return array_values( array_unique( $result ) );
	}
}

if ( ! function_exists( 'adsister_env_guard_get_prod_domains' ) ) {
	/**
	 * Return configured production hostnames.
	 *
	 * @return array<int, string>
	 */
	function adsister_env_guard_get_prod_domains(): array {
		if ( ! defined( 'ADSISTER_ENV_PROD_DOMAINS' ) ) {
			return array();
		}

		return adsister_env_guard_parse_list( constant( 'ADSISTER_ENV_PROD_DOMAINS' ) );
	}
}

if ( ! function_exists( 'adsister_env_guard_get_blocked_hosts' ) ) {
	/**
	 * Return configured outbound HTTP host substrings to block on non-production.
	 *
	 * @return array<int, string>
	 */
	function adsister_env_guard_get_blocked_hosts(): array {
		if ( ! defined( 'ADSISTER_ENV_BLOCKED_HOSTS' ) ) {
			return array();
		}

		return adsister_env_guard_parse_list( constant( 'ADSISTER_ENV_BLOCKED_HOSTS' ) );
	}
}

if ( ! function_exists( 'adsister_env_guard_detect_env' ) ) {
	/**
	 * Detect current WordPress runtime environment safely.
	 *
	 * @return string
	 */
	function adsister_env_guard_detect_env(): string {
		if ( defined( 'WP_ENVIRONMENT_TYPE' ) ) {
			$env = strtolower( trim( (string) constant( 'WP_ENVIRONMENT_TYPE' ) ) );
			if ( '' !== $env ) {
				return $env;
			}
		}

		$env_var = getenv( 'WP_ENVIRONMENT_TYPE' );
		if ( is_string( $env_var ) ) {
			$env = strtolower( trim( $env_var ) );
			if ( '' !== $env ) {
				return $env;
			}
		}

		if ( function_exists( 'wp_get_environment_type' ) ) {
			$env = strtolower( trim( (string) wp_get_environment_type() ) );
			if ( '' !== $env ) {
				return $env;
			}
		}

		if ( defined( 'ADSISTER_ENV_DEFAULT' ) ) {
			$default = strtolower( trim( (string) constant( 'ADSISTER_ENV_DEFAULT' ) ) );
			if ( '' !== $default ) {
				return $default;
			}
		}

		return 'production';
	}
}

$adsister_env = adsister_env_guard_detect_env();

// Strict production no-op: register zero hooks and leave ADSISTER_ENV_GUARD_ACTIVE undefined.
if ( 'production' === $adsister_env ) {
	return;
}

if ( ! defined( 'ADSISTER_ENV_GUARD_ACTIVE' ) ) {
	define( 'ADSISTER_ENV_GUARD_ACTIVE', true );
}

if ( ! function_exists( 'adsister_env_guard_sanitize_log_value' ) ) {
	/**
	 * Normalize log values so single-line entries cannot be forged with CR/LF.
	 *
	 * @param mixed $value Arbitrary metadata value.
	 * @return mixed
	 */
	function adsister_env_guard_sanitize_log_value( $value ) {
		if ( is_string( $value ) ) {
			return str_replace( array( "\r", "\n" ), ' ', $value );
		}
		if ( is_array( $value ) ) {
			$out = array();
			foreach ( $value as $k => $v ) {
				$out[ $k ] = adsister_env_guard_sanitize_log_value( $v );
			}
			return $out;
		}
		return $value;
	}
}

if ( ! function_exists( 'adsister_env_guard_get_log_path' ) ) {
	/**
	 * Resolve mail-trap JSONL log path.
	 *
	 * @return string
	 */
	function adsister_env_guard_get_log_path(): string {
		if ( defined( 'ADSISTER_ENV_MAIL_TRAP_LOG' ) ) {
			$custom = trim( (string) constant( 'ADSISTER_ENV_MAIL_TRAP_LOG' ) );
			if ( '' !== $custom ) {
				return $custom;
			}
		}

		$seed = defined( 'ABSPATH' ) ? (string) ABSPATH : __FILE__;
		$hash = substr( hash( 'sha256', $seed ), 0, 12 );
		return rtrim( sys_get_temp_dir(), '/\\' ) . '/adsister-mail-trap-' . $hash . '.log';
	}
}

if ( ! function_exists( 'adsister_env_guard_log_mail' ) ) {
	/**
	 * Append a structured JSON entry to the mail-trap log.
	 *
	 * @param string               $source  Hook name.
	 * @param array<string, mixed> $context Metadata about the trapped message.
	 * @return void
	 */
	function adsister_env_guard_log_mail( string $source, array $context ): void {
		$payload = array(
			'timestamp' => gmdate( 'c' ),
			'env'       => adsister_env_guard_detect_env(),
			'source'    => $source,
			'context'   => adsister_env_guard_sanitize_log_value( $context ),
		);

		// phpcs:ignore WordPress.WP.AlternativeFunctions.json_encode_json_encode
		$encoded = function_exists( 'wp_json_encode' ) ? wp_json_encode( $payload ) : json_encode( $payload );
		if ( ! is_string( $encoded ) ) {
			return;
		}

		$log_path = adsister_env_guard_get_log_path();
		if ( is_link( $log_path ) ) {
			return;
		}
		if ( file_exists( $log_path ) ) {
			$size = @filesize( $log_path ); // phpcs:ignore WordPress.PHP.NoSilencedErrors.Discouraged
			if ( is_int( $size ) && $size >= 5242880 ) {
				$backup = $log_path . '.1';
				if ( ! is_link( $backup ) ) {
					@rename( $log_path, $backup ); // phpcs:ignore WordPress.WP.AlternativeFunctions.rename_rename, WordPress.PHP.NoSilencedErrors.Discouraged
				}
			}
		}
		// phpcs:ignore WordPress.WP.AlternativeFunctions.file_system_operations_file_put_contents, WordPress.PHP.NoSilencedErrors.Discouraged
		if ( false !== @file_put_contents( $log_path, $encoded . "\n", FILE_APPEND | LOCK_EX ) ) {
			@chmod( $log_path, 0600 ); // phpcs:ignore WordPress.WP.AlternativeFunctions.chmod_chmod, WordPress.PHP.NoSilencedErrors.Discouraged
		}
	}
}

if ( ! function_exists( 'adsister_env_guard_trap_wp_mail' ) ) {
	/**
	 * Short-circuit wp_mail() on non-production environments and log metadata.
	 *
	 * @param bool|null            $pre  Previous short-circuit value.
	 * @param array<string, mixed> $atts Mail attributes.
	 * @return bool
	 */
	function adsister_env_guard_trap_wp_mail( $pre, $atts ): bool {
		unset( $pre );
		$to      = is_array( $atts ) && isset( $atts['to'] ) ? $atts['to'] : '';
		$subject = is_array( $atts ) && isset( $atts['subject'] ) ? $atts['subject'] : '';
		adsister_env_guard_log_mail(
			'pre_wp_mail',
			array(
				'to'      => $to,
				'subject' => $subject,
			)
		);

		// Return true so callers consider mail handled without invoking PHPMailer/SMTP plugins.
		return true;
	}
}

if ( ! function_exists( 'adsister_env_guard_clear_phpmailer' ) ) {
	/**
	 * Defense-in-depth PHPMailer recipient/attachment/header clearing.
	 *
	 * @param object $phpmailer PHPMailer instance.
	 * @return void
	 */
	function adsister_env_guard_clear_phpmailer( $phpmailer ): void {
		if ( ! is_object( $phpmailer ) ) {
			return;
		}

		foreach ( array( 'clearAllRecipients', 'clearAttachments', 'clearReplyTos', 'clearCustomHeaders' ) as $method ) {
			if ( method_exists( $phpmailer, $method ) ) {
				$phpmailer->{$method}();
			}
		}

		// phpcs:ignore WordPress.NamingConventions.ValidVariableName.UsedPropertyNotSnakeCase
		$subject = isset( $phpmailer->Subject ) ? (string) $phpmailer->Subject : '';
		adsister_env_guard_log_mail(
			'phpmailer_init',
			array(
				'subject' => $subject,
			)
		);
	}
}

if ( ! function_exists( 'adsister_env_guard_reenforce_mail_trap' ) ) {
	/**
	 * Re-enforce mail traps after plugins_loaded to override SMTP plugins.
	 *
	 * @return void
	 */
	function adsister_env_guard_reenforce_mail_trap(): void {
		if ( function_exists( 'remove_all_filters' ) ) {
			remove_all_filters( 'pre_wp_mail' );
		}
		if ( function_exists( 'remove_action' ) ) {
			remove_action( 'phpmailer_init', 'adsister_env_guard_clear_phpmailer', PHP_INT_MAX );
		}
		add_filter( 'pre_wp_mail', 'adsister_env_guard_trap_wp_mail', PHP_INT_MAX, 2 );
		add_action( 'phpmailer_init', 'adsister_env_guard_clear_phpmailer', PHP_INT_MAX );
		if ( count( adsister_env_guard_get_blocked_hosts() ) > 0 ) {
			if ( function_exists( 'remove_filter' ) ) {
				remove_filter( 'pre_http_request', 'adsister_env_guard_block_http', PHP_INT_MAX );
			}
			add_filter( 'pre_http_request', 'adsister_env_guard_block_http', PHP_INT_MAX, 3 );
		}
	}
}

if ( ! function_exists( 'adsister_env_guard_redact_url' ) ) {
	/**
	 * Redact query strings and fragments from URLs before placing them in errors.
	 *
	 * @param string $url Raw URL.
	 * @return string
	 */
	function adsister_env_guard_redact_url( string $url ): string {
		// phpcs:ignore WordPress.WP.AlternativeFunctions.parse_url_parse_url
		$parts = function_exists( 'wp_parse_url' ) ? wp_parse_url( $url ) : parse_url( $url );
		if ( ! is_array( $parts ) || empty( $parts['host'] ) ) {
			return '[invalid-url]';
		}
		$scheme = isset( $parts['scheme'] ) ? $parts['scheme'] . '://' : '';
		$host   = (string) $parts['host'];
		$path   = isset( $parts['path'] ) ? (string) $parts['path'] : '';
		return $scheme . $host . $path;
	}
}

if ( ! function_exists( 'adsister_env_guard_is_host_blocked' ) ) {
	/**
	 * Return true when URL host is invalid/empty or matches any blocked substring.
	 *
	 * @param mixed $url Candidate URL.
	 * @return array{blocked: bool, host: string}
	 */
	function adsister_env_guard_is_host_blocked( $url ): array {
		if ( ! is_string( $url ) || '' === trim( $url ) ) {
			return array(
				'blocked' => true,
				'host'    => 'invalid',
			);
		}
		// phpcs:ignore WordPress.WP.AlternativeFunctions.parse_url_parse_url
		$host = function_exists( 'wp_parse_url' ) ? wp_parse_url( $url, PHP_URL_HOST ) : parse_url( $url, PHP_URL_HOST );
		if ( ! is_string( $host ) || '' === $host ) {
			return array(
				'blocked' => true,
				'host'    => 'invalid',
			);
		}
		$host_lower    = strtolower( $host );
		$blocked_hosts = adsister_env_guard_get_blocked_hosts();
		foreach ( $blocked_hosts as $pattern ) {
			if ( false !== strpos( $host_lower, $pattern ) ) {
				return array(
					'blocked' => true,
					'host'    => $host_lower,
				);
			}
		}
		return array(
			'blocked' => false,
			'host'    => $host_lower,
		);
	}
}

if ( ! function_exists( 'adsister_env_guard_block_http' ) ) {
	/**
	 * Block outbound HTTP requests matching ADSISTER_ENV_BLOCKED_HOSTS substrings.
	 *
	 * @param false|array<string, mixed>|WP_Error $pre         Preemptive response.
	 * @param array<string, mixed>                $parsed_args Request args.
	 * @param mixed                               $url         Target URL.
	 * @return mixed
	 */
	function adsister_env_guard_block_http( $pre, $parsed_args, $url = '' ) {
		unset( $parsed_args );
		if ( count( adsister_env_guard_get_blocked_hosts() ) === 0 ) {
			return $pre;
		}

		$check = adsister_env_guard_is_host_blocked( $url );
		if ( $check['blocked'] ) {
			$safe_url = is_string( $url ) ? adsister_env_guard_redact_url( $url ) : '[invalid-url]';
			return new WP_Error(
				'adsister_env_blocked',
				sprintf( 'Blocked external HTTP request on non-production host (%s): %s', $check['host'], $safe_url )
			);
		}

		return $pre;
	}
}

if ( ! function_exists( 'adsister_env_guard_block_redirect' ) ) {
	/**
	 * Block HTTP redirects targeting ADSISTER_ENV_BLOCKED_HOSTS via Requests hook.
	 *
	 * @param string $location Redirect destination URL.
	 * @return void
	 * @throws \RuntimeException When destination host is blocked or invalid.
	 */
	function adsister_env_guard_block_redirect( &$location ): void {
		if ( count( adsister_env_guard_get_blocked_hosts() ) === 0 ) {
			return;
		}
		$check = adsister_env_guard_is_host_blocked( $location );
		if ( $check['blocked'] ) {
			$safe_url = is_string( $location ) ? adsister_env_guard_redact_url( $location ) : '[invalid-url]';
			throw new \RuntimeException(
				sprintf( 'Blocked HTTP redirect on non-production host (%s): %s', $check['host'], $safe_url )
			);
		}
	}
}

if ( ! function_exists( 'adsister_env_guard_wp_headers' ) ) {
	/**
	 * Add X-Robots-Tag header to WordPress header map.
	 *
	 * @param array<string, string> $headers Existing headers.
	 * @return array<string, string>
	 */
	function adsister_env_guard_wp_headers( array $headers ): array {
		$headers['X-Robots-Tag'] = 'noindex, nofollow, noarchive';
		return $headers;
	}
}

if ( ! function_exists( 'adsister_env_guard_send_headers' ) ) {
	/**
	 * Emit X-Robots-Tag header on HTTP requests.
	 *
	 * @return void
	 */
	function adsister_env_guard_send_headers(): void {
		if ( 'cli' !== PHP_SAPI && ! headers_sent() ) {
			header( 'X-Robots-Tag: noindex, nofollow, noarchive', true );
		}
	}
}

if ( ! function_exists( 'adsister_env_guard_admin_bar_node' ) ) {
	/**
	 * Add an environment badge node to the WordPress Admin Bar.
	 *
	 * @param object $wp_admin_bar WP_Admin_Bar instance.
	 * @return void
	 */
	function adsister_env_guard_admin_bar_node( $wp_admin_bar ): void {
		if ( ! is_object( $wp_admin_bar ) || ! method_exists( $wp_admin_bar, 'add_node' ) ) {
			return;
		}
		if ( function_exists( 'is_user_logged_in' ) && ! is_user_logged_in() ) {
			return;
		}
		if ( function_exists( 'is_admin_bar_showing' ) && ! is_admin_bar_showing() ) {
			return;
		}

		$env = strtoupper( adsister_env_guard_detect_env() );
		$wp_admin_bar->add_node(
			array(
				'id'    => 'adsister-env-badge',
				'title' => function_exists( 'esc_html' ) ? esc_html( $env . ' (ISOLATED)' ) : $env . ' (ISOLATED)',
				'href'  => false,
				'meta'  => array(
					'title' => sprintf( 'Environment: %s (mail & webhooks blocked)', $env ),
				),
			)
		);
	}
}

if ( ! function_exists( 'adsister_env_guard_render_badge_css' ) ) {
	/**
	 * Style the Admin Bar environment badge.
	 *
	 * @return void
	 */
	function adsister_env_guard_render_badge_css(): void {
		if ( function_exists( 'is_admin_bar_showing' ) && ! is_admin_bar_showing() ) {
			return;
		}

		$env    = adsister_env_guard_detect_env();
		$colors = array(
			'local'       => '#0f766e',
			'staging'     => '#b91c1c',
			'development' => '#7c3aed',
		);
		$color  = $colors[ $env ] ?? '#7c3aed';
		$escaped_color = function_exists( 'esc_attr' ) ? esc_attr( $color ) : htmlspecialchars( $color, ENT_QUOTES, 'UTF-8' );
		echo "<style>#wpadminbar{border-top:3px solid {$escaped_color}!important;}#wpadminbar #wp-admin-bar-adsister-env-badge>.ab-item,#wpadminbar #wp-admin-bar-adsister-env-badge>.ab-item:hover{background:{$escaped_color}!important;color:#fff!important;font-weight:700!important;letter-spacing:.04em!important;padding:0 10px!important;}</style>\n"; // phpcs:ignore WordPress.Security.EscapeOutput.OutputNotEscaped
	}
}

if ( ! function_exists( 'adsister_env_guard_render_link_guard_js' ) ) {
	/**
	 * Render browser title prefix and production-domain link rewriter on non-prod.
	 *
	 * @return void
	 */
	function adsister_env_guard_render_link_guard_js(): void {
		if ( 'cli' === PHP_SAPI ) {
			return;
		}
		if ( function_exists( 'wp_doing_ajax' ) && wp_doing_ajax() ) {
			return;
		}
		if ( defined( 'REST_REQUEST' ) && REST_REQUEST ) {
			return;
		}

		$prod_domains = adsister_env_guard_get_prod_domains();
		if ( count( $prod_domains ) === 0 ) {
			return;
		}

		$env       = strtoupper( adsister_env_guard_detect_env() );
		$prefix    = '[' . $env . '] ';
		$json_opts = JSON_HEX_TAG | JSON_HEX_AMP | JSON_HEX_APOS | JSON_HEX_QUOT;
		$json_pf   = function_exists( 'wp_json_encode' ) ? wp_json_encode( $prefix, $json_opts ) : json_encode( $prefix, $json_opts );
		$json_dm   = function_exists( 'wp_json_encode' ) ? wp_json_encode( $prod_domains, $json_opts ) : json_encode( $prod_domains, $json_opts );
		?>
<script>
(function(){
	var prefix = <?php echo $json_pf; // phpcs:ignore WordPress.Security.EscapeOutput.OutputNotEscaped ?>;
	var prodHosts = <?php echo $json_dm; // phpcs:ignore WordPress.Security.EscapeOutput.OutputNotEscaped ?>;
	if (document.title && document.title.indexOf(prefix) !== 0) {
		document.title = prefix + document.title;
	}
	var origin = window.location.origin;
	function rewriteHref(href) {
		if (!href || !/^https?:\/\//i.test(href)) {
			return null;
		}
		try {
			var u = new URL(href);
			if (prodHosts.indexOf(u.hostname.toLowerCase()) === -1) {
				return null;
			}
			if (u.pathname.indexOf('/wp-content/uploads/') === 0) {
				return null;
			}
			return origin + u.pathname + u.search + u.hash;
		} catch (e) {
			return null;
		}
	}
	function scanLinks(root) {
		if (!root || !root.querySelectorAll) {
			return;
		}
		var links = root.querySelectorAll('a[href]');
		for (var i = 0; i < links.length; i++) {
			var next = rewriteHref(links[i].getAttribute('href'));
			if (next) {
				links[i].setAttribute('href', next);
			}
		}
	}
	function init() {
		scanLinks(document);
		if (document.body && typeof MutationObserver !== 'undefined') {
			var obs = new MutationObserver(function(mutations) {
				for (var i = 0; i < mutations.length; i++) {
					var added = mutations[i].addedNodes;
					for (var j = 0; j < added.length; j++) {
						if (added[j].nodeType === 1) {
							if (added[j].matches && added[j].matches('a[href]')) {
								var single = rewriteHref(added[j].getAttribute('href'));
								if (single) {
									added[j].setAttribute('href', single);
								}
							}
							scanLinks(added[j]);
						}
					}
				}
			});
			obs.observe(document.body, { childList: true, subtree: true });
		}
	}
	document.addEventListener('click', function(ev) {
		var a = ev.target && ev.target.closest ? ev.target.closest('a[href]') : null;
		if (!a) {
			return;
		}
		var next = rewriteHref(a.getAttribute('href'));
		if (next) {
			a.setAttribute('href', next);
		}
	}, true);
	if (document.readyState === 'loading') {
		document.addEventListener('DOMContentLoaded', init);
	} else {
		init();
	}
})();
</script>
		<?php
	}
}

if ( ! function_exists( 'adsister_env_guard_fix_otf_missing_image' ) ) {
	/**
	 * Restore full attachment URL when WoodMart OTF downsizer returns a directory URL on missing local uploads.
	 *
	 * @param array<int, mixed>|false $out  Downsized image data or false.
	 * @param int|string              $id   Attachment ID.
	 * @param string|array<int, int>  $size Requested size.
	 * @return array<int, mixed>|false
	 */
	function adsister_env_guard_fix_otf_missing_image( $out, $id, $size ) {
		unset( $size );
		if ( ! is_array( $out ) || empty( $out[0] ) || ! is_string( $out[0] ) || ! function_exists( 'wp_get_attachment_url' ) ) {
			return $out;
		}

		$att_url = wp_get_attachment_url( (int) $id );
		if ( is_string( $att_url ) && '' !== $att_url && rtrim( $out[0], '/' ) === rtrim( dirname( $att_url ), '/' ) ) {
			$out[0] = $att_url;
		}

		return $out;
	}
}

// Register mail & webhook traps.
add_filter( 'pre_wp_mail', 'adsister_env_guard_trap_wp_mail', PHP_INT_MAX, 2 );
add_action( 'phpmailer_init', 'adsister_env_guard_clear_phpmailer', PHP_INT_MAX );
add_action( 'plugins_loaded', 'adsister_env_guard_reenforce_mail_trap', PHP_INT_MAX );
add_filter( 'woocommerce_webhook_should_deliver', '__return_false', PHP_INT_MAX );
add_filter( 'woocommerce_webhook_deliver_async', '__return_false', PHP_INT_MAX );

// Optional outbound HTTP block-list (including redirects).
if ( count( adsister_env_guard_get_blocked_hosts() ) > 0 ) {
	add_filter( 'pre_http_request', 'adsister_env_guard_block_http', PHP_INT_MAX, 3 );
	add_action( 'requests-requests.before_redirect', 'adsister_env_guard_block_redirect', PHP_INT_MAX, 1 );
}

// Search-engine isolation.
add_filter( 'wp_headers', 'adsister_env_guard_wp_headers', PHP_INT_MAX );
add_action( 'send_headers', 'adsister_env_guard_send_headers', PHP_INT_MAX );
add_action( 'login_init', 'adsister_env_guard_send_headers', PHP_INT_MAX );
add_action( 'admin_init', 'adsister_env_guard_send_headers', PHP_INT_MAX );
add_action( 'rest_api_init', 'adsister_env_guard_send_headers', PHP_INT_MAX );
add_filter( 'pre_option_blog_public', '__return_zero', PHP_INT_MAX );

// Admin Bar indicator.
add_action( 'admin_bar_menu', 'adsister_env_guard_admin_bar_node', 100 );
add_action( 'admin_head', 'adsister_env_guard_render_badge_css', 100 );
add_action( 'wp_head', 'adsister_env_guard_render_badge_css', 100 );

// Optional browser prod-link rewriter (enabled when ADSISTER_ENV_PROD_DOMAINS is configured).
$adsister_rewrite_links = ! defined( 'ADSISTER_ENV_REWRITE_PROD_LINKS' ) || (bool) constant( 'ADSISTER_ENV_REWRITE_PROD_LINKS' );
if ( $adsister_rewrite_links && count( adsister_env_guard_get_prod_domains() ) > 0 ) {
	add_action( 'wp_footer', 'adsister_env_guard_render_link_guard_js', 999 );
	add_action( 'admin_footer', 'adsister_env_guard_render_link_guard_js', 999 );
}

// Optional WoodMart OTF missing-image fix (enabled by default).
$adsister_fix_otf = ! defined( 'ADSISTER_ENV_FIX_OTF_IMAGES' ) || (bool) constant( 'ADSISTER_ENV_FIX_OTF_IMAGES' );
if ( $adsister_fix_otf ) {
	add_filter( 'image_downsize', 'adsister_env_guard_fix_otf_missing_image', 11, 3 );
}
