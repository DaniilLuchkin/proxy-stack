# proxy-stack

Личный прокси для Telegram (MTProto FakeTLS + WEB-прокси Telegram) и VPN (VLESS + Reality) на своём сервере, со сменой порта, домена и IP одной командой. По желанию: Telegram-бот для друзей и семьи и наблюдатель, который перезапускает сервер при поломке. [English version](README.md).

## Что получится

| Проект | Компоненты | Ссылка |
|---|---|---|
| Прокси | mtg (MTProto, FakeTLS); официальный WEB-прокси (tproxy-server + MTProxy) | `tg://proxy?...`, `tg://webproxy?...` |
| VPN | Xray, VLESS + Reality | `vless://...` |

Всё работает на порту 443 за маршрутизатором по SNI; на каждом домене — небольшой сайт-заглушка с настоящим сертификатом Let's Encrypt.

Два варианта:

| Уровень | Серверы | Что делает |
|---|---|---|
| 1 | один маленький сервер (Oracle `VM.Standard.E2.1.Micro`) | прокси + VPN |
| 2 | то же + второй сервер (Oracle `VM.Standard.A1.Flex`, ARM) | второй сервер следит за первым: перезагружает, запускает, если остановлен, меняет IP, пишет вам в Telegram |

Оба уровня укладываются в бесплатные ресурсы Oracle Cloud Always Free (ниже). Серверную часть может сделать ваш ИИ-агент (любой, который умеет выполнять команды по SSH); аккаунты и ключи — вы.

## Бесплатный сервер: Oracle Cloud Always Free

Факты ниже — цитаты с официальных страниц Oracle (проверено 20.12.2026). Что там не подтверждено, помечено **не проверено**.

| Вопрос | Ответ | Источник |
|---|---|---|
| Что бесплатно | «All Oracle Cloud Infrastructure accounts (whether free or paid) have a set of resources that are free of charge in the home region of the tenancy, for the life of the account» — набор ресурсов бесплатен в домашнем регионе, пока существует аккаунт, в том числе платный. | [Always Free Resources][af] |
| Маленькие серверы AMD | «up to two Always Free VM instances using the VM.Standard.E2.1.Micro shape»: до двух; 1/8 OCPU (с возможностью кратко брать больше), 1 GB памяти, один публичный IP, «up to 50 Mbps» в интернет | [Always Free Resources][af] |
| Серверы ARM | VM.Standard.A1.Flex: «the first 1,500 OCPU hours and 9,000 GB hours per month for free … equivalent to 2 OCPUs and 12 GB of memory»; один или два сервера | [Always Free Resources][af] |
| Диск | «a total of 200 GB of Block Volume storage» — загрузочные и дополнительные диски вместе; загрузочный диск не меньше 47–50 GB, то есть максимум около четырёх серверов | [Always Free Resources][af] |
| Трафик | «10 TB per month of outbound data» — 10 TB исходящего в месяц | [Always Free Resources][af] |
| Регион | Бесплатные серверы создаются **только в домашнем регионе**. «During sign-up, choose the home region carefully.» Сменить его потом нельзя: «Oracle assigns your home region and you can't change it.» | [Free Tier][ft], [Managing Regions][mr] |
| Банковская карта | «For security purposes, most users need a mobile phone number and a credit card to create an account. Your credit card will not be charged unless you upgrade your account» — нужны телефон и кредитная карта; списаний нет, пока не перейти на платный аккаунт. Не принимаются: «debit cards with a PIN or virtual, single-use, or prepaid cards» — дебетовые с PIN, виртуальные, одноразовые, предоплаченные. Возможна временная блокировка суммы (authorization hold), банк снимает её за 3–5 дней. | [Free Tier][ft], [FAQ][faq] |
| Без карты? | Oracle пишет «most users» (большинству) нужна карта; как зарегистрироваться без неё, не описано. Что это возможно — **не проверено**. | — |
| Ограничения | «One Oracle Cloud Free Trial or Always Free account is permitted per person» — один аккаунт на человека. Free Trial «not available to individual customer accounts in Brazil». | [FAQ][faq] |
| Пробный период | US$300 на 30 дней сверх Always Free. После него платные ресурсы удаляются, бесплатные остаются. Если на конец пробного периода ARM-серверов больше 2 OCPU / 12 GB, все A1 отключаются и через 30 дней удаляются. | [Free Tier][ft], [FAQ][faq] |
| «Out of host capacity» | «a temporary lack of Always Free shapes in your home region» — временно нет мощностей: попробовать другую зону доступности или позже; переход на Pay As You Go даёт доступ к большему. | [Always Free Resources][af], [FAQ][faq] |
| Простаивающие серверы | «Idle Always Free compute instances may be reclaimed by Oracle» — если 7 дней загрузка CPU (95-й перцентиль), сети и (только A1) памяти ниже 20%. Действует ли это после перехода на Pay As You Go — **не проверено**. | [Always Free Resources][af] |
| Порт 25 | Исходящая почта через TCP 25 по умолчанию закрыта (465/587 работают). | [Always Free Resources][af] |

