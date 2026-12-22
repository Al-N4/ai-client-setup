#!/bin/bash
#
# deploy-happ-mac.sh — установка связки Happ (Sing-box TUN) + VPN-ярлыки браузера на macOS.
#
# Режимы (-m|--mode):
#   chatgpt (по умолчанию):
#     - "AI-Browser (VPN).app"   — браузер (профиль ~/.ai-browser-vpn) через SOCKS5 Happ
#     - "ChatGPT Web (VPN).app"  — окно ChatGPT (--app=https://chatgpt.com)
#   claude:
#     - "Claude Web (VPN).app"   — окно Claude (профиль ~/.claude-browser-vpn, --app=https://claude.ai)
#   both:
#     - все три ярлыка выше
#
# Использование:
#   bash deploy-happ-mac.sh [-s|--sub-url "КЛЮЧ_ИЛИ_ССЫЛКА"] [-m|--mode chatgpt|claude|both]
#
set -euo pipefail

PRIMARY_DMG_URL="https://storage.yandexcloud.net/happ-client-setup/mac/Happ.macOS.universal.dmg"
FALLBACK_DMG_URL="https://github.com/Happ-proxy/happ-desktop/releases/download/4.8.17/Happ.macOS.universal.dmg"
MIN_DMG_BYTES=10485760
HAPP_APP="/Applications/Happ.app"

SUB_URL=""
MODE="chatgpt"

usage() {
  cat <<'EOF'
Использование: bash deploy-happ-mac.sh [-s|--sub-url <URL_ИЛИ_КЛЮЧ>] [-m|--mode chatgpt|claude|both]
  -s, --sub-url  ссылка подписки или ключ Happ (будет скопирован в буфер обмена)
  -m, --mode     что настраивать: chatgpt (по умолчанию), claude или both
  -h, --help     показать эту справку
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    -s|--sub-url)
      if [ $# -lt 2 ] || [ -z "${2:-}" ]; then
        echo "[ERROR] Для $1 нужно указать ссылку или ключ Happ." >&2
        usage
        exit 2
      fi
      SUB_URL="$2"
      shift 2
      ;;
    --sub-url=*)
      SUB_URL="${1#--sub-url=}"
      if [ -z "$SUB_URL" ]; then
        echo "[ERROR] Для --sub-url= нужно указать ссылку или ключ Happ." >&2
        usage
        exit 2
      fi
      shift
      ;;
    -m|--mode)
      if [ $# -lt 2 ] || [ -z "${2:-}" ]; then
        echo "[ERROR] Для $1 нужно указать режим: chatgpt, claude или both." >&2
        usage
        exit 2
      fi
      MODE="$2"
      shift 2
      ;;
    --mode=*)
      MODE="${1#--mode=}"
      if [ -z "$MODE" ]; then
        echo "[ERROR] Для --mode= нужно указать режим: chatgpt, claude или both." >&2
        usage
        exit 2
      fi
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "[ERROR] Неизвестный аргумент: $1" >&2
      usage
      exit 2
      ;;
  esac
done

case "$MODE" in
  chatgpt|claude|both) ;;
  *)
    echo "[ERROR] Неверный режим '$MODE'. Допустимые значения: chatgpt, claude, both." >&2
    usage
    exit 2
    ;;
esac

if [ -n "${BASH_SOURCE[0]:-}" ]; then
  SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
else
  SCRIPT_DIR=""
fi

ARCH="$(uname -m)"
MACOS_VER="$(sw_vers -productVersion 2>/dev/null || echo "unknown")"
case "$MACOS_VER" in
  ''|*[!0-9.]*) MACOS_MAJOR=0 ;;
  *) MACOS_MAJOR="${MACOS_VER%%.*}" ;;
esac
case "$MACOS_MAJOR" in
  ''|*[!0-9]*) MACOS_MAJOR=0 ;;
esac

IS_ROOT=0
if [ "$(id -u)" -eq 0 ]; then
  IS_ROOT=1
fi

