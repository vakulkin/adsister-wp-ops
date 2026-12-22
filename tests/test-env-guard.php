<?php
/**
 * Standalone unit test suite for mu-plugins/00-adsister-env-guard.php.
 * Runs each environment in an isolated PHP subprocess to verify constants and hooks cleanly.
 */

declare(strict_types=1);

$guard_file = realpath( __DIR__ . '/../mu-plugins/00-adsister-env-guard.php' );
if ( false === $guard_file ) {
	fwrite( STDERR, "FAIL: Could not locate mu-plugins/00-adsister-env-guard.php\n" );
	exit( 1 );
}

$assertions = 0;

function assert_true( bool $cond, string $label ): void {
	global $assertions;
	$assertions++;
	if ( ! $cond ) {
		fwrite( STDERR, "FAIL: {$label}\n" );
		exit( 1 );
	}
}

function assert_same( $expected, $actual, string $label ): void {
	global $assertions;
	$assertions++;
	if ( $expected !== $actual ) {
		fwrite( STDERR, "FAIL: {$label} (expected " . var_export( $expected, true ) . ', got ' . var_export( $actual, true ) . ")\n" );
		exit( 1 );
	}
}

function run_in_subprocess( string $code ): array {
	$tmp = tempnam( sys_get_temp_dir(), 'adsister_guard_test_' );
	file_put_contents( $tmp, "<?php\n" . $code );
	$cmd    = escapeshellarg( PHP_BINARY ) . ' ' . escapeshellarg( $tmp ) . ' 2>&1';
	$output = array();
	$status = 0;
	exec( $cmd, $output, $status );
	unlink( $tmp );
	return array(
		'status' => $status,
		'output' => implode( "\n", $output ),
	);
}

$bootstrap = <<<'PHP'
define( 'ABSPATH', __DIR__ . '/' );
define( 'WP_CONTENT_DIR', sys_get_temp_dir() . '/adsister_guard_wp_content_' . getmypid() );
$GLOBALS['__hooks'] = array();
$GLOBALS['__removed'] = array();
function wp_get_environment_type() { return $GLOBALS['__env']; }
function add_filter( $tag, $cb, $prio = 10, $args = 1 ) {
	$GLOBALS['__hooks'][] = array( 'type' => 'filter', 'tag' => $tag, 'cb' => $cb, 'prio' => $prio, 'args' => $args );
}
function add_action( $tag, $cb, $prio = 10, $args = 1 ) {
	$GLOBALS['__hooks'][] = array( 'type' => 'action', 'tag' => $tag, 'cb' => $cb, 'prio' => $prio, 'args' => $args );
}
function remove_all_filters( $tag ) {
	$GLOBALS['__removed'][] = $tag;
}
function __return_false() { return false; }
function __return_zero() { return 0; }
function wp_json_encode( $v ) { return json_encode( $v ); }
function wp_parse_url( $url, $component = -1 ) { return parse_url( $url, $component ); }
function wp_unslash( $v ) { return $v; }
function esc_html( $v ) { return htmlspecialchars( (string) $v, ENT_QUOTES, 'UTF-8' ); }
function esc_attr( $v ) { return htmlspecialchars( (string) $v, ENT_QUOTES, 'UTF-8' ); }
function is_user_logged_in() { return true; }
function is_admin_bar_showing() { return true; }
function wp_doing_ajax() { return false; }
function wp_get_attachment_url( $id ) {
	return $id === 42 ? 'https://example.com/wp-content/uploads/2026/01/sample.jpg' : '';
}
class WP_Error {
	public $code;
	public $message;
	public function __construct( $code, $message ) { $this->code = $code; $this->message = $message; }
}
PHP;

// 1. Production mode: strict no-op
$prod_code = $bootstrap . "\n"
	. "\$GLOBALS['__env'] = 'production';\n"
	. "require " . var_export( $guard_file, true ) . ";\n"
	. "echo json_encode([\n"
	. "  'loaded' => defined('ADSISTER_ENV_GUARD_LOADED') && ADSISTER_ENV_GUARD_LOADED,\n"
	. "  'active' => defined('ADSISTER_ENV_GUARD_ACTIVE'),\n"
	. "  'hooks'  => count(\$GLOBALS['__hooks']),\n"
	. "]);\n";