**Pay As You Go (PAYG) — что это значит.** Перейти можно в любой момент в консоли (ссылка Upgrade). «Oracle doesn't charge for Always Free resources after you upgrade, and will only charge you for resource usage above the Always Free limits» — бесплатное остаётся бесплатным, оплачивается только то, что сверх лимитов. «There is no option to downgrade your account» — вернуться обратно нельзя. «No minimums and no prepayment are required» — минимального платежа и предоплаты нет. Чем грозит: всё, что создано сверх бесплатных лимитов (диск больше, ядер ARM больше, платный тип сервера, третий Micro), списывается с карты. Обычно переходят, чтобы обойти «out of host capacity» для ARM; этому проекту это не нужно. Oracle советует ограничивать расход квотами компартментов (compartment quotas). Источники: [Always Free Resources][af], [FAQ][faq], [Free Tier][ft].

**Какой регион.** Выбирается один раз, при регистрации. Практический совет (**не от Oracle**): регион ближе к пользователям, но за пределами их страны; узнайте, доступны ли подсети Oracle этого региона оттуда, где ваши пользователи; в регионах с несколькими зонами доступности больше шансов при нехватке мощностей (A1 создаётся в любой зоне, Micro — только в одной).

[af]: https://docs.oracle.com/en-us/iaas/Content/FreeTier/freetier_topic-Always_Free_Resources.htm
[ft]: https://docs.oracle.com/en-us/iaas/Content/FreeTier/freetier.htm
[faq]: https://www.oracle.com/cloud/free/faq/
[mr]: https://docs.oracle.com/en-us/iaas/Content/Identity/regions/managingregions.htm

## Что вы делаете руками

1. **Аккаунт Oracle.** Регистрация на oracle.com/cloud/free: почта, телефон, кредитная карта; внимательно выберите домашний регион.
2. **Серверы.** В консоли: Compute → Instances → Create. Образ Ubuntu 24.04; тип `VM.Standard.E2.1.Micro` (уровень 1). Уровень 2: ещё один, `VM.Standard.A1.Flex`, 1 OCPU / 6 GB с запасом. Добавьте свой публичный SSH-ключ; запишите публичный IP каждого сервера.
3. **Порты.** Networking → Virtual cloud networks → ваша VCN → подсеть → Security List: разрешить TCP 80 и 443 из `0.0.0.0/0` (и 2053, 2083, 2087, 2096, 8443, если нужна смена порта).
4. **Домены.** На duckdns.org войти и создать 5–10 поддоменов; скопировать токен. (Или свой домен в Cloudflare с API-токеном.)
5. **Telegram-бот** (по желанию). В Telegram: @BotFather → `/newbot` → скопировать токен. Свой числовой id: @userinfobot.
6. **API-ключ Oracle** (уровень 2 и смена IP). Профиль → My profile → API keys → Add API key → скачать приватный ключ; скопировать показанную конфигурацию (tenancy OCID, user OCID, fingerprint, region). Ещё скопировать OCID Micro-сервера и OCID его компартмента (страница сервера).
7. **По желанию:** ключ OpenRouter (разбор жалоб в боте), почтовый ящик с паролем приложения (ссылки по почте).