# Если скрипт всё же запустили через sudo — используем домашнюю папку обычного пользователя.
REAL_HOME="$HOME"
if [ "$IS_ROOT" -eq 1 ] && [ -n "${SUDO_USER:-}" ] && [ "${SUDO_USER:-}" != "root" ]; then
  _sudo_home="$(dscl . -read "/Users/$SUDO_USER" NFSHomeDirectory 2>/dev/null | awk '{print $2}' || true)"
  if [ -n "${_sudo_home:-}" ]; then
    REAL_HOME="$_sudo_home"
  fi
fi
DESKTOP="$REAL_HOME/Desktop"
CHATGPT_PROFILE_DIR="$REAL_HOME/.ai-browser-vpn"
CLAUDE_PROFILE_DIR="$REAL_HOME/.claude-browser-vpn"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/happ-mac-setup.XXXXXX")"
MOUNT_DIR=""

cleanup() {
  if [ -n "${MOUNT_DIR:-}" ] && [ -d "$MOUNT_DIR" ]; then
    hdiutil detach -quiet "$MOUNT_DIR" 2>/dev/null || hdiutil detach -quiet -force "$MOUNT_DIR" 2>/dev/null || true
  fi
  if [ -n "${TMP_DIR:-}" ] && [ -d "$TMP_DIR" ]; then
    rm -rf "$TMP_DIR" 2>/dev/null || true
  fi
}
trap cleanup EXIT

file_size() {
  if stat -c%s "$1" >/dev/null 2>&1; then
    stat -c%s "$1"
  else
    stat -f%z "$1" 2>/dev/null || echo 0
  fi
}

is_valid_dmg() {
  [ -f "$1" ] || return 1
  local sz
  sz="$(file_size "$1")"
  case "$sz" in
    ''|*[!0-9]*) return 1 ;;
  esac
  [ "$sz" -gt "$MIN_DMG_BYTES" ]
}

download_dmg() {
  local out="$1"
  rm -f "$out"

  echo "Скачиваю Happ 4.8.17 universal DMG (~156 МБ) с зеркала Yandex Cloud..."
  if curl -fL --retry 2 --connect-timeout 15 --max-time 900 -o "$out" "$PRIMARY_DMG_URL"; then
    if is_valid_dmg "$out"; then
      echo "Скачано с Yandex Cloud."
      return 0
    fi
    echo "[WARN] Файл с Yandex Cloud слишком маленький или повреждён."
  else
    echo "[WARN] Зеркало Yandex Cloud недоступно."
  fi
  rm -f "$out"

  echo "Пробую резервный источник GitHub..."
  if curl -fL --retry 2 --connect-timeout 15 --max-time 1200 -o "$out" "$FALLBACK_DMG_URL"; then
    if is_valid_dmg "$out"; then
      echo "Скачано с GitHub."
      return 0
    fi
    echo "[WARN] Файл с GitHub слишком маленький или повреждён."
  else
    echo "[WARN] GitHub тоже недоступен."
  fi
  rm -f "$out"
  return 1
}

install_happ_from_dmg() {
  local dmg="$1"
  local mnt="$TMP_DIR/happ-mnt"
  local src="$mnt/Happ.app"

  mkdir -p "$mnt"
  MOUNT_DIR="$mnt"
  echo "Монтирую DMG..."
  if ! hdiutil attach -nobrowse -quiet -readonly -mountpoint "$mnt" "$dmg"; then
    MOUNT_DIR=""
    echo "[ERROR] Не удалось смонтировать DMG: $dmg" >&2
    return 1
  fi

  if [ ! -d "$src" ]; then
    src="$(find "$mnt" -maxdepth 2 -type d -name 'Happ.app' -print -quit 2>/dev/null || true)"
  fi
  if [ -z "${src:-}" ] || [ ! -d "$src" ]; then
    echo "[ERROR] Внутри DMG не найден Happ.app." >&2
    return 1
  fi

  echo "Копирую Happ.app в /Applications..."
  if [ -w /Applications ]; then
    if ! ditto "$src" "$HAPP_APP"; then
      cp -R "$src" "$HAPP_APP"
    fi
    xattr -dr com.apple.quarantine "$HAPP_APP" >/dev/null 2>&1 || true
  else
    echo "Нет прав на запись в /Applications — использую sudo (потребуется пароль)..."
    sudo ditto "$src" "$HAPP_APP"
    sudo xattr -dr com.apple.quarantine "$HAPP_APP" >/dev/null 2>&1 || true
  fi

  if [ ! -d "$HAPP_APP" ]; then
    echo "[ERROR] Happ.app не появился в /Applications." >&2
    return 1
  fi

  echo "Размонтирую DMG..."
  hdiutil detach -quiet "$mnt" 2>/dev/null || hdiutil detach -quiet -force "$mnt" 2>/dev/null || true
  MOUNT_DIR=""
  return 0
}

