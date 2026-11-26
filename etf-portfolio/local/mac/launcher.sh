#!/bin/bash
# ETF Portfolio - Mac app launcher (Contents/MacOS/ETF Portfolio inside the .app).
# Starts the local server if needed, then opens the app in its own window.
APP_DIR="$(cd "$(dirname "$0")/../Resources/app" && pwd)"

find_server() {
  for p in 8765 8766 8767 8768 8769 8770 8771 8772 8773 8774; do
    if curl -s -m 1 --noproxy '*' "http://127.0.0.1:$p/__app/info" | grep -q '"app": *"etf-portfolio"'; then
      echo "$p"; return 0
    fi
  done
  return 1
}

PORT="$(find_server)"
if [ -z "$PORT" ]; then
  if ! command -v python3 >/dev/null 2>&1; then
    osascript -e 'display alert "ETF Portfolio needs Python 3" message "Install it from python.org (or accept the developer tools install), then open the app again."'
    exit 1
  fi
  nohup python3 "$APP_DIR/local/local-server.py" --app >/tmp/etf-portfolio-server.log 2>&1 &
  for _ in $(seq 1 60); do
    PORT="$(find_server)" && break
    sleep 0.25
  done
fi
if [ -z "$PORT" ]; then
  osascript -e 'display alert "ETF Portfolio could not start" message "Details: /tmp/etf-portfolio-server.log"'
  exit 1
fi

URL="http://localhost:$PORT/"
if [ -d "/Applications/Google Chrome.app" ]; then
  open -na "Google Chrome" --args --app="$URL" --window-size=1400,900
elif [ -d "/Applications/Microsoft Edge.app" ]; then
  open -na "Microsoft Edge" --args --app="$URL" --window-size=1400,900
else
  open "$URL"
fi