Ключи и токены храните в файлах с правами 600 на серверах. Не вставляйте их в чат с ИИ-агентом: положите на сервер сами (например, `nano /root/duckdns.token`, потом `chmod 600`) и сообщите агенту путь к файлу.

## Уровень 1: один сервер, настраивает ваш ИИ-агент

Дайте агенту SSH-доступ к Micro-серверу, положите токен DuckDNS в `/root/duckdns.token` (`chmod 600`) и отправьте ему этот текст (заполните угловые скобки):

```text
Настрой на моём сервере личный прокси для Telegram и VPN с помощью proxy-stack
(https://github.com/DaniilLuchkin/proxy-stack, сначала прочитай README.ru.md).

Сервер: ssh ubuntu@<IP_СЕРВЕРА> -i <ПУТЬ_К_SSH_КЛЮЧУ> (Ubuntu 24.04, Oracle E2.1.Micro).
Домены (DuckDNS): <a1.duckdns.org a2.duckdns.org a3.duckdns.org a4.duckdns.org a5.duckdns.org>
Токен DNS уже лежит на сервере в /root/duckdns.token (chmod 600). Не выводи его.

Шаги:
1. Проверь ОС, свободную память и что порты 80 и 443 доступны снаружи.
2. Установи без вопросов:
   curl -fsSL https://raw.githubusercontent.com/DaniilLuchkin/proxy-stack/main/install.sh | sudo bash -s -- \
     --yes --components all --dns duckdns --dns-token-file /root/duckdns.token --domains "<ДОМЕНЫ>"
3. Выполни `sudo proxyctl status` и `sudo proxyctl check`; исправь всё красное по README.ru.md
   (на образах Oracle Ubuntu порты в iptables открывает установщик; Security List — моя часть).
4. Пришли мне вывод `sudo proxyctl links`.
Правила: не клади токены и ключи в файлы в git, в сообщения и в командную строку; читай их из файлов.
Не меняй настройки SSH и ничего вне proxy-stack, не спросив меня.
```

Затем откройте ссылку `tg://proxy` / `https://t.me/proxy` в Telegram, а ссылку `vless://` импортируйте в приложение VPN (iPhone: Streisand, V2Box или Hiddify; Android: v2rayNG или Hiddify; компьютер: Hiddify). Для других людей настройте бота (ниже) и пригласите их.

## Уровень 2: два сервера, второй следит за первым

ARM-сервер проверяет Micro каждые 2 минуты (`tools/oci-watch`, таймер `proxy-watch.timer`): TCP-соединение с портом 443 и, по желанию, ответ сайта-заглушки по HTTPS. После 3 неудачных проверок подряд он действует через API Oracle, по одному шагу раз в 15 минут, пока Micro не заработает:

1. если Micro остановлен — `START`;
2. `SOFTRESET` (перезагрузка);
3. `RESET` (жёсткая перезагрузка);
4. при `WATCH_SWAP_IP=1` — новый публичный IP (Micro сам обновит DNS в течение минуты);
5. дальше снова `RESET`.

О каждом действии и о восстановлении приходит сообщение в Telegram (любой токен бота, ваш chat id) и, если настроена команда `mail`, письмо. С этого же сервера запускается смена IP (`tools/oci-ip-swap`, `tools/oci-vpn-ip`): сервер не может сам сменить свой единственный IP.

Сначала сделайте уровень 1. Затем положите на ARM-сервер, от root, с правами 600: приватный API-ключ Oracle (`/etc/proxy-watch/oci_api_key.pem`) и, для уведомлений, токен бота (`/etc/proxy-watch/tg.token`). Отправьте агенту:

```text
Настрой наблюдатель proxy-stack (https://github.com/DaniilLuchkin/proxy-stack, README.ru.md, «Уровень 2»)
на моём втором сервере: ssh ubuntu@<IP_ARM> -i <ПУТЬ_К_SSH_КЛЮЧУ> (Ubuntu 24.04, Oracle A1.Flex).
Он следит за моим прокси-сервером <ДОМЕН_ПРОКСИ> и перезапускает его через API Oracle.

Уже лежат на ARM-сервере (root, chmod 600): /etc/proxy-watch/oci_api_key.pem (API-ключ Oracle),
/etc/proxy-watch/tg.token (токен Telegram-бота). Не выводи их.
Значения Oracle (не секретные): tenancy <OCID>, user <OCID>, fingerprint <aa:bb:...>, region <РЕГИОН>,
сервер прокси <OCID>, его компартмент <OCID>. Мой chat id в Telegram: <ID>.

Шаги:
1. sudo apt-get install -y git curl openssl jq; git clone репозитория в /opt/proxy-stack.
2. Создай /etc/proxy-watch/watch.env (root, chmod 600): OCI_TENANCY_OCID, OCI_USER_OCID,
   OCI_FINGERPRINT, OCI_KEY_FILE=/etc/proxy-watch/oci_api_key.pem, OCI_REGION, OCI_INSTANCE_OCID,
   OCI_COMPARTMENT_OCID, WATCH_HOST=<ДОМЕН_ПРОКСИ>, WATCH_PORTS="443",
   WATCH_URL=https://<ДОМЕН_ПРОКСИ>/, WATCH_TG_TOKEN_FILE=/etc/proxy-watch/tg.token,
   WATCH_TG_CHAT=<ID>, WATCH_SWAP_IP=1.
3. /opt/proxy-stack/tools/oci-watch --config /etc/proxy-watch/watch.env --check  -> должно быть "healthy".
4. Проверь API-ключ Oracle, ничего не меняя: подписанный GET сервера через lib/oci.sh
   (source lib/common.sh, lib/oci.sh, env-файл; oci_call GET /20160918/instances/$OCI_INSTANCE_OCID),
   покажи мне только lifecycleState.
5. Скопируй systemd/proxy-watch.service и .timer в /etc/systemd/system, включи таймер,
   покажи `systemctl list-timers proxy-watch.timer` и журнал первого запуска.
Правила: никогда не выводи, не логируй и не коммить ключи и токены; не перезапускай прокси-сервер для проверки.
```

Заметки: Micro не должен попадать под правило Oracle о простое (выше); прокси, которым пользуются каждый день, обычно не попадает (при малом трафике — **не проверено**). Для наблюдателя можно взять того же бота, что и для прокси, или отдельного; наблюдатель только отправляет сообщения.

## Установка вручную

Нужно: сервер с Ubuntu 24.04, публичным IPv4 и root-доступом; хватает 1 GB памяти (swap создаётся автоматически); для WEB-прокси нужен x86_64. Домены: по одному на проект и запасные для ротации (5–10). Открытые TCP 80 и 443 (и порты `PORT_POOL` для смены порта) в файрволе провайдера.

```bash
curl -fsSL https://raw.githubusercontent.com/DaniilLuchkin/proxy-stack/main/install.sh | sudo bash
```

Установщик спросит, что ставить, какие домены использовать и как управляется DNS (`manual`, `duckdns`, `cloudflare`). Без вопросов:

```bash
echo 'ТОКЕН_DUCKDNS' > /root/duckdns.token && chmod 600 /root/duckdns.token
curl -fsSL https://raw.githubusercontent.com/DaniilLuchkin/proxy-stack/main/install.sh | sudo bash -s -- \
  --yes --components all --dns duckdns --dns-token-file /root/duckdns.token \
  --domains "a1.duckdns.org a2.duckdns.org a3.duckdns.org a4.duckdns.org a5.duckdns.org"
```

В коде ничего не зашито: домены, токены и ключи задаются при установке или генерируются и хранятся только на сервере (`/etc/proxy-stack`, `/var/lib/proxy-stack`, права 600).

