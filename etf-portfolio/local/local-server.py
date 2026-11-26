#!/usr/bin/env python3
"""ETF Portfolio - developer test server (any OS). Windows users: use the portable ETF Portfolio.exe.

Needs only Python 3, nothing to install. It:
  - serves the app on http://localhost:8765 (only reachable from this computer),
  - fetches live prices from Yahoo Finance (like proxy.php does online),
  - saves your portfolio to a file on disk (default: ~/ETF Portfolio/portfolio.json)
    and keeps a daily backup of the last 30 days in the "backups" folder next to it.

Data folder: put a different path in "data-folder.txt" next to the app files, or in
~/Library/Application Support/ETF Portfolio/data-folder.txt (Mac), e.g. a NAS folder.

Start:  python3 local-server.py          (opens your browser)
        python3 local-server.py --app    (used by the desktop app: no browser, stops
                                          by itself a few minutes after the app window closes)
"""
import argparse
import datetime
import glob
import json
import os
import re
import shutil
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import webbrowser
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer

APP_ID = 'etf-portfolio'
VERSION = '1.2.0'
APP_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FIRST_PORT = 8765
IDLE_SECONDS = int(os.environ.get('ETFP_IDLE_SECONDS', '300'))
MAX_BYTES = 5 * 1024 * 1024
KEEP_BACKUPS = 30
RANGES = {'1d', '5d', '1mo', '3mo', '6mo', '1y', '2y', '5y', '10y', 'max'}
INTERVALS = {'1m', '5m', '15m', '30m', '60m', '1d', '1wk', '1mo'}
SYMBOL_RE = re.compile(r'^[A-Za-z0-9.\-=^]{1,20}$')
UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36'


def find_data_dir():
    env = os.environ.get('ETFP_DATA_DIR')
    if env:
        return os.path.expanduser(env)
    for cfg in (os.path.join(APP_DIR, 'data-folder.txt'),
                os.path.expanduser('~/Library/Application Support/ETF Portfolio/data-folder.txt')):
        try:
            with open(cfg, encoding='utf-8-sig') as f:
                path = f.read().strip().strip('"')
            if path:
                return os.path.expanduser(path)
        except OSError:
            pass
    # Home folder, not Documents: Documents is often synced to iCloud / OneDrive (online).
    return os.path.join(os.path.expanduser('~'), 'ETF Portfolio')


DATA_DIR = find_data_dir()
DATA_FILE = os.path.join(DATA_DIR, 'portfolio.json')
BACKUP_DIR = os.path.join(DATA_DIR, 'backups')

_cache = {}
_cache_lock = threading.Lock()
_file_lock = threading.Lock()
_last_seen = [time.time()]


class DataError(Exception):
    def __init__(self, code, msg):
        super().__init__(msg)
        self.code = code


def _updated_at(obj):
    return str(obj.get('updatedAt') or '') if isinstance(obj, dict) else ''


def read_data():
    if not os.path.isdir(DATA_DIR):
        raise DataError(503, f'Data folder not reachable: {DATA_DIR}')
    if not os.path.isfile(DATA_FILE):
        return b'{"empty": true}'
    with _file_lock, open(DATA_FILE, 'rb') as f:
        return f.read()


def write_data(body, force=False, base=''):
    try:
        incoming = json.loads(body)
    except ValueError:
        raise DataError(400, 'Invalid data')
    if not isinstance(incoming, dict) or not isinstance(incoming.get('transactions'), list):
        raise DataError(400, 'Invalid data')
    if not os.path.isdir(DATA_DIR):
        raise DataError(503, f'Data folder not reachable: {DATA_DIR}')
    with _file_lock:
        if os.path.isfile(DATA_FILE):
            try:
                with open(DATA_FILE, 'rb') as f:
                    current = json.loads(f.read())
            except (OSError, ValueError):
                current = None
            # Never overwrite changes made elsewhere (e.g. your other laptop via a NAS folder):
            # the window says which version it last saw; if the file changed since, refuse.
            if not force:
                stamp = _updated_at(current)
                if (base and stamp != base) or (not base and stamp > _updated_at(incoming)):
                    raise DataError(409, 'The data file was changed elsewhere')
            os.makedirs(BACKUP_DIR, exist_ok=True)
            backup = os.path.join(BACKUP_DIR, f'portfolio-{datetime.date.today().isoformat()}.json')
            if not os.path.exists(backup):
                shutil.copy2(DATA_FILE, backup)
                for old in sorted(glob.glob(os.path.join(BACKUP_DIR, 'portfolio-*.json')))[:-KEEP_BACKUPS]:
                    try:
                        os.remove(old)
                    except OSError:
                        pass
        tmp = DATA_FILE + '.tmp'
        with open(tmp, 'wb') as f:
            f.write(body)
        os.replace(tmp, DATA_FILE)


def fetch_chart(symbol, rng, interval):
    """Return (status, body bytes) for a Yahoo chart request, with a short cache."""
    key = (symbol, rng, interval)
    ttl = 60 if rng in ('1d', '5d') else 6 * 3600
    with _cache_lock:
        hit = _cache.get(key)
    if hit and time.time() - hit[0] < ttl:
        return 200, hit[1]
    query = urllib.parse.urlencode({'range': rng, 'interval': interval, 'events': 'div|split', 'includePrePost': 'false'})
    last = 0
    for host in ('query1', 'query2'):
        url = f'https://{host}.finance.yahoo.com/v8/finance/chart/{urllib.parse.quote(symbol)}?{query}'
        try:
            req = urllib.request.Request(url, headers={'User-Agent': UA, 'Accept': 'application/json'})
            with urllib.request.urlopen(req, timeout=12) as resp:
                body = resp.read()
            json.loads(body)  # make sure it is valid JSON before caching
            with _cache_lock:
                _cache[key] = (time.time(), body)
            return 200, body
        except urllib.error.HTTPError as e:
            last = e.code
        except Exception:  # network error, timeout, bad JSON
            last = 0
    if hit:  # serve stale data rather than nothing
        return 200, hit[1]
    return 502, json.dumps({'chart': {'result': None, 'error': {'description': f'Upstream error {last}'}}}).encode()