$res = run_in_subprocess( $prod_code );
assert_same( 0, $res['status'], 'production subprocess exited 0: ' . $res['output'] );
$data = json_decode( $res['output'], true );
assert_same( true, $data['loaded'], 'production defines ADSISTER_ENV_GUARD_LOADED' );
assert_same( false, $data['active'], 'production does NOT define ADSISTER_ENV_GUARD_ACTIVE' );
assert_same( 0, $data['hooks'], 'production registers 0 hooks' );

// 2. Staging mode: mail trap, PHPMailer clear, webhook block, HTTP block, headers, OTF fix, admin bar, JS guard
$log_file = tempnam( sys_get_temp_dir(), 'adsister_mail_log_' );
unlink( $log_file );
$staging_code = $bootstrap . "\n"
	. "\$GLOBALS['__env'] = 'staging';\n"
	. "define('ADSISTER_ENV_PROD_DOMAINS', 'example.com, www.example.com');\n"
	. "define('ADSISTER_ENV_BLOCKED_HOSTS', 'payments.example.net, crm.example.org');\n"
	. "define('ADSISTER_ENV_MAIL_TRAP_LOG', " . var_export( $log_file, true ) . ");\n"
	. "require " . var_export( $guard_file, true ) . ";\n"
	. "\$mail_res = adsister_env_guard_trap_wp_mail(null, ['to' => \"a@b.test\\r\\nBcc:evil\", 'subject' => \"Hi\\nWorld\"]);\n"
	. "\$mailer = new class {\n"
	. "  public \$Subject = \"Order\\r\\n#1\";\n"
	. "  public \$cleared = [];\n"
	. "  public function clearAllRecipients() { \$this->cleared[] = 'recipients'; }\n"
	. "  public function clearAttachments() { \$this->cleared[] = 'attachments'; }\n"
	. "  public function clearReplyTos() { \$this->cleared[] = 'replytos'; }\n"
	. "  public function clearCustomHeaders() { \$this->cleared[] = 'headers'; }\n"
	. "};\n"
	. "adsister_env_guard_clear_phpmailer(\$mailer);\n"
	. "\$blocked = adsister_env_guard_block_http(false, [], 'https://api.payments.example.net/v1/charge');\n"
	. "\$allowed = adsister_env_guard_block_http(false, [], 'https://downloads.wordpress.org/plugin.zip');\n"
	. "\$headers = adsister_env_guard_wp_headers([]);\n"
	. "\$otf_fixed = adsister_env_guard_fix_otf_missing_image(['https://example.com/wp-content/uploads/2026/01/', 300, 300, false], 42, 'thumbnail');\n"
	. "\$otf_kept = adsister_env_guard_fix_otf_missing_image(['https://example.com/wp-content/uploads/2026/01/sample-300x300.jpg', 300, 300, true], 42, 'thumbnail');\n"
	. "\$bar = new class { public \$nodes = []; public function add_node(\$n) { \$this->nodes[] = \$n; } };\n"
	. "adsister_env_guard_admin_bar_node(\$bar);\n"
	. "\$hook_tags = array_values(array_unique(array_column(\$GLOBALS['__hooks'], 'tag')));\n"
	. "echo json_encode([\n"
	. "  'loaded' => ADSISTER_ENV_GUARD_LOADED,\n"
	. "  'active' => ADSISTER_ENV_GUARD_ACTIVE,\n"
	. "  'mail_res' => \$mail_res,\n"
	. "  'mailer_cleared' => \$mailer->cleared,\n"
	. "  'blocked_is_error' => \$blocked instanceof WP_Error,\n"
	. "  'allowed_is_false' => \$allowed === false,\n"
	. "  'x_robots' => \$headers['X-Robots-Tag'] ?? '',\n"
	. "  'otf_fixed' => \$otf_fixed[0],\n"
	. "  'otf_kept' => \$otf_kept[0],\n"
	. "  'bar_id' => \$bar->nodes[0]['id'] ?? '',\n"
	. "  'bar_title' => \$bar->nodes[0]['title'] ?? '',\n"
	. "  'hook_tags' => \$hook_tags,\n"
	. "]);\n";