## Использование

```bash
proxyctl links                  # актуальные ссылки
proxyctl status                 # домены, порты, сервисы, последние события
proxyctl check                  # сертификаты и сквозные проверки
proxyctl rotate port proxy|vpn  # следующий порт из PORT_POOL
proxyctl rotate domain proxy|vpn
proxyctl domains add new1.example new2.example
```

**Смена IP (Oracle Cloud).** Пока единственный публичный IP сервера заменяется, у сервера нет выхода в интернет, поэтому замену запускают с другой машины: `tools/oci-ip-swap --config oci.env`. Сервер сам замечает новый IP в течение минуты и обновляет DNS и конфиги.

**Зависшие сервисы.** Таймер (`proxy-stack-health.timer`, раз в 2 минуты) проверяет, что каждый сервис отвечает, а не только запущен: HAProxy (TCP на 443), Caddy (TLS + HTTP), mtg и Xray (настоящий TLS-запрос через них, который они передают сайту-заглушке), WEB-прокси (`/readyz`) и MTProxy, бот (после каждого опроса Telegram он обновляет файл-пульс). После 2 неудачных проверок подряд сервис перезапускается; не больше 3 перезапусков одного сервиса в час, дальше — только сообщение. Владелец получает от бота сообщение о каждом перезапуске и восстановлении (если бот установлен). `sudo proxyctl health --check` — только отчёт. Настройки в `/etc/proxy-stack/config.env`: `HEALTH_FAILS=2`, `HEALTH_MAX_RESTARTS=3`. Ставится `proxyctl install` (после обновления запустить его снова).

**Наблюдатель (уровень 2).** `tools/oci-watch --config watch.env` — одна проверка и при необходимости один шаг восстановления; `--check` — только отчёт. Настройки описаны в начале `lib/watch.sh`; пример таймера: `systemd/proxy-watch.service`, `systemd/proxy-watch.timer`.

**Отдельный IP для VPN (Oracle Cloud).** Чтобы блокировка одного IP не задевала оба проекта, VPN можно дать свой публичный IP на том же сервере: вторичный приватный IP на той же сетевой карте и *reserved* публичный IP (в Oracle Cloud бесплатно; лимит 50 на регион).

```bash
# на машине с API-ключом Oracle (тот же oci.env)
tools/oci-vpn-ip --config oci.env           # создаёт, если их нет; печатает private=... public=...
# на сервере, один раз
sudo proxyctl vpn-ip enable <приватный-ip>  # поднимает IP при загрузке, разделяет HAProxy, переводит домен VPN
# смена IP VPN потом
tools/oci-vpn-ip --config oci.env --swap    # сервер подхватит в течение минуты
```

Ссылки VLESS не меняются (в них домен). `proxyctl vpn-ip disable` возвращает VPN на основной IP.

После каждой ротации вызываются исполняемые файлы из `/etc/proxy-stack/hooks.d/` с именем события и путём к `links.json` (через них работают Telegram-бот и рассылка по почте, см. ниже).

## Telegram-бот и почта (по желанию)

Без этого модуля всё работает как раньше. С ним:

- люди попадают в бот по личному одноразовому приглашению владельца (`/invite <имя>` в боте) или по необязательному файлу allowlist; они получают ссылки (`/links` или по отдельности `/proxy`, `/web`, `/vpn`) и сообщают о проблемах (`/broken <текст>`, любое сообщение или кнопки «Прокси / WEB-прокси / VPN не работает», «Ничего не работает» под ссылками: нажатие — жалоба на этот сервис, затем бот просит коротко описать проблему, и текст идёт в тот же разбор; повторное нажатие в течение 10 минут получает только «Жалоба уже принята»; нажатия и тексты делят один лимит `COMPLAINTS_PER_HOUR` на человека, а ротаций по жалобам — не больше `COMPLAINTS_PER_HOUR` в час на всех вместе);
- жалобу LLM (по умолчанию DeepSeek V4.1 Flash через OpenRouter) относит строго к одному из действий: `rotate_port_proxy`, `rotate_port_vpn`, `rotate_domain_proxy`, `rotate_domain_vpn`, `none`, `need_ip`, `escalate`. Ротации выполняются сразу (лимит `ROTATE_MIN_INTERVAL` действует); `need_ip` и `escalate` уходят владельцу, ничего не запускается. Текст жалобы никогда не исполняется; любой другой ответ модели — `escalate`;
- посторонним — никаких ссылок, адресов и команд. На простой `/start` приходит одно сообщение: что это за бот (личный прокси/VPN по приглашению владельца), текст «Собери такой же сервер себе» со ссылкой из `PROJECT_URL` и кнопка «Запросить доступ». После кнопки человек одним сообщением пишет, кто он; владелец получает это обычным текстом (имя, @username, ID, текст до 500 символов) и решает сам, например `/invite`. Один запрос на аккаунт в сутки (повторное нажатие — «Запрос уже отправлен»), всего не больше `ACCESS_REQUESTS_PER_HOUR` (по умолчанию 5) в час, только личные чаты. На всё остальное от посторонних бот не отвечает; ссылки-приглашения проверяются как раньше, с лимитом попыток; жалобы ограничены по числу в час на человека; всё пишется в журнал (`/var/lib/proxy-stack-bot/journal.jsonl`);
- владелец (отдельный ID) — тоже участник (ссылки, `/email`, рассылки; жалоба — только через `/broken`, свободный текст жалобой не считается), получает уведомления о жалобах, ротациях, новых пользователях и отклонённых приглашениях и может сам: `/admin` (команды владельца), `/status`, `/rotate port|domain proxy|vpn`, `/broadcast`, `/invite`, `/invites`, `/uninvite`, `/users`, `/revoke`. `/help` показывает участникам их команды, владельцу — оба списка; меню команд задаётся для каждого чата отдельно (`setMyCommands` со scope chat), чужим меню не видно;
- после каждой ротации (и смены IP) хук в `/etc/proxy-stack/hooks.d/` рассылает новые ссылки всем пользователям (приглашённым и из файла) в Telegram и на почту (обычный SMTP, любой ящик).

Бот работает от отдельного непривилегированного пользователя (стандартная библиотека Python, ~25 MB). Он может только запустить четыре юнита systemd (`proxy-stack-action@rotate_*`) и прочитать `proxyctl links --json` / `status` (правила sudo в `/etc/sudoers.d/proxy-stack-bot`).

Файлы на сервере, владелец root, `chmod 600`, в репозиторий не попадают:

`/etc/proxy-stack/bot.env`

```ini
# Telegram: токен от @BotFather; ваш числовой user id (владелец)
BOT_TOKEN=
BOT_OWNER_ID=
# ru или en
BOT_LANG=ru
# LLM для жалоб: любой OpenAI-совместимый API; пустой ключ — все жалобы уходят владельцу
# ключ OpenRouter: openrouter.ai/settings/keys (можно и OPENROUTER_API_KEY=)
LLM_API_KEY=
LLM_BASE_URL=https://openrouter.ai/api/v1
LLM_MODEL=deepseek/deepseek-v4.1-flash-1214
# необязательно: уходит в OpenRouter как HTTP-Referer (атрибуция приложения); пусто — не отправляется
LLM_APP_URL=
# необязательно: ссылка в сообщении «Собери такой же сервер себе» (/start, /diy); у форка — своя; только https://
PROJECT_URL=https://github.com/DaniilLuchkin/proxy-stack
# SMTP; пустой SMTP_HOST — без почты. 465 = SSL, 587 = STARTTLS
SMTP_HOST=
SMTP_PORT=465
SMTP_SECURITY=ssl
SMTP_USER=
SMTP_PASSWORD=
SMTP_FROM=
MAIL_SUBJECT=
# необязательно
COMPLAINTS_PER_HOUR=5
NOTIFY_USERS_ON_IP_CHANGE=yes
# приглашения: срок действия в часах; попыток в час от одного неизвестного (всего — в 6 раз больше)
INVITE_TTL_HOURS=72
INVITE_ATTEMPTS_PER_HOUR=5
# запросы доступа от посторонних («Запросить доступ» после /start): всего в час
ACCESS_REQUESTS_PER_HOUR=5
# личные ключи VPN: свой UUID VLESS у каждого участника (no — одна общая ссылка на всех)
VPN_PERSONAL_KEYS=yes
# жалобы по почте: бот читает свой ящик (IMAP); логин и пароль по умолчанию — SMTP_USER/SMTP_PASSWORD
IMAP_ENABLED=no
IMAP_HOST=imap.gmail.com
IMAP_PORT=993
IMAP_FOLDER=INBOX
IMAP_INTERVAL=120
# учитываются только письма, прошедшие у принимающего сервера DMARC (или SPF и DKIM)
IMAP_REQUIRE_AUTH=yes
```

