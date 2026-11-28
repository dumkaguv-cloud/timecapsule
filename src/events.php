<?php
// Application events in the SNS topic from EVENTS_TOPIC_ARN (docs/events.md).
//
// With a topic, the web server only publishes "capsule.sealed" and answers at once;
// the timecapsule-dev-mailer Lambda function writes the notification later, and the
// timecapsule-dev-opener Lambda function opens due capsules once a minute.
// Without a topic (local run), both jobs still run inside the web request, as before.

function events_enabled(): bool
{
    return config('EVENTS_TOPIC_ARN') !== null;
}

function events_client(): Aws\Sns\SnsClient
{
    static $client = null;
    if ($client === null) {
        $client = new Aws\Sns\SnsClient([
            'version' => 'latest',
            'region' => config('AWS_REGION', 'eu-central-1'),
        ]);
    }
    return $client;
}

// Publish one event. Returns false (and logs why) if SNS did not accept it.
function event_publish(string $type, array $data): bool
{
    $event = [
        'type' => $type,
        'version' => 1,
        'event_id' => bin2hex(random_bytes(16)),
        'occurred_at' => gmdate('Y-m-d\TH:i:s\Z'),
    ] + $data;

    try {
        events_client()->publish([
            'TopicArn' => config('EVENTS_TOPIC_ARN'),
            'Message' => json_encode($event, JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR),
            'MessageAttributes' => [
                'type' => ['DataType' => 'String', 'StringValue' => $type],
            ],
        ]);
        return true;
    } catch (Throwable $e) {
        error_log("event_publish($type) failed: " . $e->getMessage());
        return false;
    }
}
