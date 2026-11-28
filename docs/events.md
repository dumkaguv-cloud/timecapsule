# События TimeCapsule

Все события идут через одну стандартную тему SNS `timecapsule-dev-events` (eu-central-1). Издатели не знают, кто их получает: получатель подписывается на тему сам и, если нужно, фильтрует сообщения политикой подписки.

| Событие | Издатель | Как публикуется | Получатели |
| --- | --- | --- | --- |
| `capsule.sealed` | сервер приложения, `POST /capsules` | `sns:Publish` из PHP (`src/events.php`), роль `timecapsule-dev-app-role`, политика `timecapsule-dev-app-events` | очередь `timecapsule-dev-mail` → Lambda-функция `timecapsule-dev-mailer` |
| запись о вызове `timecapsule-dev-opener` с `capsules.opened` | служба Lambda | назначение (destination) для успешных асинхронных вызовов `timecapsule-dev-opener` | очередь `timecapsule-dev-mail` (только если что-то открылось), почта владельца проекта (только если что-то открылось) |

Тело сообщения — JSON в UTF-8. Время — UTC в формате ISO 8601 с `Z`.

## `capsule.sealed`

Публикуется сразу после того, как капсула записана в базу. Веб-запрос не ждёт отправки письма.

```json
{
  "type": "capsule.sealed",
  "version": 1,
  "event_id": "5f0c4c3a0f6b4a8e9a1d2b3c4d5e6f70",
  "occurred_at": "2026-11-28T15:04:05Z",
  "capsule_id": 42,
  "user_id": 7,
  "open_at": "2026-12-31T22:00:00Z"
}
```

| Поле | Тип | Смысл |
| --- | --- | --- |
| `type` | string | всегда `capsule.sealed`; по нему фильтруют подписки и разбирает получатель |
| `version` | integer | версия формата; при несовместимом изменении увеличивается, старые получатели пропускают незнакомую версию |
| `event_id` | string | случайный идентификатор публикации (32 hex-символа), только для журналов и поиска |
| `occurred_at` | string | когда капсула запечатана |
| `capsule_id` | integer | `capsules.id` |
| `user_id` | integer | `users.id` владельца |
| `open_at` | string | когда капсула откроется |

Атрибут сообщения SNS: `type` (String) = `capsule.sealed` — для подписчиков, которые фильтруют по атрибутам.

**Чего в событии нет специально.** Текста капсулы, названия, файла и адресов почты. Получатель берёт актуальные данные из базы по `capsule_id`: так событие не устаревает (капсулу могут удалить до отправки письма), а личные данные не копируются в SNS, SQS, DLQ и журналы, где они хранились бы до 14 дней без контроля доступа приложения.

**Повторы.** SQS доставляет сообщение хотя бы один раз, а приложение при сбое публикации может отправить письмо само. Поэтому получатель не должен полагаться на `event_id` (у повторной публикации он другой): ключ идемпотентности — пара (`capsule_id`, вид письма `sealed`), уникальная в таблице `notifications`.

## Запись о вызове `timecapsule-dev-opener` (`capsules.opened`)

EventBridge Scheduler раз в минуту асинхронно вызывает `timecapsule-dev-opener`. Lambda-функция открывает капсулы, время которых наступило, и возвращает список. Служба Lambda после каждого успешного вызова публикует в тему запись о вызове (invocation record); то, что вернула функция, лежит в `responsePayload`.

```json
{
  "version": "1.0",
  "timestamp": "2026-11-28T15:07:00.412Z",
  "requestContext": {
    "requestId": "7b1d0c5e-...",
    "functionArn": "arn:aws:lambda:eu-central-1:<acct>:function:timecapsule-dev-opener:$LATEST",
    "condition": "Success",
    "approximateInvokeCount": 1
  },
  "requestPayload": { "...": "событие EventBridge Scheduler" },
  "responseContext": { "statusCode": 200, "executedVersion": "$LATEST" },
  "responsePayload": {
    "type": "capsules.opened",
    "version": 1,
    "opened": 1,
    "capsules": [
      { "capsule_id": 42, "user_id": 7, "open_at": "2026-11-28T15:06:00Z", "opened_at": "2026-11-28T15:07:00Z" }
    ]
  }
}
```

| Поле `responsePayload` | Тип | Смысл |
| --- | --- | --- |
| `type` | string | всегда `capsules.opened` |
| `version` | integer | версия формата |
| `opened` | integer | сколько капсул открыто этим вызовом, часто `0` |
| `capsules[]` | array | открытые капсулы: `capsule_id`, `user_id`, `open_at`, `opened_at` |

У записи о вызове нет атрибутов сообщения, поэтому подписки фильтруют её по телу (`FilterPolicyScope` = `MessageBody`). Записи приходят раз в минуту, даже пустые (`opened` = 0), — их отсекает фильтр.

## Подписки на тему

| Подписка | Протокол | Raw delivery | Политика фильтрации (`MessageBody`) |
| --- | --- | --- | --- |
| `timecapsule-dev-mail` | SQS | да | `{"$or": [{"type": ["capsule.sealed"]}, {"responsePayload": {"opened": [{"numeric": [">", 0]}]}}]}` |
| почта владельца | email | — | `{"responsePayload": {"opened": [{"numeric": [">", 0]}]}}` |

## Как обрабатывает `timecapsule-dev-mailer`

1. `capsule.sealed` → одно письмо вида `sealed` по `capsule_id`; запись о вызове с `capsules.opened` → по письму вида `opened` на каждую капсулу.
2. Капсулы нет в базе (удалена) → письмо не нужно, сообщение считается обработанным.
3. Письмо этого вида для капсулы уже есть → повтор, сообщение считается обработанным.
4. Иначе ждёт `MAIL_DELAY_SECONDS` и вставляет строку в `notifications` с `ON CONFLICT (capsule_id, kind) DO NOTHING`.
5. Сообщение, которое не удалось обработать (база недоступна, битый JSON), возвращается в очередь через `batchItemFailures` и после 5 получений уходит в `timecapsule-dev-mail-dlq`.
