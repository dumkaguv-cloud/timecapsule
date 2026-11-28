# Лабораторная работа №5

## Облачные базы данных. Amazon RDS

| Данные | Значение |
| --- | --- |
| ФИО | Дмитрий Головичихин |
| Группа | IA2403 |
| Специальность | Informatică aplicată |
| Уровень | Продвинутый, задания 1–12 |
| Приложение | TimeCapsule |
| Репозиторий | [dumkaguv-cloud/timecapsule](https://github.com/dumkaguv-cloud/timecapsule) |
| Регион | eu-central-1 (Frankfurt) |

Все подключения к базам выполнены с `app-server` (VPC ЛР3), терминал открыт через AWS Systems Manager → Session Manager. CloudShell использовался только для команд управления AWS (`aws rds ...`, `aws iam ...`), не для подключения к базам. Пароли хранятся в `~/.pgpass` на сервере и в отчёт не попали.

### Ограничения бесплатного плана AWS

Аккаунт работает на Free plan, и это повлияло на два параметра:

| Требование задания | Что сделано | Причина |
| --- | --- | --- |
| Резервные копии 7 дней | 1 день | `FreeTierRestrictionError: The specified backup retention period exceeds the maximum available to free tier customers` |
| Реплика и копия одновременно с другими базами | Базы создавались по очереди: не больше двух экземпляров сразу | `InstanceQuotaExceeded: You reached the maximum number of instances available with free plan accounts` |

Имя `lab5-db-subnets` было занято старой группой подсетей из первой попытки, поэтому учебная группа называется `lab5-db-subnets-lr3`.

# Часть 1. Базовый уровень

## Задание 1. Размещение и доступ к базе

Группа подсетей `lab5-db-subnets-lr3` включает приватные подсети ЛР3 `timecapsule-dev-private-a` (`eu-central-1a`, `10.16.10.0/24`) и `timecapsule-dev-private-b` (`eu-central-1b`, `10.16.11.0/24`) в `timecapsule-dev-vpc`.

![Группа подсетей lab5-db-subnets-lr3](screenshots/01-subnet-group.png)

*Рисунок 1.1. Группа подсетей учебной базы: две приватные подсети ЛР3 в разных зонах.*

Созданы две Security Group:

| SG | Правило | Кому назначена |
| --- | --- | --- |
| `lab5-web-sg` (`sg-04d1a90f8c6651d7e`) | входящих правил нет, только исходящие | `app-server` (вторая SG вместе с `timecapsule-dev-web-sg`) |
| `lab5-rds-sg` (`sg-0f16a4661f7748133`) | TCP 5432 только от `lab5-web-sg` | `lab5-db`, реплика и восстановленная копия |

![Входящее правило lab5-rds-sg](screenshots/01-rds-sg.png)

*Рисунок 1.2. Единственное входящее правило базы: PostgreSQL/TCP 5432 с источником `lab5-web-sg`.*

**Почему удобнее SG источника, а не IP?** IP сервера меняется при пересоздании или замене экземпляра, а членство в SG остаётся. Правило «от `lab5-web-sg`» автоматически распространяется на любой сервер с этой группой и не пропускает остальных, даже если они в той же подсети.

**Зачем две подсети, если база в одной зоне?** RDS требует, чтобы группа подсетей покрывала минимум две зоны: туда можно поместить реплику, резерв Multi-AZ или восстановленную копию. В задании 4 реплика как раз создана во второй зоне `eu-central-1b`.

## Задание 2. База RDS

`lab5-db`: PostgreSQL 18.3 (последняя версия по умолчанию), `db.t4g.micro`, `gp3` 20 ГиБ без автоувеличения, пользователь `dbadmin`, база `lab5`, `eu-central-1a`, Single-AZ, без публичного доступа, `lab5-rds-sg`, шифрование хранилища и deletion protection включены, резервные копии — 1 день (ограничение Free plan, см. выше). Создана командой `aws rds create-db-instance` с этими параметрами; статус `available` подтверждён `describe-db-instances`:

```text
available  lab5-db.cdyoa62yi185.eu-central-1.rds.amazonaws.com  eu-central-1a  1  True  True  False
           (endpoint, зона, срок бэкапов, DeletionProtection, StorageEncrypted, PubliclyAccessible)
```

**Как убедиться, что база принимает подключения только с нужного сервера?** Проверить три вещи: `Publicly accessible: No` (у endpoint только приватный адрес), правило SG только от `lab5-web-sg` (рисунок 1.2) и попытка подключения с сервера без этой SG. С `bastion` (у него нет `lab5-web-sg`) подключение к порту 5432 не устанавливается:

```text
$ ssh bastion 'timeout 5 bash -c "</dev/tcp/lab5-db.cdyoa62yi185.eu-central-1.rds.amazonaws.com/5432" && echo open || echo "timeout/closed (exit $?)"'
ip-10-16-1-161.eu-central-1.compute.internal
timeout/closed (exit 124)
```

С `app-server` (у него есть `lab5-web-sg`) подключение проходит (рисунок 3.1).

**Почему `eu-central-1a`?** Там же работает `app-server`: запросы не пересекают зоны, это быстрее и без платы за межзонный трафик. Вторая зона остаётся для реплики.

**От чего защищает deletion protection?** От удаления экземпляра RDS (консолью, CLI, по ошибке). Не защищает от `DELETE`/`DROP` внутри базы — от этого спасают резервные копии и восстановление на момент времени (задание 5).

## Задание 3. Подключение к базе

С `app-server` под `dbadmin`: `SELECT version()`, `\conninfo`, создание таблицы `notes`, вставка и чтение строк, затем разрешение имени endpoint.

![psql с app-server к lab5-db](screenshots/03-psql-app-server.png)

*Рисунок 3.1. Подключение по TLS 1.3 к `lab5-db` (адрес `10.16.10.10`), PostgreSQL 18.3, таблица `notes` с тремя строками; `dig` на сервере возвращает `10.16.10.10`. Клиент `psql` 16 предупреждает о разнице версий, команды выполняются.*

Разрешение того же имени на моём компьютере:

```text
PS> Resolve-DnsName lab5-db.cdyoa62yi185.eu-central-1.rds.amazonaws.com -Type A
Name                                                Type IPAddress
lab5-db.cdyoa62yi185.eu-central-1.rds.amazonaws.com    A 10.16.10.10
```

Публичный DNS отдаёт тот же приватный адрес `10.16.10.10`, но из интернета он недоступен: маршрута в VPC нет, а публичного адреса у базы нет.

## Задание 4. Реплика для чтения

`lab5-db-replica`: `db.t4g.micro`, `eu-central-1b`, без публичного доступа, `lab5-rds-sg`, создана `aws rds create-db-instance-read-replica`.

![pg_is_in_recovery, отказ INSERT, строка fourth на реплике](screenshots/04-replica-sql.png)

*Рисунок 4.1. На реплике `pg_is_in_recovery() = t`, видны три строки, `INSERT` даёт `cannot execute INSERT in a read-only transaction`; на основной базе `f` и `INSERT 0 1` (`fourth`); затем строка `fourth` появилась на реплике.*

![Метрика ReplicaLag](screenshots/04-replica-lag.png)

*Рисунок 4.2. `ReplicaLag` реплики в CloudWatch (максимум за минуту): несколько минут после создания реплика догоняла основную базу, затем отставание упало до 0 секунд.*

**Почему `INSERT` на реплике не выполнился?** Реплика работает в режиме восстановления (`pg_is_in_recovery() = t`) и только применяет журнал изменений основной базы; любая запись в неё запрещена.

**Чем реплика для чтения отличается от резерва Multi-AZ?** У реплики свой endpoint, она обслуживает чтение и обновляется асинхронно (есть `ReplicaLag`). Резерв Multi-AZ не принимает запросы, обновляется синхронно и нужен только для автоматического переключения при отказе основной базы.

## Задание 5. Восстановление после ошибки

| Шаг | Результат |
| --- | --- |
| Время до ошибки, `SELECT now() AT TIME ZONE 'UTC'` | `2026-11-26 18:07:07.220352` |
| `DELETE FROM notes` на основной базе | `DELETE 4` в `18:07:42 UTC` |
| Таблица на реплике | `0 rows` |
| Реплика | удалена (`aws rds delete-db-instance ... --skip-final-snapshot`) |
| `Latest restore time` | сначала `18:02:53 UTC` (раньше нужной точки), через несколько минут `18:07:54 UTC` |
| Восстановление | `lab5-db-restore` на `2026-11-26 18:07:07 UTC` (в форме консоли `20:07:07 UTC+2:00`), `db.t4g.micro`, Single-AZ, `lab5-db-subnets-lr3`, `lab5-rds-sg`, без публичного доступа и без deletion protection |
| Строки в копии | `first`, `second`, `third`, `fourth` — 4 строки; в основной базе 0 |

![DELETE на основной базе и пустая реплика](screenshots/05-delete-and-replica.png)

*Рисунок 5.1. Время `18:07:07 UTC` записано до ошибки; `DELETE 4` на основной базе; на реплике после этого `0 rows`.*

![Форма Restore to point in time](screenshots/05-restore-form.png)

*Рисунок 5.2. Форма восстановления: `Latest restorable time` 20:07:54, выбрано `Custom date and time` 2026/11/26 20:07:07 (UTC+2:00) — это 18:07:07 UTC. Остальные параметры копии заданы в `aws rds restore-db-instance-to-point-in-time` с тем же временем `2026-11-26T18:07:07Z`.*

![Четыре строки в восстановленной копии](screenshots/05-restored-notes.png)

*Рисунок 5.3. В основной базе 0 строк, в `lab5-db-restore` (`10.16.10.57`) все 4 строки на момент до `DELETE`.*

**Почему реплика не спасла данные?** Реплика повторяет все изменения основной базы, включая ошибочный `DELETE`, поэтому через секунды на ней тоже 0 строк. Она защищает от отказа сервера, но не от ошибки в данных.

**Почему восстановление создаёт новую базу?** RDS берёт ежедневный снимок и применяет журнал транзакций до выбранной секунды в новом экземпляре. Исходная база продолжает работать, и можно сравнить данные, перенести нужные строки или переключить приложение на копию — откат «на месте» стёр бы всё, что записали после выбранного момента.

### Завершение части 1

`lab5-db-replica`, `lab5-db-restore` и `lab5-db` удалены без финального снимка (`--skip-final-snapshot --delete-automated-backups`; у `lab5-db` перед этим выключена deletion protection). Это было необходимо и из-за лимита Free plan: иначе не создать базу приложения. Группа подсетей `lab5-db-subnets-lr3` и SG `lab5-rds-sg`, `lab5-web-sg` оставлены по решению владельца аккаунта: они бесплатны и сохраняют настроенный контур доступа.

# Часть 2. Продвинутый уровень

| Ресурс | Имя | Параметры |
| --- | --- | --- |
| SG базы | `timecapsule-dev-rds-sg` (`sg-0df1450bca0e556a5`) | входящий TCP 5432 только от `timecapsule-dev-web-sg` (SG `app-server`) |
| Группа подсетей | `timecapsule-dev-db-subnets` | `timecapsule-dev-private-a` + `timecapsule-dev-private-b` |
| База | `timecapsule-dev-rds` | PostgreSQL 18.3, `db.t4g.micro`, gp3 20 ГиБ, `eu-central-1a`, Single-AZ, без публичного доступа, шифрование, deletion protection, бэкапы 1 день, без `Initial database name` |
| Политика | `timecapsule-dev-rds-stop` | только `rds:StopDBInstance` на `arn:aws:rds:eu-central-1:<account>:db:timecapsule-dev-rds` |
| Роль | `timecapsule-dev-scheduler-role` | доверие только `scheduler.amazonaws.com` (с условием `aws:SourceAccount`) |
| Расписание | `timecapsule-dev-rds-nightly-stop` | `cron(0 23 * * ? *)`, `Europe/Chisinau`, Flexible time window `Off`, цель `RDS StopDBInstance` |

Всем ресурсам, кроме расписания, заданы теги `Project=timecapsule`, `Environment=dev`, `Owner=dumkaguv`, `Lab=lab5`, `Name=<имя>`.

## Задание 6. База приложения

![Connectivity & security базы приложения](screenshots/06-app-rds-connectivity.png)

*Рисунок 6.1. `timecapsule-dev-rds`: endpoint, `eu-central-1a`, VPC ЛР3, группа подсетей `timecapsule-dev-db-subnets`, SG `timecapsule-dev-rds-sg`, `Publicly accessible: No`.*

**Что выбрал бы иначе для рабочей системы?** Multi-AZ (резерв во второй зоне с автоматическим переключением), срок хранения бэкапов 7–35 дней (на учебном аккаунте Free plan разрешает только 1 день), класс не burstable (`db.m7g`/`db.r7g`) с автоувеличением хранилища, Performance Insights и Enhanced Monitoring, отдельную группу параметров, окно обслуживания в часы минимальной нагрузки, пароль `dbadmin` в Secrets Manager с ротацией. Всё это стоит денег и не нужно для учебной базы, которая работает несколько часов в день.

## Задание 7. Ночная остановка базы

Политика `timecapsule-dev-rds-stop`:

```json
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":"rds:StopDBInstance",
  "Resource":"arn:aws:rds:eu-central-1:<account>:db:timecapsule-dev-rds"}]}
```

Политика доверия роли `timecapsule-dev-scheduler-role`:

```json
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"scheduler.amazonaws.com"},
  "Action":"sts:AssumeRole","Condition":{"StringEquals":{"aws:SourceAccount":"<account>"}}}]}
```

Для проверки расписание сначала создано на ближайшее время: `cron(41 20 * * ? *)`, `Europe/Chisinau`, Flexible time window `Off`, цель `arn:aws:scheduler:::aws-sdk:rds:stopDBInstance` (в консоли — `All APIs` → `Amazon RDS` → `StopDBInstance`) с входом `{"DbInstanceIdentifier": "timecapsule-dev-rds"}`, роль `timecapsule-dev-scheduler-role`.

![Тестовое расписание 20:41](screenshots/07-schedule-test.png)

*Рисунок 7.1. Расписание `timecapsule-dev-rds-nightly-stop`: `Enabled`, часовой пояс `Europe/Chisinau`, cron `41 20 * * ? *`.*

![База перешла в stopping в 20:41](screenshots/07-schedule-fired.png)

*Рисунок 7.2. Опрос статуса базы: до 20:41:24 `available`, в 20:41:45 — `stopping`. Расписание сработало точно в срок.*

![Событие DB instance stopped в Logs & events](screenshots/07-stopped-event.png)

*Рисунок 7.3. `Logs & events` базы: `DB instance stopped` в 20:46 — остановка, запущенная расписанием, завершилась.*

![Событие StopDBInstance в CloudTrail](screenshots/11-cloudtrail-details.png)

*Рисунок 7.4. CloudTrail → Event history: `StopDBInstance` в 20:41:43 (UTC+2), источник `rds.amazonaws.com`, ресурс `timecapsule-dev-rds`, без ошибки.*

![StopDBInstance в CloudTrail от роли расписания](screenshots/11-cloudtrail-stop.png)

*Рисунок 7.5. Запись того же события: вызов сделан ролью `timecapsule-dev-scheduler-role`, `userAgent` — `AmazonEventBridgeScheduler`, параметр `dBInstanceIdentifier: timecapsule-dev-rds`.*

После проверки выражение заменено на ежедневное `cron(0 23 * * ? *)`:

![Расписание на 23:00](screenshots/07-schedule-2300.png)

*Рисунок 7.6. Итоговое расписание: `ENABLED`, `cron(0 23 * * ? *)`, `Europe/Chisinau`, окно `OFF`, цель `rds:stopDBInstance` с `timecapsule-dev-rds`.*

**Зачем расписанию своя роль?** Расписание работает без меня, когда я не залогинен, и у сервиса нет моих учётных данных. Scheduler берёт на себя роль, которой разрешил это я, — это явное, проверяемое (CloudTrail показывает роль) и отзываемое разрешение. Мои права администратора сервису не передаются.

**Почему роль может остановить только одну базу?** Принцип наименьших привилегий: политика разрешает одно действие `rds:StopDBInstance` и один ARN `timecapsule-dev-rds`. Даже если расписание настроят с ошибкой или кто-то изменит его вход, остановить другую базу, удалить или изменить эту роль не сможет.

## Задание 8. Пользователь и база данных

Подключение с `app-server` под `dbadmin` к служебной базе `postgres`:

```sql
CREATE USER timecapsule;
GRANT timecapsule TO dbadmin;
CREATE DATABASE timecapsule OWNER timecapsule;
```

Пароль пользователю `timecapsule` задан равным `DB_PASSWORD` из `/var/www/timecapsule/.env` — так `.env` менять не пришлось. Вместо интерактивного `\password` он передан из файла переменной `psql` (`ALTER USER timecapsule PASSWORD :'pw'`), чтобы значение не появилось ни на экране, ни в истории.

![Пользователь и база timecapsule](screenshots/08-user-database.png)

*Рисунок 8.1. Подключение под `timecapsule` к базе `timecapsule` по TLS 1.3; владелец базы — `timecapsule`; `dbadmin` входит в роль `timecapsule`; `timecapsule` не суперпользователь.*

**Почему приложению нужен отдельный пользователь, а не `dbadmin`?** Наименьшие привилегии: приложение владеет только своей базой и не может создавать роли, другие базы или менять настройки. Если пароль из `.env` утечёт или в коде найдут SQL-инъекцию, ущерб ограничен одной базой. Пароль приложения можно сменить, не трогая административный.

## Задание 9. Перенос данных

С `app-server` (приложение в это время не открывалось):

```bash
pg_dump -h db.timecapsule.internal -U timecapsule -d timecapsule --no-owner --no-privileges -f timecapsule.sql
psql -h timecapsule-dev-rds.cdyoa62yi185.eu-central-1.rds.amazonaws.com -U timecapsule -d timecapsule -f timecapsule.sql
```

![pg_dump с db-server и загрузка в RDS](screenshots/09-dump-load.png)

*Рисунок 9.1. `db.timecapsule.internal` ещё указывает на `db-server` (`10.16.10.208`); дамп 11 389 байт снят и загружен в RDS без ошибок (последняя команда — `setval`).*

![Количество строк в обеих базах и удаление дампа](screenshots/09-row-counts.png)

*Рисунок 9.2. И в `db-server`, и в `timecapsule-dev-rds`: `users = 6`, `capsules = 7`. Файл `timecapsule.sql` удалён — в нём хеши паролей.*

## Задание 10. Переключение приложения

Запись `db` в приватной зоне `timecapsule.internal` заменена одним пакетом изменений Route 53 (`DELETE` A `10.16.10.208` + `CREATE` CNAME на endpoint RDS, TTL 60). Так в DNS не было промежутка, когда имени нет и отрицательный ответ мог бы закэшироваться.

```text
$ aws route53 list-resource-record-sets ... (db.timecapsule.internal.)
CNAME   60   timecapsule-dev-rds.cdyoa62yi185.eu-central-1.rds.amazonaws.com
```

PHP (`pdo_pgsql`) по умолчанию использует `sslmode=prefer` и сам включает TLS; RDS for PostgreSQL 18 принимает только зашифрованные соединения (`rds.force_ssl=1`), поэтому `/health` = `ok` уже подтверждает шифрование. Перезапуск не потребовался: `.env` не менялся.

![CNAME, health ok](screenshots/10-dns-health.png)

*Рисунок 10.1. `DB_HOST` по-прежнему `db.timecapsule.internal`; `dig` на сервере: CNAME → endpoint RDS → `10.16.10.62`; `/health` → `200 OK`, `db: ok`.*

![Новая капсула в приложении](screenshots/10-app-capsules.jpg)

*Рисунок 10.2. Капсула «ЛР5: первая капсула в RDS» создана через приложение после переключения.*

![Новая капсула в таблице capsules в RDS](screenshots/10-capsule-rds.png)

*Рисунок 10.3. Капсула №9 найдена в таблице `capsules` базы `timecapsule-dev-rds`.*

`db-server` остановлен:

![db-server в состоянии Stopped](screenshots/10-db-server-stopped.png)

*Рисунок 10.4. `timecapsule-dev-db` — `Stopped`, `app-server` и `bastion` работают.*

![Приложение работает без db-server](screenshots/10-app-without-db-server.jpg)

*Рисунок 10.5. При остановленном `db-server` приложение открывает капсулу №9: все данные идут из RDS.*

По заданию после проверки `db-server` нужно удалить. Владелец аккаунта решил пока оставить его остановленным как резервную копию данных ЛР3. Работа остановленного экземпляра не оплачивается, плата идёт только за его EBS-том.

**Почему не пришлось менять `DB_HOST`?** Приложение обращается к имени `db.timecapsule.internal`, а не к адресу. Поменялась только DNS-запись — с A на `db-server` на CNAME на endpoint RDS, — и приложение при следующем подключении попало в новую базу.

**Какие обязанности перешли к AWS, а какие остались?** К AWS перешли: установка и обновление PostgreSQL и ОС (в окно обслуживания), автоматические резервные копии и восстановление на момент времени, замена отказавшего оборудования, мониторинг экземпляра, шифрование хранилища. За мной остались: схема и данные, пользователи и права в базе, сетевой доступ (SG, подсети), выбор класса и размера, расписание остановки и контроль расходов, проверка восстановления и доступность приложения.

## Задание 11. Обслуживание базы

**Остановка.** Базу остановило расписание в 20:41 (задание 7). Пока она останавливалась и была остановлена, приложение отвечало ошибкой подключения к базе:

![health 500 при остановленной базе](screenshots/11-stopped-health.png)

*Рисунок 11.1. `/health` → `500 Internal Server Error`, `db: error` — база останавливается.*

![Страница приложения при остановленной базе](screenshots/11-stopped-app.jpg)

*Рисунок 11.2. Главная страница: «500 Something went wrong. Cannot connect to the database».*

**Запуск.** Повторный вызов `StopDBInstance` для уже остановленной базы — то же, что сделало бы расписание, — завершается ошибкой, затем база запущена:

![InvalidDBInstanceState и запуск базы](screenshots/11-stop-error-start.png)

*Рисунок 11.3. `InvalidDBInstanceState: Instance timecapsule-dev-rds is not in available state`; `start-db-instance` → `starting`.*

**Перезагрузка.** После запуска (`available` в 20:50:30, endpoint не изменился) база перезагружена, а на `app-server` каждые 2 секунды опрашивался `/health`:

![health во время перезагрузки](screenshots/11-reboot-health.png)

*Рисунок 11.4. До перезагрузки CNAME указывает на тот же endpoint и `10.16.10.62`, `/health` = `ok`. Во время перезагрузки 5 ответов `500` (20:51:09–20:51:17), с 20:51:19 снова `200`: простой около 10 секунд.*

![События базы в Logs & events](screenshots/11-events.png)

*Рисунок 11.5. `Logs & events`: создание и первый бэкап, смена пароля, `DB instance stopped` (20:46), восстановление после остановки и `DB instance started` (20:48), `DB instance shutdown` / `restarted` (20:51 — перезагрузка).*

**Что показывал `/health` во время перезагрузки?** Около 10 секунд — `500` с `db: error` (подключиться нельзя), затем снова `200 ok`. Приложение само восстановилось: PHP открывает новое соединение на каждый запрос.

**Изменился ли endpoint после остановки и запуска?** Нет: имя `timecapsule-dev-rds.cdyoa62yi185.eu-central-1.rds.amazonaws.com` и адрес `10.16.10.62` остались прежними. Даже если бы изменился IP, приложение его не хранит — оно обращается к CNAME.

**Какую ошибку получает расписание, если база уже остановлена?** `InvalidDBInstanceState` («not in available state», рисунок 11.3). Ничего не ломается, но вызов считается неудачным; у Scheduler нет истории запусков, такие ошибки видны только в CloudTrail.

## Задание 12. Архитектура и решение

![Архитектура TimeCapsule после ЛР5](architecture.svg)

*Рисунок 12.1. `app-server` в `public-a` обращается к `timecapsule-dev-rds` в `private-a` по имени `db.timecapsule.internal` (CNAME на endpoint); `db-server` остановлен; EventBridge Scheduler от имени `timecapsule-dev-scheduler-role` каждый вечер вызывает `StopDBInstance`; вложения остаются в S3.*

Решение записано в [ADR-0004](../adr/0004-database-hosting.md): сравнение PostgreSQL на EC2, RDS Single-AZ, RDS Multi-AZ и Aurora, выбор RDS Single-AZ и последствия — частота бэкапов и возможная потеря данных, стоимость и что происходит после 7 дней остановки, как приложение находит базу и что будет при отказе `eu-central-1a`.

## Завершение работы

- Учебные базы части 1 удалены; группа подсетей `lab5-db-subnets-lr3` и SG `lab5-rds-sg`, `lab5-web-sg` оставлены по решению владельца аккаунта.
- `timecapsule-dev-rds` остановлена (`aws rds stop-db-instance`); каждый вечер её снова остановит расписание, если AWS запустит её через 7 дней.
- `app-server`, `bastion` и `db-server` остановлены.
- Для терминала на `app-server` к роли `timecapsule-dev-app-role` добавлена управляемая политика `AmazonSSMManagedInstanceCore` (Session Manager без открытия входящих портов).

## Ответы для защиты

1. **Как проходит запрос от браузера до базы?** Браузер → Elastic IP `app-server` по HTTP/80 (Security Group `timecapsule-dev-web-sg` пропускает 80) → nginx → PHP-FPM. Приложение проверяет сессию пользователя, затем резолвит `db.timecapsule.internal` через DNS VPC: приватная зона Route 53 (видна только внутри VPC) возвращает CNAME → endpoint RDS → приватный IP `10.16.10.62`. Соединение TCP 5432 проходит маршрутизацию внутри VPC (`local`), SG базы `timecapsule-dev-rds-sg` пропускает его только потому, что источник — в `timecapsule-dev-web-sg`. Дальше TLS (RDS требует шифрование) и проверка пароля пользователя `timecapsule`; права в PostgreSQL ограничены его базой.
2. **Чем репликация отличается от резервного копирования?** Реплика — живая копия, которая сразу повторяет все изменения, включая ошибки: после `DELETE` на реплике тоже 0 строк (задание 5). Она помогает читать нагрузку и пережить отказ сервера. Резервная копия — снимок и журнал за прошлое; из неё можно вернуться на момент до ошибки (восстановлены 4 строки), но это новый экземпляр и минуты на восстановление.
3. **Как пережить отказ зоны `eu-central-1a` и сколько это стоит?** Включить Multi-AZ: синхронный резерв в `eu-central-1b` (подсеть `private-b` уже в группе подсетей), автоматическое переключение за 1–2 минуты при том же endpoint. Цена — примерно вдвое дороже экземпляр и хранилище (≈ $0,038/ч вместо $0,019/ч и ≈ $5,2 вместо $2,6 в месяц за хранилище). Плюс второй `app-server` в `public-b` за балансировщиком, иначе отказ зоны всё равно уронит приложение. Без Multi-AZ — ручное восстановление из бэкапа во вторую зону и смена CNAME: дешевле, но простой и потеря до ~5 минут данных.
4. **Как решена проблема автоматического запуска через 7 дней?** Расписанием EventBridge Scheduler `cron(0 23 * * ? *)` в `Europe/Chisinau`: каждый вечер вызывается `StopDBInstance`. Если AWS через 7 дней запустит базу, в тот же вечер она снова будет остановлена. Если база уже остановлена, вызов просто вернёт `InvalidDBInstanceState`.