`/etc/proxy-stack/allowlist` — **необязательный** (`bot install` создаёт пустой): по человеку на строку: Telegram user id (или `-`), почта (или `-`), имя.

```text
# telegram_id  email  name
```

```bash
sudo proxyctl bot install      # проверяет файлы, создаёт пользователя, юнит, правила sudo и хук
sudo proxyctl bot check        # LLM: ключ, есть ли модель в <LLM_BASE_URL>/models, одна тестовая жалоба
sudo proxyctl bot broadcast    # сразу рассылает текущие ссылки всем (проверка Telegram и SMTP)
sudo proxyctl bot remove       # bot.env, allowlist и users.json остаются
```

**Как выглядят ссылки.** Ссылки всегда обычным текстом (без форматирования, кнопок и превью): короткая подпись и ссылка на следующей строке — «Прокси» `https://t.me/proxy?server=…&port=…&secret=…` (Telegram сам делает её кликабельной), «WEB-прокси» `tg://webproxy?…`, «VPN» `vless://…`. `/start` (и вход по приглашению) — четыре сообщения: что это за бот; ссылки с короткой инструкцией под каждой (прокси: нажать → «Подключить»; WEB-прокси: нажать или отправить себе в «Избранное» и нажать, работает в Telegram для ПК, в мобильных — пока не во всех версиях; VPN: приложение — iPhone/iPad Streisand, V2Box или Hiddify (в российском App Store их нет), Android v2rayNG или Hiddify, ПК Hiddify — и «+» → импорт из буфера обмена); команды, доступные этому человеку (владельцу — ещё указание на `/admin`); «Собери такой же сервер себе» — что такой же прокси и VPN можно просто и бесплатно собрать на своём сервере (Oracle Cloud Always Free) и поделиться с близкими, со ссылкой на эту инструкцию (`PROJECT_URL`). Бот не знает, когда человек реально подключился, поэтому это сообщение всегда четвёртое; `/diy` присылает его снова. `/proxy`, `/web`, `/vpn` — одна ссылка с инструкцией; `/links` и рассылка после ротации — только ссылки и строка, где взять инструкции. В письмах те же ссылки.

**Приглашения.** Владелец пишет боту `/invite Анна`. Бот отвечает ссылкой `https://t.me/<бот>?start=<код>` (имя бота берётся у Telegram, `getMe`). Её пересылают только этому человеку. Он открывает ссылку и нажимает «Start»; бот проверяет код, добавляет его Telegram ID, сразу присылает ссылки и предлагает рассылку на почту (прислать адрес, `/skip`, или позже `/email адрес`; `/email -` — убрать).