class Handler(SimpleHTTPRequestHandler):
    app_mode = False

    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=APP_DIR, **kwargs)

    def log_message(self, fmt, *args):  # keep the window quiet
        pass

    def end_headers(self):
        self.send_header('Cache-Control', 'no-store')
        super().end_headers()

    def _json(self, code, body):
        if not isinstance(body, (bytes, bytearray)):
            body = json.dumps(body).encode()
        self.send_response(code)
        self.send_header('Content-Type', 'application/json; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _allowed(self):
        """Only this computer's browser, on this server's own address (blocks other
        websites and DNS-rebinding tricks from reading or changing your data)."""
        port = self.server.server_address[1]
        hosts = {f'localhost:{port}', f'127.0.0.1:{port}', f'[::1]:{port}'}
        if (self.headers.get('Host') or '').lower() not in hosts:
            return False
        origin = (self.headers.get('Origin') or '').lower()
        return not origin or origin in {f'http://{h}' for h in hosts}

    def _has_key(self):
        # A custom header can't be sent cross-site without a CORS preflight, which we never allow.
        return bool(self.headers.get('X-Sync-Key'))

    def do_GET(self):
        _last_seen[0] = time.time()
        if not self._allowed():
            return self._json(403, {'error': 'Forbidden'})
        url = urllib.parse.urlsplit(self.path)
        path = url.path
        if path == '/__app/info':
            return self._json(200, {'app': APP_ID, 'version': VERSION, 'dataFile': DATA_FILE, 'appMode': self.app_mode})
        if path == '/__app/ping':
            return self._json(200, {'ok': True})
        if path.endswith('/proxy.php'):
            qs = urllib.parse.parse_qs(url.query)
            symbol = qs.get('symbol', [''])[0].strip()
            rng = qs.get('range', ['1d'])[0]
            interval = qs.get('interval', ['15m'])[0]
            if not SYMBOL_RE.match(symbol) or rng not in RANGES or interval not in INTERVALS:
                return self._json(400, {'chart': {'result': None, 'error': {'description': 'Bad parameters'}}})
            return self._json(*fetch_chart(symbol, rng, interval))
        if path.endswith('/sync.php'):
            if not self._has_key():
                return self._json(403, {'error': 'Forbidden'})
            try:
                return self._json(200, read_data())
            except DataError as e:
                return self._json(e.code, {'error': str(e)})
            except OSError as e:
                return self._json(500, {'error': f'Could not read data file: {e}'})
        if path.startswith('/local/') or path.endswith('.php') or path.endswith('data-folder.txt'):
            return self._json(404, {'error': 'Not found'})
        return super().do_GET()

    def do_POST(self):
        _last_seen[0] = time.time()
        if not self._allowed() or not self._has_key():
            return self._json(403, {'error': 'Forbidden'})
        path = urllib.parse.urlsplit(self.path).path
        if path.endswith('/sync.php'):
            length = int(self.headers.get('Content-Length') or 0)
            if length <= 0 or length > MAX_BYTES:
                return self._json(413, {'error': 'Too large'})
            body = self.rfile.read(length)
            try:
                write_data(body, force=self.headers.get('X-Force') == '1', base=self.headers.get('X-Base-Updated-At') or '')
                return self._json(200, {'ok': True, 'savedAt': datetime.datetime.now().isoformat(timespec='seconds')})
            except DataError as e:
                return self._json(e.code, {'error': str(e)})
            except OSError as e:
                return self._json(500, {'error': f'Could not write data file: {e}'})
        if path == '/__app/quit':
            self._json(200, {'ok': True})
            threading.Thread(target=self.server.shutdown, daemon=True).start()
            return None
        return self._json(405, {'error': 'Method not allowed'})


def main():
    ap = argparse.ArgumentParser(description='ETF Portfolio local server')
    ap.add_argument('--app', action='store_true', help='desktop-app mode: no browser, stop when idle')
    ap.add_argument('--no-browser', action='store_true')
    args = ap.parse_args()
    Handler.app_mode = args.app
    try:
        os.makedirs(DATA_DIR, exist_ok=True)
    except OSError:
        pass  # reported to the app as "data folder not reachable"
    server = None
    for port in range(FIRST_PORT, FIRST_PORT + 10):
        try:
            server = ThreadingHTTPServer(('127.0.0.1', port), Handler)
            break
        except OSError:
            continue
    if server is None:
        print('Could not start: ports 8765-8774 are all busy.')
        sys.exit(1)
    url = f'http://localhost:{port}/'
    if args.app:
        def watchdog():
            while True:
                time.sleep(5)
                if time.time() - _last_seen[0] > IDLE_SECONDS:
                    server.shutdown()
                    return
        threading.Thread(target=watchdog, daemon=True).start()
    else:
        print('=' * 64)
        print(' ETF Portfolio is running on this computer only')
        print(f' Open:  {url}')
        print(f' Data:  {DATA_FILE}')
        print(' To stop: close this window or press Ctrl+C.')
        print('=' * 64)
        if not args.no_browser and os.environ.get('ETFP_NO_BROWSER') != '1':
            threading.Timer(0.8, webbrowser.open, [url]).start()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print('\nStopped.')
    finally:
        server.server_close()


if __name__ == '__main__':
    main()