$res = run_in_subprocess( $staging_code );
assert_same( 0, $res['status'], 'staging subprocess exited 0: ' . $res['output'] );
$data = json_decode( $res['output'], true );
assert_same( true, $data['loaded'], 'staging loaded constant' );
assert_same( true, $data['active'], 'staging active constant' );
assert_same( true, $data['mail_res'], 'pre_wp_mail short-circuits true' );
assert_same( array( 'recipients', 'attachments', 'replytos', 'headers' ), $data['mailer_cleared'], 'phpmailer clears all fields' );
assert_same( true, $data['blocked_is_error'], 'blocked host returns WP_Error' );
assert_same( true, $data['allowed_is_false'], 'unblocked host passes through' );
assert_same( 'noindex, nofollow, noarchive', $data['x_robots'], 'X-Robots-Tag header added' );
assert_same( 'https://example.com/wp-content/uploads/2026/01/sample.jpg', $data['otf_fixed'], 'WoodMart OTF dir URL restored' );
assert_same( 'https://example.com/wp-content/uploads/2026/01/sample-300x300.jpg', $data['otf_kept'], 'Valid resized URL untouched' );
assert_same( 'adsister-env-badge', $data['bar_id'], 'Admin bar node id' );
assert_true( strpos( $data['bar_title'], 'STAGING' ) !== false, 'Admin bar title includes STAGING' );
assert_true( in_array( 'pre_http_request', $data['hook_tags'], true ), 'pre_http_request hook registered' );
assert_true( in_array( 'woocommerce_webhook_should_deliver', $data['hook_tags'], true ), 'WC webhook hook registered' );
assert_true( in_array( 'wp_footer', $data['hook_tags'], true ), 'JS link guard registered when prod domains set' );

// Verify mail-trap JSONL log integrity & CR/LF sanitization
assert_true( file_exists( $log_file ), 'mail-trap log file created' );
$lines = array_values( array_filter( array_map( 'trim', file( $log_file ) ) ) );
assert_same( 2, count( $lines ), 'mail-trap log has 2 lines (no injected newlines)' );
$entry1 = json_decode( $lines[0], true );
assert_same( 'pre_wp_mail', $entry1['source'], 'first log entry source' );
assert_true( strpos( $entry1['context']['to'], "\n" ) === false && strpos( $entry1['context']['to'], "\r" ) === false, 'CR/LF sanitized from to field' );
$perms = substr( sprintf( '%o', fileperms( $log_file ) ), -4 );
assert_same( '0600', $perms, 'mail-trap log file chmod 0600' );
unlink( $log_file );

