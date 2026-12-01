# Анонимная статистика mVoice

Сколько людей пользуются mVoice, сколько диктуют и какими функциями. Свой сервер на том же
VPS, что и отзывы, без сторонних сервисов.

```
приложение ──POST раз в 3 ч──▶ nginx (без логов и IP) ──▶ server.py ──▶ SQLite
GitHub Releases + логи nginx ──таймер раз в 6 ч──▶ скачивания       панель /mvoice/stats/
```

Панель: https://maxkegfire.com/mvoice/stats/ (пароль, см. ниже).

## Что приходит и чего нет

Приходит: случайный `install_id` (UUID, создаётся при первом запуске, стирается при выключении
статистики), версия и сборка, macOS major.minor, тип процессора, язык интерфейса, дата установки,
настройки из фиксированного списка (флаги и варианты из перечислений, размер словаря корзиной),
счётчики по дням и события онбординга и загрузки моделей.

Не приходит никогда: текст диктовок, аудио, названия приложений и окон, пути к файлам, слова
словаря, имена, почта. IP не хранится: nginx не пишет лог для `/mvoice/stats/collect` и не
передаёт адрес клиента в сервер, сам сервер ничего не логирует.

Сервер принимает только поля из списков в `server.py` (`COUNTERS`, `COUNTER_PREFIXES`,
`SETTINGS`, `EVENTS`, `EVENT_PROPS`), строки проверяет регуляркой `TOKEN_RE`. Всё остальное
выбрасывается, даже если приложение пришлёт.

Пользователь видит точный текст отправки: «Настройки → Основные → Статистика → Что отправляется».

## Приложение

- `Sources/mVoice/Analytics/AnalyticsService.swift`: счётчики, хранение в UserDefaults
  (`MVUsageStatsState`, не больше 45 дней и 300 событий), отправка через 30 с после запуска и
  дальше не чаще раза в 3 часа. На 200 или 422 отправленные прошлые дни и события удаляются.
- `Analytics/AnalyticsSettingsSnapshot.swift`: какие настройки уходят.
- `UI/UsageStatsSettingsCard.swift`: переключатель и лист «Что отправляется».
- Ключ `ShareAnonymousAnalytics`, по умолчанию включено; строка об этом в первом экране онбординга.
- В DEBUG адрес можно подменить: `MVOICE_STATS_ENDPOINT=http://127.0.0.1:8798/mvoice/stats/collect`.

Новый счётчик: добавить вызов в приложении и имя в `COUNTERS` (или префикс в `COUNTER_PREFIXES`)
в `server.py`, подпись в `NAMES` в `panel.html`. Без строчки на сервере счётчик молча отбросится.

## Сервер

`server.py` (Python stdlib), systemd `mvoice-stats`, 127.0.0.1:8788, пользователь `mvoice-stats`,
база `/var/lib/mvoice-stats/stats.db`, код в `/opt/mvoice-stats/`.

- `POST /mvoice/stats/collect`: до 64 КБ, 600 запросов в минуту на всех, 507 при базе больше 512 МБ.
  День установки заменяется целиком (upsert), события по `id` не дублируются.
- `GET /mvoice/stats/`: панель, `GET /mvoice/stats/api/summary`: JSON для неё.
- `python3 server.py collect-downloads`: скачивания с GitHub (`download_count` ассетов) и DMG
  обновлений Sparkle из `/var/log/nginx/access.log*` (только GET 200, без ботов и curl).
  Запускает `mvoice-stats-downloads.timer` каждые 6 часов.

Тесты: `python3 -m unittest -v test_server.py`.

## Деплой

```bash
H=<server>
scp server.py panel.html *.service *.timer $H:/tmp/
ssh $H 'sudo install -d /opt/mvoice-stats && sudo install -m644 /tmp/server.py /tmp/panel.html /opt/mvoice-stats/ \
  && sudo install -m644 /tmp/mvoice-stats*.service /tmp/mvoice-stats*.timer /etc/systemd/system/ \
  && sudo systemctl daemon-reload && sudo systemctl enable --now mvoice-stats mvoice-stats-downloads.timer \
  && sudo systemctl restart mvoice-stats'
```

Пользователь `mvoice-stats` создан один раз: `sudo useradd --system --no-create-home mvoice-stats`.
Блок из `nginx-location.conf` стоит в `/etc/nginx/sites-enabled/maxkegfire.com` перед
«# mVoice: лента обновлений Sparkle»; после правки `sudo nginx -t && sudo systemctl reload nginx`.

Пароль панели Макс ставит сам (логин `max`):

```bash
ssh -t <server> 'printf "max:%s\n" "$(openssl passwd -apr1)" | sudo tee /etc/nginx/mvoice-stats.htpasswd >/dev/null'
```

Пока файл пустой, панель отвечает 401, а приём статистики работает.
