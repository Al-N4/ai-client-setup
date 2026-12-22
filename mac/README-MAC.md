# Happ + ChatGPT / Claude VPN для macOS

Скрипты для macOS-клиента: установка **Happ** (Sing-box TUN), ярлыки браузера со строгим SOCKS5 Kill Switch и аварийный сброс прокси.

Поддерживается флаг `-m|--mode`:
- `chatgpt` (по умолчанию) — `AI-Browser (VPN).app` + `ChatGPT Web (VPN).app` (профиль `~/.ai-browser-vpn`), проверка `ChatGPT.app`.
- `claude` — `Claude Web (VPN).app` (профиль `~/.claude-browser-vpn`), проверка `Claude.app`.
- `both` — всё сразу (три ярлыка и проверка обоих десктоп-приложений).

## Intel vs Apple Silicon

| Компьютер | Happ | ChatGPT Desktop | Чем пользоваться |
|---|---|---|---|
| **Apple Silicon** (M1/M2/M3/M4…), macOS 14+ | универсальный `Happ.macOS.universal.dmg` | официальное приложение `/Applications/ChatGPT.app` | ChatGPT Desktop + `AI-Browser (VPN).app` для OAuth-ссылки |
| **Intel** (`x86_64`), macOS 14+ | тот же универсальный DMG | работает, но поддержка OpenAI до **15.01.2027** | ChatGPT Desktop + запасной `ChatGPT Web (VPN).app` |
| **Любой Mac**, macOS < 14 | тот же универсальный DMG | не поддерживается (нужна macOS 14+) | `ChatGPT Web (VPN).app` |

DMG Happ универсальный (~156 МБ): один и тот же файл ставится и на Intel, и на Apple Silicon.

## Установка одной строкой (Yandex Cloud)

С ключом/ссылкой подписки (скрипт скопирует его в буфер обмена, чтобы вставить в Happ через `Cmd+V`):

```bash
# ChatGPT (по умолчанию)
curl -fL "https://storage.yandexcloud.net/happ-client-setup/mac/deploy-happ-mac.sh" -o /tmp/deploy-happ-mac.sh && bash /tmp/deploy-happ-mac.sh -s "КЛЮЧ_ИЛИ_ПОДПИСКА"

# Только Claude
curl -fL "https://storage.yandexcloud.net/happ-client-setup/mac/deploy-happ-mac.sh" -o /tmp/deploy-happ-mac.sh && bash /tmp/deploy-happ-mac.sh -m claude -s "КЛЮЧ_ИЛИ_ПОДПИСКА"

# И ChatGPT, и Claude
curl -fL "https://storage.yandexcloud.net/happ-client-setup/mac/deploy-happ-mac.sh" -o /tmp/deploy-happ-mac.sh && bash /tmp/deploy-happ-mac.sh -m both -s "КЛЮЧ_ИЛИ_ПОДПИСКА"
```

Без ключа (добавишь подписку в Happ руками):

```bash
curl -fL "https://storage.yandexcloud.net/happ-client-setup/mac/deploy-happ-mac.sh" -o /tmp/deploy-happ-mac.sh && bash /tmp/deploy-happ-mac.sh
```

Запасной вариант с GitHub:

```bash
curl -fL "https://raw.githubusercontent.com/Al-N4/ai-client-setup/main/mac/deploy-happ-mac.sh" -o /tmp/deploy-happ-mac.sh && bash /tmp/deploy-happ-mac.sh -s "КЛЮЧ_ИЛИ_ПОДПИСКА"
```

Если папка `mac/` уже скачана локально:

```bash
chmod +x mac/deploy-happ-mac.sh mac/fix-internet-mac.sh
bash mac/deploy-happ-mac.sh -s "КЛЮЧ_ИЛИ_ПОДПИСКА"
```

Если положить `Happ.macOS.universal.dmg` рядом со скриптом (`mac/`), он возьмётся локально и не будет скачиваться. Иначе сначала пробуется зеркало Yandex Cloud, затем GitHub; файл меньше 10 МБ считается битым.

**Что делает `deploy-happ-mac.sh`:**
- если `/Applications/Happ.app` нет — скачивает универсальный DMG, монтирует его, копирует `Happ.app` в `/Applications/`, снимает quarantine и размонтирует DMG;
- открывает Happ (`open -a Happ`), а переданный ключ кладёт в буфер обмена;
- ищет Chromium-браузер (Chrome, Brave, Edge, Yandex, Arc, Chromium) в `/Applications` и `~/Applications`;
- создаёт на Рабочем столе запускаемые `.app` согласно `-m`:
  - `chatgpt`: `AI-Browser (VPN).app` и `ChatGPT Web (VPN).app` (профиль `~/.ai-browser-vpn`);
  - `claude`: `Claude Web (VPN).app` (профиль `~/.claude-browser-vpn`);
  - `both`: все три;
- проверяет `ChatGPT.app` (macOS 14+) и/или `Claude.app` (`/Applications/Claude.app`) и активность локальных портов Happ `127.0.0.1:10808` (SOCKS5) / `10809` (HTTP);
- в конце печатает итоговый статус и напоминание держать Happ включённым.

