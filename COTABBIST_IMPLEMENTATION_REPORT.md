# Отчет о реализации и локальном запуске Cotabbist

Дата: 2026-07-11

## Текущий статус

Cotabbist собран, установлен и запускается на текущем Mac. Локальная тестовая сборка находится по
адресу:

`~/Applications/Cotabbist.app`

На момент подготовки отчета процесс Cotabbist активен. Bundle проходит строгую проверку `codesign`,
вложенные SQLCipher, llama и Sparkle frameworks корректно загружаются. Это рабочая локальная
сборка, но еще не подписанный Developer ID и не notarized-релиз для распространения другим
пользователям.

Для показа и вставки подсказок macOS должна разрешить приложению Accessibility. Для визуального
контекста дополнительно требуется Screen & System Audio Recording. Эти TCC-разрешения выдаются
только человеком в System Settings и не могут безопасно выставляться агентом.

## Репозитории и ветки

- Приложение: `cotabby`, ветка `feature/cotypist-personalization`.
- Inference runtime: `cotabbyinference`, ветка `feature/cotypist-personalization`.
- GRDB + SQLCipher: `grdb-sqlcipher`, ветка `sqlcipher-spm`.

Основные коммиты приложения:

- `31194b9 feat: add Cotabbist local personalization`
- `34d1cd5 feat: add Cotypist history migration`
- `27b393a fix: qualify abs under C++ interop`

Изменения отправлены в удаленную ветку `origin/feature/cotypist-personalization`.

## Что реализовано

### Отдельная идентичность Cotabbist

- Название установленного приложения: `Cotabbist`.
- Production bundle identifier: `com.terrimsh.cotabbist`.
- Development bundle identifier: `com.terrimsh.cotabbist.dev`.
- Внутреннее имя Swift-модуля оставлено `Cotabby` для совместимости с upstream-кодом.
- Upstream Sparkle feed отключен, чтобы Cotabbist не мог заменить себя сборкой Cotabby.

### Контекст и персонализация

- Локальное накопление снимков набираемого текста после явного включения персонализации.
- Извлечение релевантных примеров по приложению, домену и typing context.
- Cotypist-подобная структура prompt с инструкциями и примерами предыдущего письма.
- Глобальные и per-app инструкции пользователя.
- Настройка использования примеров из других приложений.
- Локальный n-gram профиль письма.
- Применение профиля в native inference runtime как logit bias до sampling.
- Регулируемая сила персонализации.
- Защита secure-полей и исключение собственного процесса из сбора.

Формула применения восстановленного профиля соответствует найденной логике Cotypist. Построение
самих весов профиля является обоснованной аппроксимацией, поэтому паритет качества 1:1 пока не
доказан.

### Хранение и приватность

- База персонализации зашифрована SQLCipher.
- Отдельный ключ Cotabbist хранится в macOS Keychain.
- Каталог базы имеет права `0700`, файлы SQLite/WAL/SHM имеют права `0600`.
- URL очищаются от credentials, query и fragment.
- Перед сохранением удаляются распространенные формы секретов.
- Реализовано полное удаление базы, sidecar-файлов и Keychain-ключа.
- Обычная аналитика не сохраняет текст, prompt, completion, URL или заголовки окон.

### Диагностика качества

- Локальный rolling ledger на 500 запросов.
- Фиксируются routing, latency, suppression, показ, принятие и n-gram match counters.
- Есть экспорт диагностики и очистка истории.
- Диагностика позволяет отличать проблемы контекста, генерации, фильтрации, отображения и
  acceptance без сохранения содержимого текста.

Подробный контракт описан в `PERSONALIZATION_DIAGNOSTICS.md`.

## Миграция данных Cotypist

Добавлен постоянный read-only importer исходной SQLCipher-базы Cotypist:

- Источник: `~/Library/Application Support/app.cotypist.Cotypist/cotypist.db`.
- Назначение: `~/Library/Application Support/com.terrimsh.cotabbist/personalization.sqlite`.
- Ключ Cotypist читается из его Keychain entry только для открытия источника.
- Данные повторно санитизируются и шифруются независимым ключом Cotabbist.
- Бинарные screenshot blobs не импортируются.
- Идентификаторы `cotypist:<source-id>` делают повторный импорт идемпотентным.
- Импорт доступен в Settings -> Personalization -> Import Cotypist History.

Фактический результат локальной миграции:

- Записей в источнике: `1769`.
- Импортировано или обновлено: `1769`.
- Пропущено: `0`.
- Повторный запуск не создал дубликатов.
- Исходная база Cotypist не изменялась.

Никакие персональные тексты или ключи не добавлялись в Git.

## Модель и inference runtime

Для текущего экземпляра настроена модель:

`gemma-4-E2B.i1-Q6_K.gguf` (`tabby-2-base`)

Модель уже находилась в старом каталоге Cotabby. В каталоге Cotabbist создан hard link, поэтому
дополнительные 3.6 GiB на диске не расходуются:

`~/Library/Application Support/Cotabbist/LlamaRuntime/gemma-4-E2B.i1-Q6_K.gguf`

Проверенный runtime status:

- Обнаружена одна модель.
- Модель загружена через `CotabbyInferenceEngine`/llama.cpp.
- Context window: `2048` tokens.
- Threads: `6`.
- GPU layers: `-1` (автоматическое использование Metal).
- Runtime перешел в состояние ready.
- Из импортированной истории построен профиль на `132599` n-gram entries.