- Коды: 144 случайных бита, одноразовые, действуют `INVITE_TTL_HOURS` (по умолчанию 72 ч); хранится только их SHA-256, в `/var/lib/proxy-stack-bot/users.json` (`chmod 600`, пишет только бот).
- На использованный, отменённый, просроченный или неизвестный код — вежливый отказ, владельцу — кто пытался. У неизвестных `INVITE_ATTEMPTS_PER_HOUR` попыток в час (всего — в шесть раз больше); всё остальное от них игнорируется.
- `/invites` — открытые приглашения с коротким id; `/uninvite <id или код>` — отменить.
- `/users` — имя, ID, почта, дата (приглашённые) или `allowlist`; `/revoke <ID или имя>` — бот перестаёт отвечать человеку и присылать ему ссылки. Уже полученные ссылки работают до следующей ротации (при необходимости `/rotate domain …`). Людей из файла allowlist удаляют правкой файла и `sudo systemctl restart proxy-stack-bot`.

**Жалобы по почте.** При `IMAP_ENABLED=yes` бот раз в `IMAP_INTERVAL` секунд читает непрочитанные письма в своём ящике (IMAP через TLS; тот же адрес Gmail и пароль приложения, что для отправки; в Gmail IMAP у новых аккаунтов включён — проверить: Настройки → Пересылка и POP/IMAP). Письмо учитывается, только если `From` — почта участника (`/email`, allowlist) и принимающий сервер это подтвердил (DMARC, или SPF и DKIM — `IMAP_REQUIRE_AUTH`); тема + новый текст (цитаты и подпись отрезаются, до 2000 символов) идут в тот же разбор, что и жалобы из Telegram, с тем же лимитом на человека (`COMPLAINTS_PER_HOUR`, общий с Telegram). Ответ приходит письмом. Обработанные письма помечаются прочитанными; письма от всех остальных не трогаются и остаются без ответа; автоответы помечаются прочитанными и без ответа.

**Личные ключи VPN.** У каждого участника (и владельца) свой UUID клиента Xray, поэтому ссылка VPN личная: её получают `/links`, `/vpn`, `/start`, рассылки и письма. Ключи бот хранит в `users.json` (`"vpn"`); root читает их при сборке конфига Xray (`proxyctl bot-action vpn_keys` — единственный дополнительный юнит, который боту можно запускать). Ключ выдаётся только после того, как Xray его принял. `/revoke` удаляет только ключ этого человека и перезагружает Xray — ссылки остальных не меняются (при перезагрузке открытые VPN-соединения на секунду рвутся). Переход:

1. после обновления: `sudo proxyctl bot install` (новое правило sudo), затем `sudo systemctl restart proxy-stack-bot` — ключи создаются, Xray перезагружается;
2. владелец отправляет `/vpnkeys`: каждому приходит его личная ссылка VPN (Telegram и почта) — никогда автоматически;
3. когда все переключились: `sudo proxyctl vpn-keys shared off` — старая общая ссылка (`proxyctl links`) перестаёт работать (`shared on` — вернуть).

`VPN_PERSONAL_KEYS=no` в bot.env выключает функцию (у всех общая ссылка).


LLM: модель — закреплённый датированный выпуск (не `-latest`, который переезжает, и не `:free` с лимитами). DeepSeek напрямую вместо OpenRouter: `LLM_BASE_URL=https://api.deepseek.com`, `LLM_MODEL=deepseek-flash`, `LLM_API_KEY` с platform.deepseek.com. В запросах к OpenRouter только нейтральный заголовок `X-Title: proxy-stack bot`; `HTTP-Referer` — только если задан `LLM_APP_URL`. Данных владельца нет. Если провайдер не принимает режим JSON, запрос повторяется без него; всё, что не из списка действий, — `escalate`.

Числовой Telegram ID нужен только для файла allowlist (человек пишет боту @userinfobot). Писать человеку бот может только после того, как тот нажал у него «Start» — ссылка-приглашение это и делает.

Самая простая бесплатная почта: отдельный ящик Gmail с двухэтапной проверкой и паролем приложения (`SMTP_HOST=smtp.gmail.com`, `SMTP_PORT=465`, `SMTP_USER` — адрес, `SMTP_PASSWORD` — 16-символьный пароль приложения). Любой другой ящик с SMTP подключается так же. Oracle Cloud блокирует исходящий порт 25, но не 465/587.
