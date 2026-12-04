# Индивидуальная работа. Вариант B: Amazon CloudFront в TimeCapsule

| Данные | Значение |
| --- | --- |
| ФИО | Головичихин Дмитрий (Golovicichin Dmitrii) |
| Группа | IA2403 |
| Специальность | Informatică aplicată |
| Вариант | B (продвинутый) |
| Сервис | Amazon CloudFront (+ Origin Access Control, подписанные URL, key group) |
| Репозиторий | [dumkaguv-cloud/timecapsule](https://github.com/dumkaguv-cloud/timecapsule) |
| Pull request | [#1 Serve TimeCapsule through Amazon CloudFront](https://github.com/dumkaguv-cloud/timecapsule/pull/1) |
| Политика IAM | [`deploy/iam/timecapsule-dev-app-cloudfront.json`](../../deploy/iam/timecapsule-dev-app-cloudfront.json) |
| ADR | [ADR-0008. Amazon CloudFront перед TimeCapsule](../adr/0008-cloudfront.md) |
| Адрес приложения | `https://d1eiozk5yxkupe.cloudfront.net` (работает, пока ресурсы не удалены) |
| Регион | eu-central-1 (Frankfurt); CloudFront — глобальный сервис |

Работа выполнена 2–4 декабря 2026. Это продолжение продвинутой части ЛР8: приложение работает в ECS на Fargate, выпуск идёт конвейером GitHub Actions. Ресурсы AWS создавались скриптами из [`deploy/cloudfront/`](../../deploy/cloudfront/) в CloudShell. Время в терминале CloudShell — UTC, на страницах приложения — UTC+2. Номер аккаунта в выводе заменён на `<acct>`. Ключей доступа, паролей и `.env` в репозитории нет. Тестовый пользователь `ind-demo@example.test` создан скриптом со случайным паролем, который не выводился на экран.

Сервис согласован с преподавателем. CloudFront разбирался в лекциях, но не в лабораторных, поэтому подходит для варианта B. Сервис глобальный и работает с регионом eu-central-1: origin — ALB и бакет в этом регионе.

## Задание B1. Проблема

**Что плохо.** После ЛР8 приложение открывается только по `http://timecapsule-dev-alb-716461035.eu-central-1.elb.amazonaws.com`. Своего домена у проекта нет, поэтому сертификат ACM для ALB не выпустить, и HTTPS нет.

- **Для пользователя:** пароль при входе и cookie сессии идут открытым текстом. Их видит любой на пути: публичный Wi-Fi, провайдер. Chrome помечает форму входа как «Не защищено».
- **По стоимости и нагрузке:** каждый просмотр страницы — это 5 запросов к задачам Fargate (страница + 4 файла CSS/JS), хотя статика одинакова для всех.
- **Для меня как разработчика:** ссылки на вложения (presigned URL S3) содержат имя бакета и временный ключ роли задачи.

**Как повторить:** [`deploy/cloudfront/wire-check.sh`](../../deploy/cloudfront/wire-check.sh) проверяет протоколы и заголовки, затем отправляет форму входа с выдуманным паролем и одновременно записывает пакеты tcpdump. [`deploy/cloudfront/measure.sh`](../../deploy/cloudfront/measure.sh) 20 раз загружает `/login` со всеми CSS/JS, каждый раз в новом соединении, как при первом визите. Он считает, сколько запросов дошло до origin (нет заголовка `X-Cache: Hit from cloudfront`) и сколько это заняло.

![Проверка до изменений: HTTPS нет, пароль в перехвате](screenshots/01-before-wire.png)

*Рисунок 1. До изменений, CloudShell, 4 декабря 14:33 UTC. На `https://<alb>` нет ответа (curl exit 28), у cookie нет `Secure`, нет HSTS. tcpdump записал отправку формы, и в записи найдено `password=Demo-Pa55-21336`.*

![Замер до изменений из CloudShell](screenshots/02-before-measure.png)

*Рисунок 2. До изменений, CloudShell (Франкфурт): 20 просмотров `/login`, все 5 запросов каждого просмотра доходят до задач, медиана 0,048 с.*

Тот же замер с моего компьютера в Кишинёве ([`evidence/before-measure-chisinau.txt`](evidence/before-measure-chisinau.txt)): 5 запросов к origin на просмотр, **медиана 0,37 с**.

> **Как вы поймёте, что сервис решил проблему? Почему именно эта метрика?**

Главная метрика: **найден ли пароль в перехвате и идёт ли весь пользовательский трафик по HTTPS** (до — да и 0 %; цель — нет и 100 %, с `Secure` и HSTS). Проблема в первую очередь в безопасности, и эта метрика проверяет ровно её: что видит человек на пути. Наличие слушателя 443 само по себе этого не доказывает. Две дополнительные метрики показывают цену и выгоду решения: число запросов к задачам на один просмотр (нагрузка, от неё зависит число задач) и медиана первого просмотра из Кишинёва (реальный пользователь далеко от региона). Все три снимаются одними и теми же скриптами до и после.

## Задание B2. Внедрение

### Что создано

| Ресурс | Имя | Параметры и причина |
| --- | --- | --- |
| Дистрибуция | `timecapsule-dev-cdn` (E1X7BFB1Q66QCX), `d1eiozk5yxkupe.cloudfront.net` | Сертификат `*.cloudfront.net` (свой домен не нужен), PriceClass_100 (Европа и Северная Америка — пользователи в Молдове попадают в Бухарест), HTTP/2 и HTTP/3, IPv6; теги `Project=timecapsule`, `Lab=individual` |
| Поведение `*` | origin `alb` | `redirect-to-https`, все методы (формы — POST), Managed-CachingDisabled + Managed-AllViewer: cookie, query и заголовки уходят в приложение, страницы не кэшируются. К каждому запросу добавляется `X-Origin-Verify: <секрет>` |
| Поведения `/css/*`, `/js/*`, `/vendor/*` | политика кэша `timecapsule-dev-static` | Ключ — путь + `v`, TTL сутки, gzip/brotli. Приложение пишет в ссылки `?v=<версия образа>` (`asset()`), поэтому новый выпуск получает новые файлы сразу, без инвалидации |
| Поведение `/uploads/*` | origin `s3-uploads`, OAC `timecapsule-dev-uploads-oac`, key group `timecapsule-dev-uploads-kg` | Только подписанные ссылки (trusted key group), `https-only`. Политика кэша `timecapsule-dev-uploads`: ключ — путь + `response-content-disposition`/`-type` (передаются в S3), без параметров подписи, поэтому разные ссылки на один файл используют одну копию в кэше; TTL 1 час |
| Все поведения | Managed-SecurityHeadersPolicy | HSTS 1 год, `X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy` — CloudFront добавляет их вместо кода |
| Ключ подписи | public key `K18FVXHOQPADIS`, SecureString `/timecapsule/dev/cloudfront-private-key` | RSA 2048. Закрытый ключ создан в CloudShell во временном каталоге 0700 и сразу записан в Parameter Store (ключ `aws/ssm`); на диске и в репозитории его нет |
| Секрет origin | SecureString `/timecapsule/dev/cloudfront-origin-secret` | Значение `X-Origin-Verify` нигде не выводится |
| Политика бакета | `AllowCloudFrontReadUploads` | `s3:GetObject` на `uploads/*` только для `cloudfront.amazonaws.com` с условием `AWS:SourceArn` = эта дистрибуция. Block Public Access и `DenyInsecureTransport` остались |
| ALB | SG `timecapsule-dev-alb-sg`, слушатель HTTP:80 | Вход 80 только из managed prefix list `com.amazonaws.global.cloudfront.origin-facing` (`pl-a3a144ca`) вместо `0.0.0.0/0`. Правило 10: заголовок `X-Origin-Verify` верный → `timecapsule-dev-ecs-tg`; по умолчанию — 403 (prefix list пропустил бы и чужую дистрибуцию) |
| Политика приложения | `timecapsule-dev-app-cloudfront` → роль задачи `timecapsule-dev-ecs-task-role` | `ssm:GetParameter` на один ARN параметра и `cloudfront:CreateInvalidation` на одну дистрибуцию. `kms:Decrypt` не нужен: политика ключа `aws/ssm` разрешает расшифровку через SSM всем принципалам аккаунта, у которых есть право на параметр |

Порядок создания: [`01-keys.sh`](../../deploy/cloudfront/01-keys.sh) → [`02-policies.sh`](../../deploy/cloudfront/02-policies.sh) → [`03-distribution.sh`](../../deploy/cloudfront/03-distribution.sh) → [`04-bucket-policy.sh`](../../deploy/cloudfront/04-bucket-policy.sh) → [`05-app-policy.sh`](../../deploy/cloudfront/05-app-policy.sh). Затем PR, выпуск конвейером и [`06-alb-lockdown.sh`](../../deploy/cloudfront/06-alb-lockdown.sh). В начале каждого занятия, после пересоздания ALB скриптом ЛР8 `91-resume.sh`, нужен [`07-set-origin.sh`](../../deploy/cloudfront/07-set-origin.sh): он обновляет адрес origin и снова закрывает ALB. После защиты всё удаляет [`99-teardown.sh`](../../deploy/cloudfront/99-teardown.sh).

![Дистрибуция в консоли CloudFront](screenshots/04-cloudfront-console.jpg)

*Рисунок 3. Дистрибуция `timecapsule-dev-cdn` в консоли CloudFront, вкладка Behaviors: `/css/*`, `/js/*`, `/vendor/*` → `alb` с политикой `timecapsule-dev-static`, `/uploads/*` → `s3-uploads` (только HTTPS), Default (*) → `alb` с Managed-CachingDisabled и Managed-AllViewer. На всех поведениях — Managed-SecurityHeadersPolicy. Номер аккаунта в шапке и в ARN скрыт.*

![Политика бакета и политика приложения](screenshots/05-app-policy.png)

*Рисунок 4. CloudShell, `04-bucket-policy.sh` и `05-app-policy.sh`: в бакете появилось разрешение только для CloudFront, к роли задачи прикреплена `timecapsule-dev-app-cloudfront` с двумя действиями на два конкретных ARN.*

![ALB закрыт для прямого доступа](screenshots/06-alb-lockdown.png)

*Рисунок 5. `06-alb-lockdown.sh`: в SG вместо `0.0.0.0/0` стоит prefix list CloudFront, на слушателе — правило по заголовку и 403 по умолчанию. Значение секрета не выводится.*

### Изменения кода

[PR #1](https://github.com/dumkaguv-cloud/timecapsule/pull/1), ветка `feature/cloudfront` → `main`:

- [`src/cdn.php`](../../src/cdn.php) (новый):
  - `cdn_signed_url()` подписывает ссылку `https://<домен>/uploads/<ключ>?response-content-…` через `Aws\CloudFront\UrlSigner` (canned policy, `CLOUDFRONT_URL_TTL` = 300 с). Ключ читается из SSM не чаще одного раза за запрос и хранится только в памяти;
  - `cdn_forget()` создаёт инвалидацию `/uploads/<ключ>*` при удалении капсулы. Если инвалидация не удалась, это записывается в журнал, а удаление продолжается: ссылки всё равно истекут.
- [`src/storage.php`](../../src/storage.php): `storage_stream()` выдаёт подписанную ссылку CloudFront, если задан `CLOUDFRONT_DOMAIN`, иначе — presigned URL S3, как раньше (локальный запуск, smoke-тест в CI). Если подписать не удалось, ответ 503 только на вложение.
- [`src/bootstrap.php`](../../src/bootstrap.php): у cookie сессии `secure` берётся из `SESSION_COOKIE_SECURE`.
- [`src/helpers.php`](../../src/helpers.php), [`views/layout.php`](../../views/layout.php): `asset()` добавляет к CSS/JS `?v=<APP_VERSION>`; в подвале видно `Edge: CloudFront`.
- [`deploy/ecs/task-definition.json`](../../deploy/ecs/task-definition.json): `CLOUDFRONT_DOMAIN`, `CLOUDFRONT_DISTRIBUTION_ID`, `CLOUDFRONT_KEY_PAIR_ID`, `CLOUDFRONT_PRIVATE_KEY_PARAM`, `CLOUDFRONT_URL_TTL`, `SESSION_COOKIE_SECURE`. В коде нет ни одного имени ресурса.

После merge конвейер ЛР8 проверил код (lint, сборка, smoke) и выпустил образ `97b5cfe`: ECR → ревизия определения задачи → миграция → rolling update. Работа заняла 6 мин 44 с.

![Выпуск конвейером](screenshots/03-pipeline.jpg)

*Рисунок 6. GitHub Actions, запуск #9 «Merge pull request #1»: `test` и `deploy (ECR + ECS)` успешны, образ `timecapsule-dev-app:97b5cfe`.*

### Работа новой функции

[`demo-capsule.sh`](../../deploy/cloudfront/demo-capsule.sh) регистрирует тестового пользователя и создаёт публичную капсулу #19 с PNG через CloudFront: POST multipart проходит через дистрибуцию. Расписание открытия ЛР7 выключено ради экономии, поэтому через 2 минуты я один раз вызвал Lambda `timecapsule-dev-opener`. Затем `demo-capsule.sh check` проверяет вложение от имени анонимного посетителя ([`evidence/attachment-check.txt`](evidence/attachment-check.txt)):

```text
== 1. GET https://d1eiozk5yxkupe.cloudfront.net/capsules/19/file (anonymous visitor, public opened capsule)
   -> 302
   Location: https://d1eiozk5yxkupe.cloudfront.net/uploads/ff1ba3e5….png?response-content-disposition=inline…&response-content-type=image%2Fpng&Expires=1796396700&Signature=wMO4-JgoG51n...&Key-Pair-Id=K18FVXHOQPADIS
== 2. the signed link, twice
   200 image/png 18878 bytes, x-cache: Hit from cloudfront, 0.027333 s
   200 image/png 18878 bytes, x-cache: Hit from cloudfront, 0.022760 s
== 3. the same link with one character of the signature changed
   Access denied
   -> 403
== 4. the same file without a signature
   Missing Key-Pair-Id query parameter or cookie value
   -> 403
== 5. the object straight from S3 (bucket is private, only the distribution may read)
   AccessDenied
   -> 403
```

При первом запуске оба запроса были `Miss`: на узле FRA60 файл впервые попал в кэш двух разных серверов. Новая ссылка с другими `Expires` и `Signature` затем пять раз подряд пришла как `Hit`, то есть параметры подписи в ключ кэша не входят.

![Капсула с вложением через CloudFront](screenshots/09-app-attachment.jpg)

*Рисунок 7. Приложение по `https://d1eiozk5yxkupe.cloudfront.net/capsules/19`: картинка капсулы загружена по подписанной ссылке CloudFront, в подвале `Version: 97b5cfe` и `Edge: CloudFront`.*

### Схема

![Архитектура с CloudFront](architecture.svg)

*Рисунок 8. Путь запросов после изменений. Браузер ходит только в CloudFront по HTTPS. Страницы CloudFront пересылает на ALB с секретным заголовком, CSS/JS отдаёт из кэша, вложения берёт из закрытого бакета через OAC. Ссылку на вложение подписывает задача ключом из Parameter Store. Остальная часть ЛР8 не изменилась (полная схема — [docs/lab8](../lab8/architecture.svg)).*

> **Какую работу сервис теперь выполняет вместо вашего кода или вместо вас? Какие обязанности, наоборот, добавились?**

Вместо меня и кода CloudFront:

- завершает TLS и сам продлевает сертификат;
- перенаправляет HTTP → HTTPS и добавляет HSTS и защитные заголовки;
- отдаёт CSS/JS из кэша и сжимает их;
- проверяет подпись и срок ссылки на вложение — раньше это делал S3 по presigned URL с ключом роли задачи;
- кэширует популярные вложения;
- принимает соединения пользователей на ближайшем узле, а Shield Standard защищает от простых DDoS.

Мне добавилось:

- следить за конфигурацией дистрибуции и тремя политиками;
- хранить и ротировать ключ подписи и секрет origin;
- после каждого пересоздания ALB обновлять адрес origin;
- держать в SG правило с prefix list;
- помнить про версию в URL статики и про инвалидацию;
- разбираться с двумя слоями журналов (CloudFront и приложение), в журнале Apache теперь IP edge-узла.

## Задание B3. Результат: замер после изменений

Те же скрипты, те же места, после выпуска `97b5cfe` и закрытия ALB.

![Проверка после изменений](screenshots/07-after-wire.png)

*Рисунок 9. После изменений, CloudShell, 14:46 UTC. `http://` → 301 на `https://`, у cookie есть `secure`, HSTS `max-age=31536000`. Форма ушла по HTTPS, в 30 записанных пакетах пароля нет. Прямой адрес ALB больше не отвечает.*

![Замер после изменений из CloudShell](screenshots/08-after-measure.png)

*Рисунок 10. После изменений, CloudShell: первый просмотр — 5 запросов к origin (холодный кэш), дальше 1 из 5. Медиана 0,057 с: TLS-рукопожатие стоит ~9 мс, если пользователь сидит рядом с регионом.*

| Метрика | До (ALB, HTTP) | После (CloudFront) | Изменение |
| --- | --- | --- | --- |
| Пароль в перехвате tcpdump | найден (`password=Demo-Pa55-21336`) | не найден (30 пакетов TLS) | **решено** |
| Пользовательский трафик по HTTPS | 0 % (443 не отвечает) | 100 % (HTTP → 301, HSTS 1 год) | **решено** |
| Флаг `Secure` у cookie, HSTS | нет, нет | есть, есть | |
| Прямой доступ к ALB | открыт всем | нет ответа (SG) / 403 (слушатель) | |
| Запросов к задачам на просмотр (медиана) | 5 | 1 | −80 % |
| Первый просмотр из Кишинёва (медиана 20) | 0,37 с | 0,16 с | −57 % |
| Первый просмотр из Франкфурта, CloudShell | 0,048 с | 0,057 с | +9 мс (TLS) |
| Вложение: повторная загрузка | S3, каждый раз из региона | `Hit from cloudfront`, 0,02 с | |
| Прямой GET объекта в S3 | 403 (Block Public Access) | 403 AccessDenied; изменённая подпись — 403 | |

Сырые данные: [`evidence/`](evidence/).

## Задание B4. Сбой сервиса

Я убрал из `timecapsule-dev-app-cloudfront` действие `ssm:GetParameter` (новая версия политики v2 по умолчанию). Задачи не перезапускались: IAM применился через несколько секунд. Для защиты это можно повторить командами `bash deploy/cloudfront/b4-break.sh break` и `… restore` ([`b4-break.sh`](../../deploy/cloudfront/b4-break.sh)). Журнал — [`evidence/b4-failure.txt`](evidence/b4-failure.txt):

```text
Fri Dec  4 03:03:39 PM UTC 2026
== B4: ssm:GetParameter removed from timecapsule-dev-app-cloudfront
v2
ForgetDeletedAttachments  cloudfront:CreateInvalidation

Fri Dec  4 03:04:02 PM UTC 2026
/login               -> 200  Log in · TimeCapsule
/wall                -> 200  Public wall · TimeCapsule
/capsules/19         -> 200  CloudFront demo 14:57 · TimeCapsule
/capsules/19/file    -> 503  Temporarily unavailable · TimeCapsule
The attachment is temporarily unavailable. The capsule itself is safe, please try again later.
== logged-in user creates a new capsule (no attachment link needed):
href="/capsules/20"          <- created with a PNG during the failure

[php:notice] [client 130.176.208.215:0] Attachment link could not be signed: Error executing "GetParameter"
  on "https://ssm.eu-central-1.amazonaws.com/"; AWS HTTP error: AccessDeniedException (client):
  User: arn:aws:sts::<acct>:assumed-role/timecapsule-dev-ecs-task-role/0e6f6eb1 ...
```

**Что видит пользователь.** Страница капсулы открывается, текст на месте, но вместо картинки — пустая рамка с подписью `Attachment: ind-demo.png`. Кнопка «Download» показывает страницу «Temporarily unavailable — The attachment is temporarily unavailable. The capsule itself is safe, please try again later.» с кодом 503, без технических подробностей. После `05-app-policy.sh` (версия v3) `/capsules/19/file` снова отвечает 302.

В 15:19 UTC я повторил сбой скриптом `b4-break.sh`, как на защите, и снял страницы в браузере (рисунки 11–14).

![b4-break.sh break в CloudShell](screenshots/12-b4-terminal.jpg)

*Рисунок 11. CloudShell, 15:19 UTC, `bash b4-break.sh break`: версия политики v4 содержит только `cloudfront:CreateInvalidation`. Через 15 с `/login`, `/wall` и `/capsules/19` отвечают 200, `/capsules/19/file` — 503. Номер аккаунта в шапке консоли скрыт.*

![Капсула во время сбоя](screenshots/10-b4-capsule.jpg)

*Рисунок 12. Во время сбоя, браузер: страница капсулы #19 открывается, текст на месте, вместо картинки — рамка с подписью `Attachment: ind-demo.png`.*

![Страница 503 во время сбоя](screenshots/11-b4-503.jpg)

*Рисунок 13. Во время сбоя, браузер: «Download» (`/capsules/19/file`) → 503 «Temporarily unavailable», без технических подробностей.*

![Восстановление и проверка ссылки](screenshots/13-restore-check.jpg)

*Рисунок 14. CloudShell, 15:21 UTC, `b4-break.sh restore` и `demo-capsule.sh check`: политика восстановлена, `/capsules/19/file` снова 302. Подписанная ссылка — 200 из кэша (`Hit from cloudfront`, 0,014 с), изменённая подпись, ссылка без подписи и прямой запрос в S3 — 403.*

> **Какие функции приложения зависят от сервиса, а какие нет? Как узнать о сбое раньше пользователя?**

От **ключа подписи** (то, что сломано в B4) зависит только открытие и скачивание вложений. Регистрация, вход, список капсул, стена, страница капсулы, создание капсулы с загрузкой файла (`PutObject` по старой политике S3) и удаление работают. Если не удаётся инвалидация, удаление капсулы всё равно проходит, а ошибка пишется в журнал. От **самой дистрибуции** теперь зависит всё: это главный путь, а прямой адрес ALB закрыт. Если отключить дистрибуцию или ошибиться в поведении `*`, сайт недоступен целиком. Я считаю это допустимым: прежний путь был по HTTP, CloudFront — глобальный сервис с отдельным SLA, а `99-teardown.sh` за несколько минут возвращает ALB в состояние ЛР8.

Узнать о сбое раньше пользователя можно тремя способами:

1. Метрический фильтр CloudWatch Logs на `Attachment link could not be signed` в `/ecs/timecapsule-dev-app` и alarm на ≥ 1 событие за 5 минут с уведомлением в SNS — строка появилась в журнале в ту же секунду, что и 503.
2. Alarm на `5xxErrorRate` дистрибуции (CloudFront публикует метрики в us-east-1).
3. Синтетическая проверка (CloudWatch Synthetics или Route 53 health check), которая раз в минуту запрашивает `/capsules/<публичная>/file` и ждёт 302.

## Задание B5. Обоснование: плюсы и минусы

Полное решение с вариантами, таблицей сравнения, стоимостью при 10 000 пользователей и допущениями — [ADR-0008](../adr/0008-cloudfront.md). Кратко:

| Критерий | Как есть | Без нового сервиса (домен + ACM на ALB) | CloudFront |
| --- | --- | --- | --- |
| Стоимость в месяц, учебная нагрузка | 0 USD | ≈1,75 USD (домен + hosted zone) | 0 USD (free tier) |
| Стоимость в месяц, 10 000 активных пользователей | 0 USD сверх ЛР8 | ≈1,75 USD | 0 USD (≈7 USD без free tier) |
| Что поддерживать | — | домен, DNS, заголовки кэша | дистрибуция, ключи, секрет, origin после пересоздания ALB |
| Скорость (Кишинёв) | 0,37 с | ≈0,40 с (оценка: +TLS до Франкфурта) | 0,16 с (измерено) |
| Безопасность | пароль в открытом виде | TLS до ALB; ключ роли в ссылках на вложения | TLS до edge, HSTS, закрытый бакет; CloudFront → ALB по HTTP |
| Переезд из AWS | — | nginx + Let's Encrypt | переписать `src/cdn.php` и скрипты |
| Сложность | — | без кода | ~120 строк PHP, 13 скриптов, изменения 3–10 мин |

Плюсы и минусы, у каждого пункта — факт:

- **+** Пароль не виден в перехвате (B1 найден → B3 не найден).
- **+** Первый просмотр из Кишинёва 0,37 → 0,16 с.
- **+** К задачам доходит 1 запрос из 5.
- **+** Бакет полностью закрыт, подменённая ссылка получает 403.
- **+** 0 USD в бесплатном уровне.
- **−** Участок CloudFront → ALB идёт по HTTP.
- **−** CloudFront стал единственным входом: без дистрибуции недоступно всё.
- **−** Изменения разворачиваются минуты, а после пересоздания ALB нужно менять origin.
- **−** В журнале IP edge-узла (`130.176.208.215`), а не пользователя.
- **−** Каждое открытие вложения обращается к SSM: лимит 40 запросов/с, без прав — 503 (B4).
- **−** Рядом с регионом +9 мс.

> **Стали бы вы внедрять этот сервис, если бы платили за аккаунт сами? При какой нагрузке ваш ответ изменится?**

Да. При учебной нагрузке и при 10 000 пользователей по моим допущениям (2,6 млн запросов и ~44 ГБ в месяц) всё укладывается в бесплатный уровень (1 ТБ и 10 млн запросов). Шифрование, ускорение в 2,3 раза для пользователя из Кишинёва и разгрузку задач я получаю бесплатно. Вариант с доменом стоит ~1,75 USD в месяц и дал бы только шифрование. Однако я купил бы домен в любом случае, как только приложение стало бы настоящим: так шифруется и участок CloudFront → ALB. Ответ меняется в двух случаях. Первый — нагрузка за пределами бесплатного уровня: при моих допущениях это примерно 40–50 тыс. активных пользователей, когда упираемся в 10 млн запросов. Тогда CloudFront стоит ~0,012 USD за 10 тыс. запросов и 0,085 USD/ГБ, и его надо сравнивать с flat-rate планом CloudFront и с кэшем браузера без CDN. Второй — все пользователи сидят рядом с Франкфуртом и вложений почти нет: тогда достаточно домена и ACM на ALB, а CloudFront добавляет только сложность.

## Контрольные вопросы

**1. Какую проблему TimeCapsule решил сервис и чем это подтверждается?**

Приложение было доступно только по HTTP: пароль и cookie сессии шли открытым текстом, а каждый просмотр нагружал задачи пятью запросами. Подтверждение — замеры одними скриптами до и после. tcpdump нашёл пароль в трафике к ALB и не нашёл в трафике к CloudFront. Cookie получила `Secure`, появился HSTS, прямой адрес ALB закрыт. Запросов к задачам на просмотр стало 1 вместо 5, первый просмотр из Кишинёва ускорился с 0,37 до 0,16 с.

**2. Какие обязанности перешли к AWS, а какие добавились вам?**

К AWS перешли сертификат и TLS, редирект на HTTPS и защитные заголовки, кэш и сжатие статики, проверка подписи и срока ссылок на вложения, отдача популярных файлов с edge-узлов и базовая защита от DDoS. Мне добавились конфигурация дистрибуции и политик, хранение и ротация ключа подписи и секрета origin, обновление origin после каждого пересоздания ALB, правило с prefix list в SG, версия в URL статики, инвалидации и разбор двух слоёв журналов.

**3. Что придётся переделать, если отказаться от сервиса или перейти к другому провайдеру?**

При отказе от CloudFront: убрать переменные `CLOUDFRONT_*` из определения задачи. Код сам вернётся к presigned URL S3. Затем открыть ALB (`99-teardown.sh`) и решить HTTPS иначе — доменом и ACM на ALB, иначе вернётся исходная проблема. При переходе к другому провайдеру придётся переписать `src/cdn.php` под его формат подписанных ссылок: у Cloudflare и Google Cloud CDN он свой, у Azure Front Door его нет, нужны SAS-ссылки Blob Storage. Также нужно заменить OAC и политику бакета на механизм доступа нового хранилища и переписать скрипты `deploy/cloudfront/`. Остальное приложение от CloudFront не зависит.

## Завершение работы

- В конце каждого занятия: `90-pause.sh` из ЛР8 (сервис desired 0, ALB удаляется), RDS останавливается. Дистрибуция без трафика ничего не стоит и остаётся. В начале занятия: `91-resume.sh`, затем `07-set-origin.sh`.
- После защиты: `bash deploy/cloudfront/99-teardown.sh`, затем удаление всех ресурсов с тегом `Project=timecapsule`, как требует задание. Через день проверить Billing and Cost Management.

## Источники

1. Amazon Web Services (2026). *Restricting access to an Amazon S3 origin (Origin Access Control)*. Amazon CloudFront Developer Guide. Available at: https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-restricting-access-to-s3.html
2. Amazon Web Services (2026). *Serving private content with signed URLs and signed cookies*. Amazon CloudFront Developer Guide. Available at: https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/PrivateContent.html
3. Amazon Web Services (2026). *Restricting access to Application Load Balancers*. Amazon CloudFront Developer Guide. Available at: https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/restrict-access-to-load-balancer.html
4. Amazon Web Services (2026). *Using the managed cache policies / managed response headers policies*. Amazon CloudFront Developer Guide. Available at: https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/using-managed-cache-policies.html
5. Amazon Web Services (2026). *Amazon CloudFront Pricing*. Available at: https://aws.amazon.com/cloudfront/pricing/
6. Amazon Web Services (2026). *AWS SDK for PHP: Amazon CloudFront signed URLs*. Available at: https://docs.aws.amazon.com/sdk-for-php/v3/developer-guide/cloudfront-signed-url.html
7. Amazon Web Services (2026). *AWS Systems Manager Parameter Store quotas (GetParameter throughput)*. Available at: https://docs.aws.amazon.com/general/latest/gr/ssm.html
