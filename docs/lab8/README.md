# Лабораторная работа №8

## Контейнеры и CI/CD. Amazon ECR, Amazon ECS, AWS Fargate, GitHub Actions

| Данные | Значение |
| --- | --- |
| ФИО | Дмитрий Головичихин |
| Группа | IA2403 |
| Специальность | Informatică aplicată |
| Уровень | Продвинутый, задания 1–5 |
| Приложение | TimeCapsule (PHP 8.4, PostgreSQL) |
| Репозиторий | [dumkaguv-cloud/timecapsule](https://github.com/dumkaguv-cloud/timecapsule) |
| Конвейер | [Actions → ci-cd](https://github.com/dumkaguv-cloud/timecapsule/actions/workflows/ci-cd.yml) |
| Регион | eu-central-1 (Frankfurt) |

Работа выполнена 28 ноября 2026. Ресурсы AWS создавались скриптами AWS CLI в CloudShell и проверялись в консоли; локальная сборка — Docker Desktop 29.7 и Git Bash. Время в журналах AWS и GitHub — UTC, в консоли и в выводе локального скрипта наблюдения — UTC+2. Номер аккаунта на скриншотах заменён на `<acct>` (в терминале через `sed`) или закрыт плашкой `<account>`. Паролей и `.env` в отчёте и в репозитории нет.

Файлы работы:

- [`Dockerfile`](../../Dockerfile), [`.dockerignore`](../../.dockerignore), [`docker/`](../../docker) — образ;
- [`.github/workflows/ci-cd.yml`](../../.github/workflows/ci-cd.yml) — конвейер, [`ci/smoke-test.sh`](../../ci/smoke-test.sh) — тест образа;
- [`deploy/ecs/task-definition.json`](../../deploy/ecs/task-definition.json) — шаблон определения задачи (без номера аккаунта);
- [`docs/lab8/architecture.svg`](architecture.svg) — схема, [`docs/adr/0007-compute-platform.md`](../adr/0007-compute-platform.md) — ADR-0007.

![Архитектура ЛР8](architecture.png)

*Рисунок 0. TimeCapsule в ЛР8: конвейер GitHub Actions → ECR → сервис ECS; балансировщик → две задачи Fargate в двух зонах; данные и фоновая работа из ЛР4–ЛР7 без изменений.*

## Задание 1. Образ приложения

### Что в образе

| Решение | Почему |
| --- | --- |
| Один контейнер `php:8.4-apache` (Apache + mod_php) | PHP-FPM не принимает HTTP. Вариант nginx + PHP-FPM — два контейнера в задаче и больше настройки; Apache проще и обслуживает только `public/`. |
| Многоступенчатая сборка: `composer:2` → `composer install --no-dev --optimize-autoloader` | В финальном образе нет Composer и dev-зависимостей, слой `vendor/` пересобирается только при изменении `composer.lock`. |
| `pdo_pgsql` + `opcache`, `libpq-dev` удаляется после сборки расширения (остаётся `libpq5`) | Меньше образ, нет заголовков и компиляторных пакетов. |
| `php.ini-production` + [`docker/php.ini`](../../docker/php.ini) | Лимиты загрузки, opcache, ошибки не выводятся пользователю, `expose_php = Off`. |
| [`docker/apache-tuning.conf`](../../docker/apache-tuning.conf) | `remoteip` (реальный IP клиента из `X-Forwarded-For` ALB), 20 процессов prefork под 0,5 ГБ, keep-alive 65 с > 60 с ALB (нет 502 при выпуске), `/health` не пишется в access log. |
| Журналы — stdout/stderr | В образе `php:*-apache` журналы Apache — ссылки на `/dev/stdout` и `/dev/stderr`; драйвер `awslogs` отправляет их в CloudWatch. |
| Нет `.env`, `.git`, `docs/`, `vendor/` из контекста | [`.dockerignore`](../../.dockerignore); в сборке `test ! -e .env` — сборка упадёт, если `.env` попадёт в образ. |
| Загруженные файлы не в образе | Вложения хранятся в S3 (ЛР4), `storage/` создаётся пустым и принадлежит `www-data`; код — `root`, только чтение. |
| `ARG/ENV APP_VERSION` + метка `org.opencontainers.image.revision` | Версия — часть образа: конвейер передаёт короткий хэш коммита, он же тег в ECR и текст в подвале страницы и в `/health`. |
| [`docker/entrypoint.sh`](../../docker/entrypoint.sh) | `DB_WAIT_SECONDS` — ждать базу (для `docker compose`), `RUN_MIGRATIONS` — создавать ли таблицы при старте. В ECS: `0` и `false` (таблицы создаёт отдельная задача, см. задание 2). |
| `.gitattributes`: `*.sh text eol=lf` | На Windows `core.autocrlf=true`; CRLF в `entrypoint.sh` даёт `/bin/sh^M: not found`. |

Настройки приложение читает функцией `config()`: сначала `getenv()`, потом `.env`. Поэтому переменные окружения задачи ECS работают без изменений кода.

### Локальная проверка

Образ собран с `--platform linux/amd64` и проверен скриптом [`ci/smoke-test.sh`](../../ci/smoke-test.sh): он запускает PostgreSQL 18 (как в RDS) во втором контейнере в отдельной сети Docker и контейнер приложения с настройками только из переменных окружения, затем проверяет:

1. `/health` = 200 (entrypoint дождался базы и создал таблицы), в ответе версия образа;
2. `/` без входа → 302 на `/login`;
3. `/register`, `/wall`, `/css/app.css` = 200, в подвале версия образа;
4. регистрация через настоящую форму (токен CSRF, cookie сессии, запись в базу) и вход;
5. `/.env`, `/src/bootstrap.php`, `/composer.json`, `/database/schema.sql` не отдаются; в образе нет `.env`, `.git`, `docs`;
6. access log идёт в stdout.

Полный вывод — [`evidence/local-docker-check.txt`](evidence/local-docker-check.txt):

```text
$ docker image ls timecapsule
IMAGE                       ID             DISK USAGE   CONTENT SIZE
timecapsule:2d2f81b-local   dabd4c548b3b        816MB          187MB

$ docker run --rm --entrypoint php timecapsule:2d2f81b-local -m | grep -iE "pdo_pgsql|opcache"
Zend OPcache
pdo_pgsql

$ bash ci/smoke-test.sh timecapsule:2d2f81b-local 2d2f81b-local
ok   - /health = 200 {"status":"ok","db":"ok","hostname":"ce11757ac777","version":"2d2f81b-local"}
ok   - / -> 302 http://127.0.0.1:50280/login
ok   - footer shows version 2d2f81b-local
ok   - /register, /wall, /css/app.css = 200
ok   - sign-up + session work (smoke-27941@example.test)
ok   - private files are not served
ok   - image has no .env, .git, docs
ok   - access log is on stdout
SMOKE TEST PASSED
```

Сжатый размер образа — 187 МБ (в ECR — 188,4–188,6 МБ); большая часть — базовый образ `php:8.4-apache` (Debian), код и `vendor/` занимают несколько мегабайт.

### Репозиторий ECR

Приватный репозиторий `timecapsule-dev-app`: `Tag immutability = Immutable`, scan on push, шифрование AES-256, политика жизненного цикла — хранить 10 последних образов. Образы загружает только конвейер (с компьютера без ключей доступа загрузить нечего — и не нужно). Тег — 7 символов хэша коммита, из которого собран образ.

![Репозиторий ECR](screenshots/01-ecr-repository.png)

*Рисунок 1.1. Репозиторий `timecapsule-dev-app`: теги неизменяемые (`Immutable`), шифрование AES-256.*

![Образы в ECR](screenshots/01-ecr-images.png)

*Рисунок 1.2. Образы в репозитории: тег каждого — короткий хэш коммита (`1d35152` — первый выпуск, `01d353e` — задание 3, `d943f39` — сломанный выпуск задания 4).*

> **Что в образе меняется от версии к версии, а что задаётся при запуске?**

От версии к версии меняются код приложения, `vendor/`, настройки PHP и Apache и `APP_VERSION` — всё, что лежит в образе и проверено тестом. При запуске задаются настройки окружения: адрес базы, имена бакета S3, таблицы DynamoDB и темы SNS (`environment` в определении задачи), пароль базы (`secrets` из Parameter Store), права (роль задачи), CPU и память, число задач (сервис). Один и тот же образ можно запустить в другом окружении, не пересобирая его.

> **Почему тег `latest` не подходит для выпуска версий?**

`latest` — перезаписываемая ссылка: по нему нельзя понять, какой код сейчас работает, а две задачи одного сервиса могут скачать разные образы, если `latest` перезаписали между их стартами. Откатиться «на прошлый `latest`» нельзя — его больше нет. С неизменяемым тегом-хэшем ревизия определения задачи однозначно указывает на коммит, повторный push того же тега отклоняется, а откат — это просто прежняя ревизия.

## Задание 2. Приложение в ECS

### Что создано

| Ресурс | Имя | Параметры и причина |
| --- | --- | --- |
| Parameter Store | `/timecapsule/dev/db-password` | `SecureString` (ключ `aws/ssm`), бесплатно; Secrets Manager — 0,40 USD/мес, ротация здесь не нужна. Значение перенесено с сервера приложения ЛР5 без вывода на экран. |
| Роль выполнения | `timecapsule-dev-ecs-execution-role` | Нужна службе ECS: `AmazonECSTaskExecutionRolePolicy` (скачать образ из ECR, писать журналы) + inline `ssm:GetParameters` только на этот параметр. Доверие — `ecs-tasks.amazonaws.com` с условием `aws:SourceAccount`. |
| Роль задачи | `timecapsule-dev-ecs-task-role` | Нужна коду: те же политики, что у роли серверов в ЛР4–ЛР7 (`timecapsule-dev-app-s3`, `-app-sessions`, `-app-events`). Роль EC2 не подходит — её может принимать только `ec2.amazonaws.com`. |
| SG задач | `timecapsule-dev-ecs-sg` | Вход 80 только от `timecapsule-dev-alb-sg`; выход 443 (API AWS, ECR) и 5432 только в `timecapsule-dev-rds-sg`; в SG базы добавлен вход 5432 от `ecs-sg`. |
| Целевая группа | `timecapsule-dev-ecs-tg` | **Тип `ip`**: задачи Fargate регистрируются по IP своего сетевого интерфейса, поэтому группа типа `instance` из ЛР6 не подходит. `/health`, код 200, интервал 10 с, healthy 2, unhealthy 3, deregistration delay 30 с. |
| Балансировщик | `timecapsule-dev-alb` | internet-facing, `public-a` + `public-b`, HTTP:80 → `timecapsule-dev-ecs-tg`. |
| Журналы | `/ecs/timecapsule-dev-app` | 7 дней. |
| Кластер | `timecapsule-dev-cluster` | Только Fargate, Container Insights выключен (платный). Для кластера пришлось создать служебную роль `AWSServiceRoleForECS` — на новом аккаунте её не было. |
| Определение задачи | `timecapsule-dev-app` | 0,25 vCPU / 0,5 ГБ, Linux X86_64, `awsvpc`, контейнер `app:80`; `environment`: `DB_HOST=db.timecapsule.internal`, `S3_BUCKET`, `SESSIONS_TABLE`, `EVENTS_TOPIC_ARN`, `RUN_MIGRATIONS=false`, `DB_WAIT_SECONDS=0`; `secrets`: `DB_PASSWORD` ← ARN параметра. |
| Сервис | `timecapsule-dev-service` | 2 задачи в `public-a` и `public-b`, публичный IP, grace period 60 с, `minimumHealthyPercent=100`, `maximumPercent=200`, circuit breaker + rollback. |

**Почему задачи в публичных подсетях.** NAT в VPC нет (ЛР5). Задаче в приватной подсети было бы нечем скачать образ из ECR, писать журналы и прочитать параметр: нужен NAT (≈ 0,052 USD/ч ≈ 38 USD/мес) или 5+ интерфейсных endpoints. Публичный IPv4 стоит 0,005 USD/ч на задачу, а входящий трафик из интернета закрыт SG — принимается только порт 80 от балансировщика. База по-прежнему в приватной подсети.

**Проверка здоровья.** Только `/health` в целевой группе: этот адрес проверяет запрос к таблице `users`, то есть и код, и базу. Отдельный `healthCheck` контейнера не добавлен: при остановленной базе он заставил бы ECS перезапускать задачи по кругу ещё и по своей проверке.

![Создание кластера, ревизии и задачи схемы](screenshots/02-ecs-setup.png)

*Рисунок 2.1. CloudShell, скрипт `07-ecs.sh`: кластер `timecapsule-dev-cluster`, ревизия `timecapsule-dev-app:1` с образом `1d35152`, одноразовая задача `php bin/init-db.php` завершилась с кодом 0 (журнал задачи: база готова), затем создаётся сервис.*

![Сервис с двумя задачами](screenshots/02-service-status.png)

*Рисунок 2.2. Сервис: развёртывание `COMPLETED`, 2 задачи `RUNNING` ревизии `timecapsule-dev-app:1` в `eu-central-1a` и `eu-central-1b`, обе цели в `timecapsule-dev-ecs-tg` — `healthy`.*

### Капсула с вложением и остановка задачи

Вошёл в приложение через DNS-имя балансировщика, создал капсулу «ЛР8: капсула в ECS с вложением» с файлом. Затем в CloudShell запустил наблюдение `10-watch.sh` (запрос `/health` раз в 4 секунды: время, код, имя задачи, версия) и остановил задачу `4885fd66…` в `eu-central-1a` (`aws ecs stop-task`) в 15:23:14 UTC.

![Капсула с вложением](screenshots/02-capsule-sealed.png)

*Рисунок 2.3. Капсула запечатана, вход выполнен (`golovichkind@list.ru`); в подвале — задача `ip-10-16-1-98` (зона 1b), версия `1d35152`, вложения в S3, сессии в DynamoDB.*

![Наблюдение во время остановки задачи](screenshots/02-stop-task-watch.png)

*Рисунок 2.4. Вывод `10-watch.sh`: до 15:23:09 отвечают обе задачи; после остановки задачи `ip-10-16-0-116` все ответы даёт `ip-10-16-1-98`; с 15:23:59 отвечает и новая задача `ip-10-16-0-17`. Все коды — 200.*

![События сервиса после остановки](screenshots/02-stop-task-events.png)

*Рисунок 2.5. Итог наблюдения: 96 запросов, не-200 — 0. Новая задача `9ad5614b…` (10.16.0.17, зона 1a) запущена в 15:23:22, через 30 с зарегистрирована в целевой группе; события сервиса: `deregistered 1 targets`, `has begun draining`, `has started 1 tasks`, `registered 1 targets`, `has reached a steady state`.*

![Страница после остановки задачи](screenshots/02-after-stop-app.png)

*Рисунок 2.6. После остановки задачи страница обновлена: вход сохранился, капсула с вложением (`1 file`) на месте, ответ дала новая задача `ip-10-16-0-17`.*

**Группа Auto Scaling ЛР6.** По заданию её нужно удалить. По решению владельца аккаунта группа `timecapsule-dev-asg` **не удалена** до защиты ЛР6: она стоит с `min = desired = 0`, экземпляров нет, денег не тратит и запросы не обслуживает (её целевая группа к балансировщику ЛР8 не подключена). Удаляется вместе со всеми ресурсами `Project = timecapsule` после защиты.

> **Почему задачу можно заменить в любой момент без потери данных?**

Задача ничего не хранит у себя: пользователи и капсулы — в RDS, вложения — в S3, сессии — в DynamoDB, а локальный диск задачи временный и пустой. Поэтому любая задача может ответить на любой запрос, а остановленную ECS заменяет такой же из того же образа. Это и показала проверка: после остановки задачи вход не сбросился, капсула с вложением открылась с новой задачи, ни один из 96 запросов не вернул ошибку.

> **Где теперь создаются таблицы при выпуске новой версии и почему там?**

В отдельной одноразовой задаче ECS: конвейер запускает `php bin/init-db.php` с **новым** образом и ждёт код выхода 0 **до** обновления сервиса (`RUN_MIGRATIONS=false` у веб-задач). Так схема меняется один раз на выпуск, а не при старте каждой из N задач (параллельные `CREATE TABLE IF NOT EXISTS` в PostgreSQL могут конфликтовать); ошибка схемы останавливает выпуск до того, как пользователи увидят новый код; веб-задачи стартуют быстрее. Во время выпуска работают обе версии кода, поэтому изменения схемы делаются только совместимыми с предыдущей версией.

## Задание 3. Конвейер CI/CD

### Как устроен конвейер

[`.github/workflows/ci-cd.yml`](../../.github/workflows/ci-cd.yml), два job:

- **`test (lint, build, smoke)`** — на каждый push и pull request: `php -l` всех PHP-файлов в `php:8.4-cli`, `composer validate`, `docker build` с `APP_VERSION` = короткий хэш, smoke-тест образа с PostgreSQL 18 (тот же скрипт, что локально), сохранение проверенного образа как артефакта.
- **`deploy (ECR + ECS)`** — только push в `main` и только если `test` прошёл: загрузить **тот же** проверенный образ → получить ключи через OIDC → `docker push` в ECR с тегом коммита (если тег уже есть — пропуск) → новая ревизия определения задачи из [`deploy/ecs/task-definition.json`](../../deploy/ecs/task-definition.json) → одноразовая задача схемы → `aws ecs update-service` → ожидание, пока **основным** развёртыванием станет наша ревизия с `rolloutState = COMPLETED`; если circuit breaker откатил сервис, шаг завершается ошибкой.
- `concurrency: deploy-dev` — два выпуска не идут одновременно; номер аккаунта в журналах маскируется (`::add-mask::`).

Почему AWS CLI, а не `amazon-ecs-deploy-task-definition`: между регистрацией ревизии и выпуском нужен шаг схемы, а `wait-for-service-stability` в этом действии считает успехом и стабильность после отката (issue #494) — конвейер был бы зелёным, а версия не выпущена.

### Права конвейера

В AWS создан OIDC-провайдер `token.actions.githubusercontent.com` (аудитория `sts.amazonaws.com`) и роль `timecapsule-dev-github-deploy`:

- **Доверие**: `sts:AssumeRoleWithWebIdentity` только для токена, у которого `aud = sts.amazonaws.com` и `sub` = ветка `main` этого репозитория.
- **Права** (inline, минимальные): `ecr:GetAuthorizationToken` (без ресурса по устройству API) и push/чтение только в `timecapsule-dev-app`; `ecs:RegisterTaskDefinition`/`DescribeTaskDefinition` (ресурс не ограничивается); `ecs:UpdateService`/`DescribeServices` только на `timecapsule-dev-service`; `ecs:RunTask` только для семейства `timecapsule-dev-app` в этом кластере, `ecs:DescribeTasks`; `iam:PassRole` только на две роли задачи и только для `ecs-tasks.amazonaws.com`.
- В GitHub: secret `AWS_DEPLOY_ROLE_ARN` (ARN роли — чтобы номер аккаунта не попадал в публичные журналы) и variable `ECS_DEPLOY_ENABLED = true`. Ключей доступа AWS в GitHub нет.

Первый запуск упал на `Not authorized to perform sts:AssumeRoleWithWebIdentity`. В CloudTrail было видно, что GitHub выдаёт `sub` в новом формате с неизменяемыми ID владельца и репозитория: `repo:dumkaguv-cloud@337431744/timecapsule@1403476633:ref:refs/heads/main`, а условие в роли было записано в старом формате `repo:dumkaguv-cloud/timecapsule:ref:refs/heads/main`. Условие исправлено, повторный запуск прошёл. Новый формат даже надёжнее: если репозиторий удалят и создадут заново с тем же именем, его ID будет другим и роль он не получит.

![Доверие роли конвейера](screenshots/03-oidc-trust.png)

*Рисунок 3.1. Условие доверия роли `timecapsule-dev-github-deploy`: `sub` — только ветка `main` репозитория `dumkaguv-cloud/timecapsule` (по ID), `aud` — `sts.amazonaws.com`.*

### Выпуск новой версии

Видимое изменение: в подвал рядом с `Served by` и `Version` добавлено `Runtime: ECS Fargate` (по переменной `ECS_CONTAINER_METADATA_URI_V4`, которую ставит Fargate), коммит `01d353e`, run [#2](https://github.com/dumkaguv-cloud/timecapsule/actions/runs/46162267923).

![Успешный запуск конвейера](screenshots/03-pipeline-success.png)

*Рисунок 3.2. Run #2 для коммита `01d353e` в `main`: `test` — 1 мин 25 с, `deploy` — 5 мин 46 с, всего 7 мин 18 с, статус `Success`.*

![Шаги выпуска](screenshots/03-deploy-steps.png)

*Рисунок 3.3. Шаги job `deploy`: проверенный образ из артефакта, ключи через OIDC (1 с), push в ECR, ревизия `timecapsule-dev-app:2`, задача схемы (56 с), выпуск с ожиданием результата (3 мин 28 с).*

![Подвал с новой версией](screenshots/03-footer-new-version.png)

*Рисунок 3.4. Подвал после выпуска: `Served by ip-10-16-1-254`, `Version: 01d353e`, `Runtime: ECS Fargate`.*

Во время выпуска `01d353e` скрипт наблюдения был запущен с ограничением 20 минут и завершился раньше, чем ECS переключил задачи, поэтому момент перехода версии записан при следующем успешном выпуске — исправляющем выпуске `5919afc` в задании 4 (рисунки 4.8–4.9 и журнал [`evidence/watch-fix-release.log`](evidence/watch-fix-release.log)). Выпуск устроен одинаково, отличается только коммит.

> **Почему конвейеру не нужны ключи доступа AWS?**

Job получает от GitHub подписанный токен OIDC (нужно разрешение `id-token: write`), в котором записано, какой репозиторий и какая ветка его запросили. STS проверяет подпись через зарегистрированный провайдер, сверяет `aud` и `sub` с условием доверия роли и выдаёт временные ключи роли на время job (не больше часа). Хранить в GitHub нечего: украденный токен быстро истекает, а запуск из другой ветки, форка или pull request роль не получит.

> **Что видел пользователь во время выпуска?**

Никаких ошибок и простоя: ECS сначала запускает 2 новые задачи, ждёт, пока целевая группа признает их `healthy`, и только потом отключает старые (draining 30 с). Около 76 секунд страницы отдавали обе версии — в подвале чередовались старая и новая версия и разные `Served by`, затем только новая (784 ответа при исправляющем выпуске, все 200). Сессия сохранялась, потому что она в DynamoDB, а не в задаче.

## Задание 4. Сломанный выпуск

### Коммит 1: не проходит тест

Коммит [`45b5ec7`](https://github.com/dumkaguv-cloud/timecapsule/commit/45b5ec7) «Register: read password confirmation field»: контроллер регистрации стал читать поле `password_confirm` вместо `password_confirmation`, которое отправляет форма. Синтаксис правильный, `php -l` и сборка проходят, но зарегистрироваться невозможно — подтверждение пароля всегда «не совпадает».

![Запуск, остановленный на тесте](screenshots/04-broken1-run.jpg)

*Рисунок 4.1. Run #3 для `45b5ec7`: `test` — `Failure`, `deploy` — пропущен (серый значок).*

![Журнал smoke-теста](screenshots/04-broken1-log.jpg)

*Рисунок 4.2. Журнал шага smoke-теста: `/health`, редирект, страницы проходят, `FAIL: POST /register returned 422`; в журнале контейнера — `POST /register` с кодом 422.*

Правка отменена коммитом `918b850` (revert). Этот коммит прошёл тест, но выпускать его отдельно не понадобилось: следующий push принёс его вместе с коммитом 2.

### Коммит 2: тесты проходят, `/health` в AWS — нет

Коммит [`d943f39`](https://github.com/dumkaguv-cloud/timecapsule/commit/d943f39) «Health: require MAIL_FROM setting» имитирует частую ошибку — новый обязательный параметр, который добавили в тестовое окружение, но забыли в определение задачи. `/health` возвращает 500 с подсказкой `MAIL_FROM is not configured`, если параметр не задан. В smoke-тесте CI `MAIL_FROM` задан — тест зелёный; в `deploy/ecs/task-definition.json` его нет.

Что произошло (run [#4](https://github.com/dumkaguv-cloud/timecapsule/actions/runs/46166117287), время UTC):

1. `test` прошёл, `deploy` загрузил образ `d943f39` в ECR, зарегистрировал ревизию `timecapsule-dev-app:3`, задача схемы завершилась с кодом 0 (база доступна).
2. 16:40 — `update-service`: ECS запустил 2 задачи ревизии 3, они зарегистрировались в целевой группе, но `/health` отвечал 500 → `unhealthy` (`Health checks failed with these codes: [500]`). Балансировщик не отправлял им запросы пользователей; задачи ревизии 2 продолжали работать.
3. ECS останавливал неисправные задачи и запускал новые; после 4 неудачных задач при пороге 3 сработал circuit breaker: 16:45:45 — `deployment failed: tasks failed to start`, `rolling back to deployment …`, 16:46 — `deployment completed`, `has reached a steady state` (на ревизии 2).
4. Шаг конвейера увидел `rolloutState = FAILED` и основную ревизию `timecapsule-dev-app:2` вместо 3 и завершился ошибкой `Release d943f39 was NOT deployed: ECS deployment circuit breaker: tasks failed to start.. Service rolled back to timecapsule-dev-app:2.` Run — `Failure` за 7 мин 40 с.

![Запуск, упавший на выпуске](screenshots/04-broken2-run.jpg)

*Рисунок 4.3. Run #4 для `d943f39`: `test` — успех, `deploy (ECR + ECS)` — `Failure`.*

![Журнал шага выпуска](screenshots/04-broken2-log.jpg)

*Рисунок 4.4. Журнал шага «Deploy to ECS and wait for the result»: около 5 минут `rollout=IN_PROGRESS primary=timecapsule-dev-app:3`, затем `rollout=FAILED primary=timecapsule-dev-app:2` и ошибка «Release d943f39 was NOT deployed … rolled back to timecapsule-dev-app:2».*

![События сервиса в журнале конвейера](screenshots/04-broken2-events.jpg)

*Рисунок 4.5. Конец того же шага: конвейер выводит последние события сервиса — `has stopped 2 running tasks`, `deployment failed: tasks failed to start`, `rolling back to deployment`, `deregistered … targets`, `has begun draining connections`.*

![Развёртывание с откатом в консоли ECS](screenshots/04-ecs-rollback.png)

*Рисунок 4.6. Консоль ECS → сервис → Deployments: «Rollback. Service deployment rolled back because the circuit breaker threshold was exceeded», circuit breaker — `Triggered`, 4/3 неудачных задачи.*

![События сервиса в консоли ECS](screenshots/04-ecs-events.png)

*Рисунок 4.7. Консоль ECS → сервис → Events (UTC+2): задачи ревизии 3 `unhealthy … Health checks failed with these codes: [500]`, `has stopped 2 running tasks`, `deployment failed: tasks failed to start`, `rolling back to deployment`, `deployment completed`, `has reached a steady state`.*

Всё время выпуска на компьютере работал `10-watch.sh` через балансировщик ([`evidence/watch-broken-release.log`](evidence/watch-broken-release.log), 18:40–18:56 по UTC+2, то есть 16:40–16:56 UTC): 660 ответов подряд, все `200`, все с версией `01d353e`.

### Отмена правок и исправляющий выпуск

Коммит 2 отменён `git revert` → коммит `5919afc`, push в `main` → run [#5](https://github.com/dumkaguv-cloud/timecapsule/actions/runs/46167886046): `test` 1 мин 12 с, `deploy` 5 мин 7 с, `Success`. Отменённая правка коммита 1 (`918b850`) была выпущена ещё в образе `d943f39`, так что теперь в работе код без обеих поломок.

Перед push на компьютере запущен `10-watch.sh` через балансировщик (запрос `/health` примерно раз в секунду). Фрагмент журнала (UTC+2):

```text
time      code host             version
19:01:40  200  ip-10-16-0-216   01d353e
19:01:42  200  ip-10-16-0-216   01d353e
19:01:43  200  ip-10-16-0-93    5919afc     <- первая новая задача стала healthy
19:01:44  200  ip-10-16-0-93    5919afc
19:01:46  200  ip-10-16-1-254   01d353e     <- старые задачи ещё отвечают
...
19:02:58  200  ip-10-16-1-49    5919afc
19:02:59  200  ip-10-16-1-254   01d353e     <- последний ответ старой версии (draining 30 с)
19:03:01  200  ip-10-16-0-93    5919afc
19:03:03  200  ip-10-16-1-49    5919afc
```

Итог за 18:49:33–19:07:19: 784 ответа, все `200`; 563 — `01d353e`, 221 — `5919afc`. Около 76 секунд (19:01:43–19:02:59) отвечали обе версии вперемешку, после этого — только новая. Полный журнал — [`evidence/watch-fix-release.log`](evidence/watch-fix-release.log).

![Исправляющий выпуск](screenshots/04-fix-run.jpg)

*Рисунок 4.8. Run #5 для `5919afc` (revert коммита 2): `test` и `deploy` — успех, всего 6 мин 26 с.*

![Подвал после исправляющего выпуска](screenshots/04-fix-footer.jpg)

*Рисунок 4.9. Страница входа после выпуска: `Served by ip-10-16-0-93` (новая задача), `Version: 5919afc`, `Runtime: ECS Fargate`.*

> **Что видел пользователь в каждом случае?**

В первом случае — ничего нового: тест остановил конвейер до загрузки образа, в ECR и ECS ничего не изменилось, сайт продолжал работать на `01d353e`. Во втором случае — тоже только старую версию без ошибок: новые задачи не прошли `/health`, поэтому балансировщик не отправлял им запросы, а старые задачи не останавливались (`minimumHealthyPercent = 100`); после отката сервис остался на ревизии 2. Наблюдение подтвердило: 660 ответов, все 200 и `01d353e`.

> **Каким статусом завершился конвейер во втором случае и как понять, что версия не выпущена?**

Статусом `Failure` на шаге выпуска — потому что шаг проверяет не «сервис стабилен», а «основное развёртывание — наша ревизия и `rolloutState = COMPLETED»`. После отката сервис тоже стабилен, и с одной только проверкой стабильности (как `wait-for-service-stability` в issue #494) run был бы зелёным, хотя версия не выпущена. Понять это можно по `rolloutState = FAILED` и ревизии основного развёртывания в `describe-services`, по событиям сервиса `deployment failed` / `rolling back`, по вкладке Deployments («Rollback», circuit breaker `Triggered`) и по версии в подвале и в `/health` — она осталась прежней.

## Задание 5. Архитектура и решение

- Схема: [`docs/lab8/architecture.svg`](architecture.svg) (рисунок 0). По сравнению с ЛР7 серверы группы Auto Scaling заменены задачами Fargate, добавлены конвейер GitHub Actions с OIDC, ECR, кластер ECS, Parameter Store и CloudWatch Logs; база, S3, DynamoDB и фоновая работа ЛР7 (SNS → SQS → Lambda, EventBridge Scheduler) не изменились.
- Решение: [`docs/adr/0007-compute-platform.md`](../adr/0007-compute-platform.md). Сравнены группа Auto Scaling с AMI, ECS на Fargate, ECS на EC2 (и отвергнутые App Runner/Lambda). Выбран Fargate: по цене варианты почти равны (≈ 53–58 USD/мес без базы — основная часть приходится на балансировщик и публичные IPv4), а Fargate даёт выпуск из конвейера, автоматическую замену задач и откат без обслуживания ОС и AMI.

## Контрольные вопросы

**1. Как изменение кода проходит путь от `git push` до задачи, которая обслуживает запрос? Где этот путь может остановиться?**

`git push` в `main` запускает job `test`: проверка синтаксиса, `composer validate`, сборка образа с тегом-хэшем и smoke-тест с PostgreSQL. Затем job `deploy` получает временные ключи через OIDC, загружает этот же образ в ECR, регистрирует новую ревизию определения задачи, создаёт таблицы одноразовой задачей и вызывает `update-service`; ECS запускает новые задачи (скачивает образ, читает пароль из Parameter Store), регистрирует их в целевой группе, после двух успешных `/health` балансировщик начинает слать им запросы, а старые задачи отключаются. Остановиться путь может на тесте (как коммит 1), на OIDC (`sub` не совпал — так было при первом запуске), на push (тег уже есть), на задаче схемы, при старте задачи (`CannotPullContainerError`, нет доступа к секрету) или на `/health` — тогда circuit breaker откатывает сервис, а конвейер завершается ошибкой (коммит 2).

**2. Какую работу из ЛР2 и ЛР6 теперь выполняют ECS и конвейер, а что осталось за вами?**

В ЛР2 я вручную копировал код на сервер и перезапускал его, в ЛР6 — собирал AMI, создавал версию шаблона и запускал instance refresh. Теперь конвейер сам проверяет код и собирает и загружает образ, а ECS держит нужное число задач в двух зонах, заменяет упавшие, регистрирует их в балансировщике, выпускает версию без остановки и откатывает неисправную. За мной остались Dockerfile и состав образа, тесты (они решают, что считать сломанным), определение задачи (ресурсы, переменные, секреты), сеть и SG, роли IAM с минимальными правами, совместимость схемы базы между версиями, данные (RDS, S3, DynamoDB) и стоимость — включая выключение сервиса и балансировщика после занятия.

## Завершение работы

В конце занятия (17:11 UTC) ресурсы поставлены на паузу скриптом в CloudShell: сервис `timecapsule-dev-service` — `desired = 0` (последняя ревизия `timecapsule-dev-app:4` с образом `5919afc`), расписание `timecapsule-dev-open-capsules` и триггеры SQS Lambda-функций ЛР7 выключены, `bastion`, `app-server` и остальные экземпляры EC2 остановлены, база `timecapsule-dev-rds` остановлена.

Балансировщик `timecapsule-dev-alb` по заданию нужно удалять в конце каждого занятия. По решению владельца аккаунта он **оставлен до защиты** (≈ 0,027 USD/ч + 2 публичных IPv4 ≈ 0,01 USD/ч), чтобы показать выпуск по тому же адресу; удалить его можно скриптом `90-pause.sh`, создать заново — `06-alb.sh` (DNS-имя изменится). Группа Auto Scaling ЛР6 — `0 / 0 / 4`, экземпляров нет.

![Состояние после паузы](screenshots/05-pause.png)

*Рисунок 5.1. CloudShell после паузы: сервис ECS — 0 желаемых и 0 работающих задач, ALB `active`, расписание `DISABLED`, триггеры Lambda `Disabled`, экземпляры EC2 `stopped`, база `stopping`, группа Auto Scaling `0 0 4`.*

Перед защитой: запустить базу и дождаться `available` → `desired = 2` у сервиса → проверить `/health` через балансировщик; затем включить расписание и триггеры ЛР7. После защиты удалить все ресурсы с тегом `Project = timecapsule` через Tag Editor, репозиторий ECR с образами и роль `timecapsule-dev-github-deploy`, проверить Billing and Cost Management.