echo "=== Happ + VPN-ярлыки для macOS ==="
echo "Режим       : $MODE"
echo "Архитектура : $ARCH"
echo "macOS       : $MACOS_VER"
case "$ARCH" in
  arm64|x86_64) ;;
  *) echo "[WARN] Неизвестная архитектура '$ARCH' — продолжаю с универсальным DMG." ;;
esac

echo
echo "=== [1/5] Happ ==="
if [ -d "$HAPP_APP" ]; then
  echo "Happ уже установлен: $HAPP_APP"
else
  LOCAL_DMG=""
  if [ -n "$SCRIPT_DIR" ]; then
    LOCAL_DMG="$SCRIPT_DIR/Happ.macOS.universal.dmg"
  fi
  if [ -n "$LOCAL_DMG" ] && is_valid_dmg "$LOCAL_DMG"; then
    echo "Найден локальный DMG рядом со скриптом: $LOCAL_DMG"
    DMG_PATH="$LOCAL_DMG"
  else
    DMG_PATH="$TMP_DIR/Happ.macOS.universal.dmg"
    if ! download_dmg "$DMG_PATH"; then
      echo "[ERROR] Не удалось скачать Happ.macOS.universal.dmg ни с Yandex Cloud, ни с GitHub." >&2
      echo "Проверь интернет или положи Happ.macOS.universal.dmg рядом со скриптом и повтори запуск." >&2
      exit 1
    fi
  fi

  if ! install_happ_from_dmg "$DMG_PATH"; then
    echo "[ERROR] Установка Happ из DMG не удалась." >&2
    exit 1
  fi
  echo "Happ установлен: $HAPP_APP"
fi

echo
echo "=== [2/5] Запуск Happ и буфер обмена ==="
if [ -n "$SUB_URL" ]; then
  if [ "$IS_ROOT" -eq 1 ] && [ -n "${SUDO_USER:-}" ] && [ "${SUDO_USER:-}" != "root" ]; then
    _pbcopy_ok=0
    if printf '%s' "$SUB_URL" | sudo -u "$SUDO_USER" pbcopy 2>/dev/null; then _pbcopy_ok=1; fi
  else
    _pbcopy_ok=0
    if printf '%s' "$SUB_URL" | pbcopy 2>/dev/null; then _pbcopy_ok=1; fi
  fi
  if [ "$_pbcopy_ok" -eq 1 ]; then
    echo "Ссылка/ключ подписки скопированы в буфер обмена (вставь в Happ через Cmd+V)."
  else
    echo "[WARN] Не удалось скопировать в буфер обмена (pbcopy). Скопируй ключ вручную."
  fi
fi
if open -a Happ >/dev/null 2>&1 || open "$HAPP_APP" >/dev/null 2>&1; then
  echo "Happ запущен."
else
  echo "[WARN] Не удалось автоматически открыть Happ — открой его из Launchpad или папки Applications."
fi

cat <<'EOF'
Чеклист настройки Happ (GUI на macOS):
  1) Подписка: добавь подписку в Happ и вставь ключ/ссылку из буфера (Cmd+V).
  2) Режим туннеля: включи TUN (Sing-box).
  3) System Proxy: ВЫКЛ (Happ не должен менять системный прокси macOS).
