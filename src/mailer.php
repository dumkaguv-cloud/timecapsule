<?php
// Simulated e-mail.
//
// The app does not really send e-mails. An "e-mail" is a row in the "notifications" table,
// shown on the Notifications page. Sending takes about MAIL_DELAY_SECONDS (a slow mail server).
//
// In AWS this is done by the timecapsule-dev-mailer Lambda function (see events.php);
// mail_send() is only used when EVENTS_TOPIC_ARN is empty (local run).
//
// "kind" is "sealed" or "opened". There is at most one notification of each kind per
// capsule (unique index in database/schema.sql), so a repeated event cannot add a second one.

// Write one notification row directly (no delay). Also used by open_due_capsules().
function notify_insert(int $capsuleId, int $userId, string $recipient, string $message, string $kind): void
{
    db_query(
        'INSERT INTO notifications (capsule_id, user_id, recipient, message, kind) VALUES (?, ?, ?, ?, ?)
         ON CONFLICT (capsule_id, kind) WHERE kind IS NOT NULL DO NOTHING',
        [$capsuleId, $userId, $recipient, $message, $kind]
    );
}

// "Send" an e-mail about a capsule to $recipient.
function mail_send(array $capsule, string $recipient, string $message, string $kind): void
{
    $delaySeconds = (float) config('MAIL_DELAY_SECONDS', '3');
    if ($delaySeconds > 0) {
        usleep((int) ($delaySeconds * 1_000_000)); // pretend we talk to a slow mail server
    }

    notify_insert((int) $capsule['id'], (int) $capsule['user_id'], $recipient, $message, $kind);
}