// 2b. Verify default log path is outside WP_CONTENT_DIR, symlink refused, redirect/HTTP hardening, JS escaping
$hardening_code = $bootstrap . "\n"
	. "define('WP_ENVIRONMENT_TYPE', 'stage');\n"
	. "\$GLOBALS['__env'] = 'production';\n"
	. "\$_SERVER['HTTP_HOST'] = 'example.com';\n"
	. "define('ADSISTER_ENV_PROD_DOMAINS', 'example.com');\n"
	. "define('ADSISTER_ENV_BLOCKED_HOSTS', 'payments.example.net');\n"
	. "require " . var_export( $guard_file, true ) . ";\n"
	. "\$default_log = adsister_env_guard_get_log_path();\n"
	. "\$err_q = adsister_env_guard_block_http(false, [], 'https://api.payments.example.net/v1/pay?token=SUPERSECRET');\n"
	. "\$err_empty = adsister_env_guard_block_http(false, [], 'not-a-url');\n"
	. "\$redir_threw = false;\n"
	. "try { \$loc = 'https://api.payments.example.net/hook?k=1'; adsister_env_guard_block_redirect(\$loc); } catch (\\RuntimeException \$e) { \$redir_threw = true; }\n"
	. "\$redir_rel_ok = true;\n"
	. "try { \$rel = '/checkout/?step=2'; adsister_env_guard_block_redirect(\$rel); } catch (\\RuntimeException \$e) { \$redir_rel_ok = false; }\n"
	. "\$redir_proto_threw = false;\n"
	. "try { \$pl = '//api.payments.example.net/hook'; adsister_env_guard_block_redirect(\$pl); } catch (\\RuntimeException \$e) { \$redir_proto_threw = true; }\n"
	. "\$redir_single_slash_threw = false;\n"
	. "try { \$sl = 'https:/api.payments.example.net/hook'; adsister_env_guard_block_redirect(\$sl); } catch (\\RuntimeException \$e) { \$redir_single_slash_threw = true; }\n"
	. "\$redir_noslash_threw = false;\n"
	. "try { \$ns = 'https:api.payments.example.net'; adsister_env_guard_block_redirect(\$ns); } catch (\\RuntimeException \$e) { \$redir_noslash_threw = true; }\n"
	. "\$redir_backslash_threw = false;\n"
	. "try { \$bs = '/\\\\api.payments.example.net/hook'; adsister_env_guard_block_redirect(\$bs); } catch (\\RuntimeException \$e) { \$redir_backslash_threw = true; }\n"
	. "\$http_backslash_blocked = adsister_env_guard_block_http(false, [], 'http://allowed.example.com\\\\@api.payments.example.net/pay') instanceof WP_Error;\n"
	. "\$js_fpm_ok = adsister_env_guard_should_render_link_guard_js('fpm-fcgi');\n"
	. "\$js_cli_no = adsister_env_guard_should_render_link_guard_js('cli');\n"
	. "define('REST_REQUEST', true);\n"
	. "\$js_rest_no = adsister_env_guard_should_render_link_guard_js('fpm-fcgi');\n"
	. "ob_start(); adsister_env_guard_render_link_guard_js(); \$js_rest = ob_get_clean();\n"
	. "\$http_prios = [];\n"
	. "foreach (\$GLOBALS['__hooks'] as \$h) { if (\$h['tag'] === 'pre_http_request') { \$http_prios[] = \$h['prio']; } }\n"
	. "echo json_encode([\n"
	. "  'active' => defined('ADSISTER_ENV_GUARD_ACTIVE') && ADSISTER_ENV_GUARD_ACTIVE,\n"
	. "  'log_outside_content' => strpos(\$default_log, WP_CONTENT_DIR) === false,\n"
	. "  'q_redacted' => \$err_q instanceof WP_Error && strpos(\$err_q->message, 'SUPERSECRET') === false,\n"
	. "  'empty_blocked' => \$err_empty instanceof WP_Error,\n"
	. "  'redir_threw' => \$redir_threw,\n"
	. "  'redir_rel_ok' => \$redir_rel_ok,\n"
	. "  'redir_proto_threw' => \$redir_proto_threw,\n"
	. "  'redir_single_slash_threw' => \$redir_single_slash_threw,\n"
	. "  'redir_noslash_threw' => \$redir_noslash_threw,\n"
	. "  'redir_backslash_threw' => \$redir_backslash_threw,\n"
	. "  'http_backslash_blocked' => \$http_backslash_blocked,\n"
	. "  'http_prio_max' => in_array(PHP_INT_MAX, \$http_prios, true),\n"
	. "  'js_fpm_ok' => \$js_fpm_ok,\n"
	. "  'js_cli_no' => \$js_cli_no,\n"
	. "  'js_rest_no' => \$js_rest_no,\n"
	. "  'js_rest_suppressed' => \$js_rest === '',\n"
	. "]);\n";