Скрипт не нужно запускать целиком через `sudo` — пароль попросится только при необходимости (копирование в `/Applications` или изменения прокси в `fix-internet-mac.sh`).

## Чеклист Happ на macOS (GUI)

1. **Подписка:** Happ → добавь подписку и вставь ключ/ссылку из буфера (`Cmd+V`).
2. **TUN:** включи TUN-режим, провайдер **Sing-box**.
3. **System Proxy:** **ВЫКЛ** (Happ не должен менять системный прокси macOS).
4. **Per-App Proxy:** включи и добавь нужные приложения (`ChatGPT`, `Codex`, `Claude`); ярлыки браузера и так ходят только через локальный SOCKS5 Happ `127.0.0.1:10808`.
   - **Важно для `Claude.app`:** на 2 минуты первого входа включи **ПОЛНЫЙ TUN (без Per-App Proxy)**, чтобы не спалить RU IP при OAuth. После успешного входа верни **Per-App Proxy** и оставь там `Claude.app`.
5. **Страна:** выбери конкретную (например, `Germany | AI` или `USA | AI`), **НЕ `Auto`**.
6. **Автоподключение:** включи автоподключение при запуске Happ (последний сервер / auto-connect).
7. Нажми **Connect** и проверь в `AI-Browser (VPN).app`, что открывается `https://ipinfo.io` (должен быть IP выбранной страны).

> Важно: `AI-Browser (VPN).app`, `ChatGPT Web (VPN).app` и `Claude Web (VPN).app` работают **только когда Happ подключён**. Если Happ выключен — страницы не откроются, это и есть Kill Switch (утечек в обход VPN нет).

## Ярлыки на Рабочем столе

- **`AI-Browser (VPN).app`** — полный браузер с отдельным профилем `~/.ai-browser-vpn` (удобно для OAuth, почты, оплаты ChatGPT).
- **`ChatGPT Web (VPN).app`** — окно ChatGPT с профилем `~/.ai-browser-vpn` (`--app="https://chatgpt.com"`).
- **`Claude Web (VPN).app`** — окно Claude с отдельным профилем `~/.claude-browser-vpn` (`--app="https://claude.ai"`).

Все `.app` — это лёгкие бандлы (`Contents/Info.plist` + исполняемый `Contents/MacOS/...`), которые делают прямой `exec` бинарника браузера с флагами:

```text
--user-data-dir="$HOME/.ai-browser-vpn"   # или "$HOME/.claude-browser-vpn" для Claude
--proxy-server="socks5://127.0.0.1:10808"
--host-resolver-rules="MAP * ~NOTFOUND , EXCLUDE 127.0.0.1, EXCLUDE localhost"
--proxy-bypass-list="127.0.0.1;localhost;::1"
--no-first-run
```

## Десктоп-приложения

### ChatGPT Desktop

- **Apple Silicon и Intel (`x86_64`) + macOS 14+:** проверяется `/Applications/ChatGPT.app`. Если его нет, скрипт пишет, как установить: скачать с официального сайта OpenAI (`https://openai.com/chatgpt/download/`) или `brew install --cask chatgpt`. Обязательно выбери **TUN** в Happ (или добавь ChatGPT в Per-App Proxy), чтобы приложение ходило через Happ.
  - При первом входе ChatGPT Desktop откроет браузер по умолчанию (без VPN). Скопируй OAuth-ссылку из его адресной строки и вставь её в **`AI-Browser (VPN).app`**.
  - **Важно для Intel:** OpenAI объявила конец поддержки ChatGPT Desktop на Intel (`x86_64`) **15 января 2027 года** (приложение не выключат, но без обновлений). Держи `ChatGPT Web (VPN).app` как запасной.
- **macOS < 14:** официальный ChatGPT Desktop не поддерживается — пользуйся **`ChatGPT Web (VPN).app`**.

### Claude Desktop

- Проверяется `/Applications/Claude.app`. Если его нет: скачать с `https://claude.ai/download` или выполнить `brew install --cask claude`.
- **Первый вход (OAuth):** на 2 минуты включи в Happ **полный TUN (без Per-App Proxy)**, чтобы не спалить RU IP при OAuth-переходе в браузер. После успешного входа верни **Per-App Proxy** и оставь там `Claude.app`.

## Если интернет сломался: откат

`fix-internet-mac.sh` останавливает Happ / sing-box / xray / mihomo и выключает системные **Web Proxy**, **Secure Web Proxy** и **SOCKS Proxy** — но только если они включены и указывают на `127.0.0.1` или `localhost`. **DNS не трогает.**

```bash
curl -fL "https://storage.yandexcloud.net/happ-client-setup/mac/fix-internet-mac.sh" -o /tmp/fix-internet-mac.sh && bash /tmp/fix-internet-mac.sh
```

Или локально:

```bash
bash mac/fix-internet-mac.sh
# при нехватке прав: sudo bash mac/fix-internet-mac.sh
```

После сброса при необходимости переподключи Wi-Fi/Ethernet и заново запусти Happ.
