<?php
// Loaded first by every entry point (public/index.php and bin/init-db.php).

define('ROOT_DIR', dirname(__DIR__));

// 1. Composer packages (vendor/ is created by "composer install").
if (!is_file(ROOT_DIR . '/vendor/autoload.php')) {
    $message = 'vendor/ is missing. Run "composer install" in ' . ROOT_DIR . "\n";
    if (PHP_SAPI === 'cli') {
        fwrite(STDERR, $message);
    } else {
        http_response_code(500);
        echo $message;
    }
    exit(1);
}
require ROOT_DIR . '/vendor/autoload.php';

// 2. Settings: load .env if it exists (phpdotenv). "Immutable" means that variables
//    which are already set in the real environment are never overwritten by the file.
//    safeLoad() does nothing when there is no .env file (e.g. in Docker).
Dotenv\Dotenv::createImmutable(ROOT_DIR)->safeLoad();

// All dates in the app and in the database are UTC.
date_default_timezone_set('UTC');

// 3. Our own code: plain files full of functions, loaded in this order.
require __DIR__ . '/helpers.php';
require __DIR__ . '/db.php';
require __DIR__ . '/csrf.php';
require __DIR__ . '/auth.php';
require __DIR__ . '/storage.php';
require __DIR__ . '/cdn.php';
require __DIR__ . '/mailer.php';
require __DIR__ . '/events.php';
require __DIR__ . '/capsules.php';
require ROOT_DIR . '/views/partials/icons.php';

if (PHP_SAPI !== 'cli') {
    // Any uncaught error in a web request shows our 500 page instead of a PHP stack trace.
    set_exception_handler(function (Throwable $e): void {
        error_log((string) $e);
        abort(500, db_problem_hint($e), config_bool('APP_DEBUG') ? $e->getMessage() : null);
    });
}

// Sessions live in the DynamoDB table from SESSIONS_TABLE, so any server behind the
// load balancer can read them. Without SESSIONS_TABLE (local run) they are plain files
// in storage/sessions/. On EC2 the SDK takes temporary credentials from the instance role.
function start_session(): void
{
    $table = $_ENV['SESSIONS_TABLE'] ?? getenv('SESSIONS_TABLE') ?: '';
    if ($table !== '') {
        $client = new Aws\DynamoDb\DynamoDbClient([
            'region' => $_ENV['AWS_REGION'] ?? getenv('AWS_REGION') ?: 'eu-central-1',
            'version' => 'latest',
        ]);
        // Item key "id", expiry timestamp in "expires" (the table's TTL attribute).
        Aws\DynamoDb\SessionHandler::fromClient($client, [
            'table_name' => $table,
            'hash_key' => 'id',
            'session_lifetime_attribute' => 'expires',
        ])->register();
    } else {
        session_save_path(ROOT_DIR . '/storage/sessions');
    }
    session_name('timecapsule_session');
    session_set_cookie_params([
        'httponly' => true,
        // Behind CloudFront every browser request is HTTPS: never send the cookie over HTTP.
        'secure' => config_bool('SESSION_COOKIE_SECURE'),
        'samesite' => 'Lax',
    ]);
    session_start();
}
