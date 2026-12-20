#!/bin/bash
#
# fix-internet-mac.sh — аварийный сброс VPN/прокси на macOS. DNS НЕ трогает!
# Останавливает Happ / sing-box / xray / mihomo и выключает системные
# Web Proxy, Secure Web Proxy и SOCKS Proxy, только если они включены
# и указывают на 127.0.0.1 или localhost.
#
# Запуск: bash fix-internet-mac.sh
# (для networksetup при необходимости запросит пароль sudo)
#
set -u

SUDO=""
if [ "$(id -u)" -ne 0 ]; then
  SUDO="sudo"
fi

echo "=== Аварийный сброс Happ / прокси (macOS) ==="

if ! command -v networksetup >/dev/null 2>&1; then
  echo "[ERROR] networksetup не найден — этот скрипт только для macOS." >&2
  exit 1
fi

echo
echo "Останавливаю процессы Happ / sing-box / xray / mihomo..."
if command -v osascript >/dev/null 2>&1; then
  osascript -e 'quit app "Happ"' >/dev/null 2>&1 || true
fi
for proc in Happ sing-box xray mihomo; do
  if pgrep -ix "$proc" >/dev/null 2>&1; then
    echo "  Останавливаю: $proc"
    pkill -ix "$proc" 2>/dev/null || true
  fi
done
sleep 1

SERVICES_OUT="$(networksetup -listallnetworkservices 2>/dev/null || true)"
if [ -z "$SERVICES_OUT" ]; then
  echo "[ERROR] Не удалось получить список сетевых сервисов (networksetup)." >&2
  exit 1
fi

CHANGED=0
FOUND_ENABLED=0
FAILED=0

disable_proxy_if_local() {
  local svc="$1"
  local get_cmd="$2"
  local set_cmd="$3"
  local label="$4"
  local info enabled server server_lc

  info="$(LC_ALL=C networksetup "$get_cmd" "$svc" 2>/dev/null || true)"
  [ -n "$info" ] || return 0

  enabled="$(printf '%s\n' "$info" | awk -F': ' '/^Enabled:/ {print tolower($2); exit}')"
  case "$enabled" in
    yes|on|1|true) ;;
    *) return 0 ;;
  esac

  server="$(printf '%s\n' "$info" | awk -F': ' '/^Server:/ {print $2; exit}')"
  server_lc="$(printf '%s' "$server" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"

  case "$server_lc" in
    127.0.0.1|localhost|::1|\[::1\])
      echo "  [$svc] $label включён на $server — выключаю..."
      if $SUDO networksetup "$set_cmd" "$svc" off >/dev/null 2>&1; then
        CHANGED=$((CHANGED + 1))
      else
        FAILED=$((FAILED + 1))
        echo "  [WARN] Не удалось выключить $label для '$svc' (нужны права администратора?)."
      fi
      ;;
    *)
      FOUND_ENABLED=$((FOUND_ENABLED + 1))
      echo "  [$svc] $label включён, но указывает на '$server' — НЕ трогаю."
      ;;
  esac
}

echo
echo "Проверяю системные прокси (DNS не трогаю)..."
while IFS= read -r svc; do
  [ -n "$svc" ] || continue
  case "$svc" in
    \**) continue ;;  # отключённый сервис (со звёздочкой)
  esac
  disable_proxy_if_local "$svc" "-getwebproxy" "-setwebproxystate" "Web Proxy"
  disable_proxy_if_local "$svc" "-getsecurewebproxy" "-setsecurewebproxystate" "Secure Web Proxy"
  disable_proxy_if_local "$svc" "-getsocksfirewallproxy" "-setsocksfirewallproxystate" "SOCKS Proxy"
done <<< "$(printf '%s\n' "$SERVICES_OUT" | tail -n +2)"

echo
if [ "$FAILED" -gt 0 ]; then
  echo "Часть локальных прокси выключить не удалось (ошибок: $FAILED). Запусти из Terminal: sudo bash fix-internet-mac.sh"
elif [ "$CHANGED" -gt 0 ]; then
  echo "Готово: выключено локальных прокси-настроек: $CHANGED."
elif [ "$FOUND_ENABLED" -gt 0 ]; then
  echo "Локальные прокси не менялись (включённые прокси указывают на другие серверы)."
else
  echo "Готово: включённых системных Web/Secure Web/SOCKS прокси не найдено."
fi
echo "Процессы Happ / sing-box / xray / mihomo остановлены (если были запущены)."
echo "DNS и настройки сетевых адаптеров не изменялись."
echo "Если интернет не появился — переподключи Wi-Fi/Ethernet. При ошибке прав запусти: sudo bash fix-internet-mac.sh"