## Сборка и установка

Полного Xcode на машине не было. Последний Xcode, совместимый с установленной macOS 15.6.1,
нельзя было анонимно получить через Apple Downloads, а Mac App Store предлагал несовместимую
версию.

Приложение было собрано через Swift Package Manager из Command Line Tools. Первоначальный compiler
crash был вызван тем, что при включенном C++ interop неуточненные вызовы `abs(...)` связывались с
C++/Accelerate. Вызовы заменены на `Swift.abs(...)`, после чего весь executable target успешно
скомпилировался и слинковался.

Bundle был собран вручную со стандартной структурой:

- `Contents/MacOS/Cotabbist`
- `Contents/Frameworks/SQLCipher.framework`
- `Contents/Frameworks/llama.framework`
- `Contents/Frameworks/Sparkle.framework`
- словари, emoji catalog, изображения и app icon в `Contents/Resources`
- rpath `@executable_path/../Frameworks`

Приложение подписано локальной ad-hoc подписью. Команда
`codesign --verify --deep --strict` завершается успешно.

Текущий bundle собран в Debug-конфигурации, но запущен без `-cotabby-debug`. Расширенные файловые
debug-логи в обычном режиме отключены; проверочный `llm-io.jsonl` остался пустым.

## Как запускать

Через Finder:

1. Открыть `~/Applications`.
2. Запустить `Cotabbist.app`.
3. Использовать значок Cotabbist в menu bar.

Через Terminal:

```bash
open ~/Applications/Cotabbist.app
```

Перед первым использованием:

1. В System Settings -> Privacy & Security -> Accessibility добавить `Cotabbist.app` и включить
   переключатель.
2. Для OCR/визуального контекста сделать то же в Screen & System Audio Recording.
3. После изменения TCC-разрешений перезапустить Cotabbist, если macOS попросит об этом.

## Что проверено

- Полная SwiftPM-компиляция executable target.
- Финальная линковка приложения.
- Загрузка всех dynamic frameworks.
- Строгая проверка code signature установленного bundle.
- Запуск приложения без аварийного завершения.
- Обнаружение и загрузка GGUF-модели.
- Чтение зашифрованной базы Cotabbist.
- Построение n-gram профиля.
- Реальная миграция базы Cotypist и повторная идемпотентная миграция.
- Отсутствие незакоммиченных исходников после основных исправлений.

## Оставшиеся ограничения

- Это локальная ad-hoc Debug-сборка, не notarized production release.
- Полный XCTest/Xcode test suite на этой машине не запускался.
- Нет Developer ID signing, notarization, DMG и release pipeline Cotabbist.
- Для последующих воспроизводимых сборок следует добавить поддерживаемый build/package script либо
  установить совместимый полный Xcode.
- Требуется реальное сравнение Cotabbist и Cotypist на одинаковых контекстах и настройка retrieval,
  profile weights, sampling и фильтров по данным обезличенной аналитики.
- Качество и latency нужно проверить в браузерах, редакторах, терминалах, нескольких языках и при
  длинных документах.

## Рекомендуемый следующий этап

1. Выдать Accessibility и Screen Recording.
2. Провести несколько дней реального использования.
3. Экспортировать content-free diagnostics при неудачных или пропущенных подсказках.
4. Настроить ranking/retrieval и силу n-gram bias на фактических acceptance-метриках.
5. Подготовить Release-сборку, Developer ID signing, notarization и воспроизводимый packaging script.

## Обновление build 3: индикатор и задержка

После проверки реального использования исправлены две пользовательские проблемы:

- настройка индикатора теперь наблюдается напрямую, поэтому уже показанная панель немедленно
  скрывается; для текущей установки индикатор полностью отключен;
- отсутствующий asset больше не выглядит как пустой серый квадрат: предусмотрен системный fallback;
- отмененные запросы, ожидающие runtime lock, завершаются до создания sequence и не выполняют
  устаревший полный prefill;
- для Gemma 4 добавлен partial-state checkpoint, совместимый с hybrid recurrent/SWA memory llama.cpp.
  Обычный KV trim на таких моделях отклоняется, поэтому предыдущая версия повторно обрабатывала весь
  промпт после каждого изменения текста.

Контрольный benchmark использовал один и тот же промпт длиной 3065 токенов и проверял идентичность
первого greedy-токена после полного prefill и после checkpoint restore:

| Модель | Полный prefill | Checkpoint + хвост | Ускорение | Результат |
| --- | ---: | ---: | ---: | --- |
| Gemma 4 E2B Q6_K | 2.796 с | 0.114 с | 24.5x | токены совпали |
| Gemma 4 E4B Q5_K_XL из Cotypist | 5.742 с | 0.221 с | 26.0x | токены совпали |

Checkpoint хранится только в RAM и привязан к загруженной модели/sequence. Для E2B его размер в
тесте составил около 35 MiB, для E4B — около 117 MiB. При несовпадении общего токен-префикса или
ошибке восстановления sequence безопасно перестраивается полным prefill. Финальная сборка build 3
скомпилирована в Release-конфигурации. Установленный экземпляр переключен на тот же файл
`gemma-4-E4B-UD-Q5_K_XL.gguf`, который использует Cotypist; в каталоге Cotabbist это hard link,
поэтому модель не занимает дополнительные 6,2 GiB.