EOF
case "$MODE" in
  chatgpt)
    cat <<'EOF'
  4) Per-App Proxy: включи и добавь нужные приложения (ChatGPT, Codex);
     ярлыки браузера работают через локальный SOCKS5 Happ 127.0.0.1:10808.
EOF
    ;;
  claude)
    cat <<'EOF'
  4) Per-App Proxy: для Claude.app на 2 минуты первого входа включи ПОЛНЫЙ TUN
     (без Per-App Proxy), чтобы не спалить RU IP при OAuth, потом верни
     Per-App Proxy и оставь там Claude.app.
     Ярлык браузера работает через локальный SOCKS5 Happ 127.0.0.1:10808.
EOF
    ;;
  both)
    cat <<'EOF'
  4) Per-App Proxy: включи и добавь нужные приложения (ChatGPT, Codex, Claude);
     ярлыки браузера работают через локальный SOCKS5 Happ 127.0.0.1:10808.
     [ВАЖНО для Claude.app]: на 2 минуты первого входа включи ПОЛНЫЙ TUN
     (без Per-App Proxy), чтобы не спалить RU IP при OAuth, потом верни
     Per-App Proxy и оставь там Claude.app.
EOF
    ;;
esac
cat <<'EOF'
  5) Сервер: выбери конкретную страну (например, Germany | AI или USA | AI), НЕ Auto.
  6) Включи автоподключение при запуске Happ (последний сервер / auto-connect).
EOF

echo
echo "=== [3/5] Поиск Chromium-браузера ==="
BROWSER=""
for base in "/Applications" "$REAL_HOME/Applications"; do
  for rel in \
    "Google Chrome.app/Contents/MacOS/Google Chrome" \
    "Brave Browser.app/Contents/MacOS/Brave Browser" \
    "Microsoft Edge.app/Contents/MacOS/Microsoft Edge" \
    "Yandex.app/Contents/MacOS/Yandex" \
    "Yandex Browser.app/Contents/MacOS/Yandex Browser" \
    "Arc.app/Contents/MacOS/Arc" \
    "Chromium.app/Contents/MacOS/Chromium"
  do
    if [ -x "$base/$rel" ]; then
      BROWSER="$base/$rel"
      break 2
    fi
  done
done

if [ -n "$BROWSER" ]; then
  echo "Найден браузер: $BROWSER"
else
  echo "[WARN] Chromium-браузер не найден в /Applications или ~/Applications."
  echo "       Установи Chrome, Brave, Edge, Yandex, Arc или Chromium и запусти скрипт ещё раз."
fi

create_vpn_app() {
  local app_name="$1"
  local exec_name="$2"
  local bundle_id="$3"
  local profile_subdir="$4"
  local target_url="$5"
  local is_app_mode="$6"   # 0 | 1
  local app_path="$DESKTOP/$app_name.app"
  local macos_dir="$app_path/Contents/MacOS"
  local launcher="$macos_dir/$exec_name"
  local plist="$app_path/Contents/Info.plist"

  rm -rf "$app_path"
  mkdir -p "$macos_dir"

  cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>ru</string>
  <key>CFBundleDisplayName</key>
  <string>$app_name</string>
  <key>CFBundleName</key>
  <string>$app_name</string>
  <key>CFBundleExecutable</key>
  <string>$exec_name</string>
  <key>CFBundleIdentifier</key>
  <string>$bundle_id</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>10.15</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
EOF

  {
    printf '%s\n' '#!/bin/bash'
    printf '%s\n' '# Создано deploy-happ-mac.sh: прямой exec браузера со строгим SOCKS5 Kill Switch.'
    printf 'BROWSER=%s\n' "$BROWSER_Q"
    printf 'PROFILE_DIR="$HOME/%s"\n' "$profile_subdir"
    cat <<'EOF'
if [ ! -x "$BROWSER" ]; then
  osascript -e 'display alert "VPN-ярлык" message "Браузер не найден. Перезапустите deploy-happ-mac.sh, чтобы пересоздать ярлыки."' >/dev/null 2>&1 || true
  exit 1
fi
mkdir -p "$PROFILE_DIR" 2>/dev/null || true
exec "$BROWSER" \
  --user-data-dir="$PROFILE_DIR" \
  --proxy-server="socks5://127.0.0.1:10808" \
  --host-resolver-rules="MAP * ~NOTFOUND , EXCLUDE 127.0.0.1, EXCLUDE localhost" \
  --proxy-bypass-list="127.0.0.1;localhost;::1" \
  --no-first-run \
EOF
    if [ "$is_app_mode" = "1" ]; then
      printf '  --app="%s"\n' "$target_url"
    else
      printf '  "%s"\n' "$target_url"
    fi
  } > "$launcher"

  chmod +x "$launcher"
  xattr -dr com.apple.quarantine "$app_path" >/dev/null 2>&1 || true
  if command -v codesign >/dev/null 2>&1; then
    codesign --force --deep --sign - "$app_path" >/dev/null 2>&1 || true
  fi

  if [ "$IS_ROOT" -eq 1 ] && [ -n "${SUDO_USER:-}" ] && [ "${SUDO_USER:-}" != "root" ]; then
    chown -R "$SUDO_USER" "$app_path" 2>/dev/null || true
  fi
}

