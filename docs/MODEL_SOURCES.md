# Откуда mVoice качает модели распознавания

mVoice не обращается к серверам FluidVoice. Модели берутся из открытых репозиториев
авторов на Hugging Face, без входа и токена. Если Hugging Face недоступен или отдал
битый файл, та же загрузка повторяется с зеркала mVoice.

## Основной источник: Hugging Face

| Модель | Репозиторий | Лицензия | Размер |
|---|---|---|---|
| Parakeet TDT v3 (по умолчанию) | `FluidInference/parakeet-tdt-0.6b-v3-coreml` | CC-BY-4.0 | ~483 MB |
| Parakeet TDT v2 (английский) | `FluidInference/parakeet-tdt-0.6b-v2-coreml` | CC-BY-4.0 | ~480 MB |
| Parakeet CTC 110M (подсказки словаря) | `FluidInference/parakeet-ctc-110m-coreml` | CC-BY-4.0 | ~105 MB |
| Silero VAD (обучение словаря) | `FluidInference/silero-vad-coreml` | MIT | ~5 MB |
| Whisper (gguf) | `handy-computer/whisper-<размер>-gguf` | MIT | 75 MB – 1.6 GB |
| Остальные движки пакета MVoiceAudio (Parakeet Flash, Qwen3) | `FluidInference/*` | у каждого свой | — |

FluidInference — авторы библиотеки FluidAudio (Apache-2.0). К FluidVoice они отношения
не имеют. Своя копия библиотеки лежит в `Vendor/MVoiceAudio` под именем модуля `MVoiceAudio` (что изменено — в `Vendor/MVoiceAudio/NOTICE`). Из неё убраны добавки FluidVoice:
модели Fluid Parakeet Mini/Pico/Pro и адрес `models.fluidvoice.app`.

## Запасной источник: зеркало

`https://maxkegfire.com/mvoice/models` на сервере Contabo (`<server>`,
папка `/var/www/mvoice/models`, около 1.4 GB).

Пути на зеркале повторяют пути Hugging Face, поэтому при переключении меняется только
базовый адрес:

```
<base>/<repo>/resolve/main/<файл>                         файл модели
<base>/api/models/<repo>/tree/main[/<папка>]               список папки (JSON, как у HF)
<base>/api/models/<repo>/tree/main[/<папка>]?recursive=1   то же со всеми вложенными
```

На зеркале лежит то, что mVoice качает чаще всего: Parakeet v3, CTC 110M, Silero VAD
и Whisper Large v3 Turbo Q8.
Состав задан в `scripts/mirror-models.py`: словарь `MIRROR`.
Если модели нет на зеркале, при недоступном HF она не скачается. Чтобы этого не было,
её добавляют в `MIRROR` и обновляют зеркало.

## Проверка подлинности

Каждый файл модели сверяется с манифестом внутри подписанного приложения:
`Vendor/MVoiceAudio/Sources/MVoiceAudio/ModelIntegrityManifest.swift` (ревизия Hugging Face,
размер и SHA-256 каждого файла). Загрузчик качает ровно файлы из манифеста, с Hugging Face —
с закреплённой ревизии, с зеркала — из `main`. Файл проверяется во временной папке и только
потом переносится к моделям; не совпал — удаляется, загрузка падает, следующий источник
пробуется заново. Модель без манифеста не качается. Код: `ModelIntegrity.swift`.

Обновить модели (новая ревизия на HF или новая модель): поправить список в
`scripts/model-manifest.py`, запустить `python3 -I scripts/model-manifest.py`, проверить diff,
собрать приложение и обновить зеркало (ниже), иначе запасной путь не пройдёт проверку.

### Как устроено в коде

`Sources/mVoice/Networking/ModelMirror.swift`:

- `ModelMirror.bases` задаёт порядок: сначала HF, потом зеркало.
- `withFallback` повторяет загрузку со следующего источника. Отмена пользователем
  источник не переключает. Перед повтором недокачанный кэш удаляется.
- `withMVoiceAudio` на время загрузки ставит `ModelRegistry.baseURL` пакета MVoiceAudio.
  Через него идут Parakeet, CTC и VAD.
- `HuggingFaceModelDownloader` и `WhisperProvider` подставляют базовый адрес сами
  (у Whisper последняя из трёх попыток идёт на зеркало).

### Проверка запасного пути

Запустить mVoice с недоступным основным источником:

```bash
MVOICE_MODEL_PRIMARY=https://127.0.0.1:9 "DerivedData/Build/Products/Debug/mVoice.app/Contents/MacOS/mVoice"
```

В логе приложения появится `ModelMirror: … качаем с зеркала`, а в `/var/log/nginx/access.log`
на сервере появятся запросы `/mvoice/models/...`.

### nginx

Внутри блока `location ^~ /mvoice/` в `/etc/nginx/sites-enabled/maxkegfire.com`:

```nginx
location ^~ /mvoice/models/api/ {
    root /var/www;
    default_type application/json;
    add_header X-Content-Type-Options "nosniff" always;
    add_header X-Robots-Tag "noindex" always;
    if ($arg_recursive) {
        rewrite ^(.*?)/?$ $1/index.recursive.json break;
    }
    rewrite ^(.*?)/?$ $1/index.json break;
}
```

Файлы моделей отдаются как обычная статика из `/var/www/mvoice/models`.

### Обновить зеркало

Скрипт берёт файлы с HF, сверяет размер и sha256, докачивает только новое и
перестраивает списки папок. Бесплатно.

```bash
scp scripts/mirror-models.py Vendor/MVoiceAudio/Sources/MVoiceAudio/ModelIntegrityManifest.swift <server>:~/
```

```bash
ssh <server> 'python3 -I ~/mirror-models.py /var/www/mvoice/models'
```