$res = run_in_subprocess( $hardening_code );
assert_same( 0, $res['status'], 'hardening subprocess exited 0: ' . $res['output'] );
$data = json_decode( $res['output'], true );
assert_same( true, $data['active'], 'typo WP_ENVIRONMENT_TYPE=stage stays active (fail-safe)' );
assert_same( true, $data['log_outside_content'], 'default mail-trap log outside WP_CONTENT_DIR' );
assert_same( true, $data['q_redacted'], 'query secret redacted from WP_Error' );
assert_same( true, $data['empty_blocked'], 'invalid/empty host fails closed' );
assert_same( true, $data['redir_threw'], 'blocked redirect throws RuntimeException' );
assert_same( true, $data['redir_rel_ok'], 'relative redirect allowed on staging' );
assert_same( true, $data['redir_proto_threw'], 'protocol-relative blocked redirect throws RuntimeException' );
assert_same( true, $data['redir_single_slash_threw'], 'single-slash scheme redirect blocked' );
assert_same( true, $data['redir_noslash_threw'], 'no-slash scheme redirect blocked' );
assert_same( true, $data['redir_backslash_threw'], 'backslash redirect blocked' );
assert_same( true, $data['http_backslash_blocked'], 'backslash authority HTTP request blocked' );
assert_same( true, $data['http_prio_max'], 'pre_http_request registered at PHP_INT_MAX' );
assert_same( true, $data['js_fpm_ok'], 'link guard JS allowed under fpm-fcgi before REST_REQUEST' );
assert_same( false, $data['js_cli_no'], 'link guard JS suppressed in CLI SAPI' );
assert_same( false, $data['js_rest_no'], 'link guard JS suppressed under fpm-fcgi when REST_REQUEST=true' );
assert_same( true, $data['js_rest_suppressed'], 'render_link_guard_js outputs empty string on REST_REQUEST' );
$guard_src = file_get_contents( $guard_file );
assert_true( strpos( $guard_src, 'JSON_HEX_TAG | JSON_HEX_AMP | JSON_HEX_APOS | JSON_HEX_QUOT' ) !== false, 'link guard JS uses safe JSON hex-escape flags' );

// 2c. Symlink mail-trap log target is never written to
$sym_target = tempnam( sys_get_temp_dir(), 'adsister_sym_target_' );
file_put_contents( $sym_target, 'SAFE' );
$sym_link = sys_get_temp_dir() . '/adsister_mail_sym_' . getmypid() . '.log';
@unlink( $sym_link );
symlink( $sym_target, $sym_link );
$sym_code = $bootstrap . "\n"
	. "\$GLOBALS['__env'] = 'staging';\n"
	. "define('ADSISTER_ENV_MAIL_TRAP_LOG', " . var_export( $sym_link, true ) . ");\n"
	. "require " . var_export( $guard_file, true ) . ";\n"
	. "adsister_env_guard_trap_wp_mail(null, ['to' => 'x@y.test', 'subject' => 'Test']);\n";
$res = run_in_subprocess( $sym_code );
assert_same( 0, $res['status'], 'symlink subprocess exited 0' );
assert_same( 'SAFE', file_get_contents( $sym_target ), 'symlink mail-trap target untouched' );
unlink( $sym_link );
unlink( $sym_target );

// 2d. ADSISTER_ENV_DEFAULT takes precedence even when WP core wp_get_environment_type() returns 'production'
$fallback_code = $bootstrap . "\n"
	. "\$GLOBALS['__env'] = 'production';\n"
	. "define('ADSISTER_ENV_DEFAULT', 'staging');\n"
	. "require " . var_export( $guard_file, true ) . ";\n"
	. "echo json_encode(['active' => defined('ADSISTER_ENV_GUARD_ACTIVE') && ADSISTER_ENV_GUARD_ACTIVE]);\n";
$res = run_in_subprocess( $fallback_code );
assert_same( 0, $res['status'], 'fallback subprocess exited 0' );
$data = json_decode( $res['output'], true );
assert_same( true, $data['active'], 'ADSISTER_ENV_DEFAULT fallback activates guard over WP default production' );

// 3. Local mode without optional constants: no pre_http_request or wp_footer JS guard
$local_code = $bootstrap . "\n"
	. "\$GLOBALS['__env'] = 'local';\n"
	. "require " . var_export( $guard_file, true ) . ";\n"
	. "\$hook_tags = array_values(array_unique(array_column(\$GLOBALS['__hooks'], 'tag')));\n"
	. "echo json_encode(['active' => ADSISTER_ENV_GUARD_ACTIVE, 'hook_tags' => \$hook_tags]);\n";
$res = run_in_subprocess( $local_code );
assert_same( 0, $res['status'], 'local subprocess exited 0: ' . $res['output'] );
$data = json_decode( $res['output'], true );
assert_same( true, $data['active'], 'local activates guard' );
assert_same( false, in_array( 'pre_http_request', $data['hook_tags'], true ), 'no pre_http_request when blocklist empty' );
assert_same( false, in_array( 'wp_footer', $data['hook_tags'], true ), 'no JS link guard when prod domains empty' );

echo "PASS: test-env-guard.php ({$assertions} assertions)\n";