echo
echo "=== [4/5] VPN-ярлыки на Рабочем столе ==="
mkdir -p "$DESKTOP"
CREATED_APPS=""
PROFILES_INFO=""
if [ -n "$BROWSER" ]; then
  BROWSER_Q="$(printf '%q' "$BROWSER")"
  echo "Созданы:"
  if [ "$MODE" = "chatgpt" ] || [ "$MODE" = "both" ]; then
    create_vpn_app "AI-Browser (VPN)" "AI-Browser" "local.ai-browser-vpn" ".ai-browser-vpn" "https://chatgpt.com" "0"
    create_vpn_app "ChatGPT Web (VPN)" "ChatGPT-Web" "local.chatgpt-web-vpn" ".ai-browser-vpn" "https://chatgpt.com" "1"
    echo "  $DESKTOP/AI-Browser (VPN).app   — полный браузер (профиль ~/.ai-browser-vpn)"
    echo "  $DESKTOP/ChatGPT Web (VPN).app  — окно ChatGPT (--app=https://chatgpt.com)"
    CREATED_APPS="AI-Browser (VPN).app, ChatGPT Web (VPN).app"
    PROFILES_INFO="$CHATGPT_PROFILE_DIR"
  fi
  if [ "$MODE" = "claude" ] || [ "$MODE" = "both" ]; then
    create_vpn_app "Claude Web (VPN)" "Claude-Web" "local.claude-web-vpn" ".claude-browser-vpn" "https://claude.ai" "1"
    echo "  $DESKTOP/Claude Web (VPN).app   — окно Claude (профиль ~/.claude-browser-vpn, --app=https://claude.ai)"
    if [ -n "$CREATED_APPS" ]; then
      CREATED_APPS="$CREATED_APPS, Claude Web (VPN).app"
      PROFILES_INFO="$PROFILES_INFO, $CLAUDE_PROFILE_DIR"
    else
      CREATED_APPS="Claude Web (VPN).app"
      PROFILES_INFO="$CLAUDE_PROFILE_DIR"
    fi
  fi
  echo "Все созданные ярлыки используют строгий SOCKS5 Kill Switch: socks5://127.0.0.1:10808."
else
  echo "[WARN] Ярлыки не созданы — нет Chromium-браузера."
fi

echo
echo "=== [5/5] Десктоп-приложения и проверка портов Happ ==="
if [ "$MODE" = "chatgpt" ] || [ "$MODE" = "both" ]; then
  if [ "$MACOS_MAJOR" -ge 14 ]; then
    if [ -d "/Applications/ChatGPT.app" ] || [ -d "$REAL_HOME/Applications/ChatGPT.app" ]; then
      echo "ChatGPT Desktop найден ($ARCH, macOS $MACOS_VER)."
      echo "  Важно: при первом входе ChatGPT Desktop откроет браузер по умолчанию (без VPN)."
      echo "  Скопируй OAuth-ссылку из его адресной строки и открой её в 'AI-Browser (VPN).app'."
    else
      echo "ChatGPT Desktop (/Applications/ChatGPT.app) не установлен."
      echo "  Официальная установка для macOS >= 14 ($ARCH):"
      echo "    - скачать с официального сайта OpenAI: https://openai.com/chatgpt/download/"
      echo "    - или через Homebrew: brew install --cask chatgpt"
      echo "  После установки: первый вход откроет браузер по умолчанию — скопируй OAuth-ссылку"
      echo "  из адресной строки и вставь её в 'AI-Browser (VPN).app'."
    fi
    if [ "$ARCH" = "x86_64" ]; then
      echo "  [ВАЖНО для Intel] OpenAI объявила конец поддержки ChatGPT Desktop на Intel (x86_64) — 15.01.2027."
      echo "  После этой даты приложение продолжит работать без обновлений; держи 'ChatGPT Web (VPN).app' как запасной."
    fi
  else
    echo "ChatGPT Desktop не поддерживается на macOS $MACOS_VER (нужна macOS 14 Sonoma или новее)."
    echo "  Используй 'ChatGPT Web (VPN).app' — окно ChatGPT через защищённый SOCKS5 Happ."
  fi
fi

if [ "$MODE" = "claude" ] || [ "$MODE" = "both" ]; then
  if [ -d "/Applications/Claude.app" ] || [ -d "$REAL_HOME/Applications/Claude.app" ]; then
    echo "Claude Desktop найден (/Applications/Claude.app)."
  else
    echo "Claude Desktop (/Applications/Claude.app) не установлен."
    echo "  Официальная установка:"
    echo "    - скачать с сайта Anthropic: https://claude.ai/download"
    echo "    - или через Homebrew: brew install --cask claude"
  fi
  echo "  [ВАЖНО для Claude.app] На 2 минуты первого входа включи в Happ ПОЛНЫЙ TUN"
  echo "  (без Per-App Proxy), чтобы не спалить RU IP при OAuth."
  echo "  После входа верни Per-App Proxy и оставь там Claude.app."
fi

SOCKS_UP=0
HTTP_UP=0
if nc -z -G 1 127.0.0.1 10808 >/dev/null 2>&1; then
  SOCKS_UP=1
fi
if nc -z -G 1 127.0.0.1 10809 >/dev/null 2>&1; then
  HTTP_UP=1
fi

echo
echo "==================== ИТОГ ===================="
echo "Режим         : $MODE"
if [ -d "$HAPP_APP" ]; then
  echo "Happ          : установлен ($HAPP_APP)"
else
  echo "Happ          : НЕ найден"
fi
if [ -n "$BROWSER" ]; then
  echo "Браузер       : $BROWSER"
  echo "Ярлыки        : $CREATED_APPS (на Рабочем столе)"
  echo "Профили       : $PROFILES_INFO"
else
  echo "Ярлыки        : не созданы (не найден Chromium-браузер)"
fi
if [ "$SOCKS_UP" -eq 1 ]; then
  echo "Порт 10808    : активен (SOCKS5 127.0.0.1:10808)"
else
  echo "Порт 10808    : НЕ активен (SOCKS5 127.0.0.1:10808)"
fi
if [ "$HTTP_UP" -eq 1 ]; then
  echo "Порт 10809    : активен (HTTP 127.0.0.1:10809)"
else
  echo "Порт 10809    : НЕ активен (HTTP 127.0.0.1:10809)"
fi
echo
if [ "$SOCKS_UP" -eq 1 ]; then
  echo "Прокси Happ активен — VPN-ярлыки готовы к работе."
else
  echo "[!] Порты Happ пока не активны: открой Happ, выбери страну (НЕ Auto) и нажми Connect."
  echo "    Созданные ярлыки ($CREATED_APPS) работают ТОЛЬКО когда Happ подключён."
fi
echo "Напоминание: держи Happ включённым (конкретная страна, НЕ Auto + автоподключение)."
echo "Если интернет или прокси сломались — запусти fix-internet-mac.sh."
echo "Готово."
