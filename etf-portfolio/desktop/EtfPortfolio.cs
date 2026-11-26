// ETF Portfolio - portable Windows app (no installation).
//
// Double-click "ETF Portfolio.exe". It:
//   - starts a small web server that only this computer can reach (http://localhost:8765),
//   - opens the app in its own window (Microsoft Edge / Google Chrome "app" mode),
//   - fetches live prices from Yahoo Finance (ticker symbols only),
//   - saves your portfolio to data\portfolio.json next to the exe, with a copy of each
//     day's data kept for 30 days in data\backups,
//   - stops by itself a few minutes after the app window is closed.
// The whole folder is portable: move or copy it anywhere (C:\, USB drive, NAS) and the
// data goes with it. To keep the data elsewhere, put a folder path in data-folder.txt
// next to the exe.
//
// Build (see build-portable.sh): mcs -target:winexe -win32icon:icon.ico -r:System.dll EtfPortfolio.cs

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

[assembly: AssemblyTitle("ETF Portfolio")]
[assembly: AssemblyProduct("ETF Portfolio")]
[assembly: AssemblyDescription("Personal ETF portfolio tracker - runs on this computer only")]
[assembly: AssemblyVersion("1.3.0.0")]
[assembly: AssemblyFileVersion("1.3.0.0")]

static class Program
{
    const string AppId = "etf-portfolio";
    const string Version = "1.3.0";
    const int FirstPort = 8765;
    const int MaxBytes = 5 * 1024 * 1024;
    const int KeepBackups = 30;
    const string UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36";

    static int idleSeconds = 300;
    static string baseDir, appDir, appDirFull, dataDir, dataFile, backupDir, logFile;
    static HttpListener listener;
    static int port;
    static string[] okHosts, okOrigins;
    static long lastSeenTicks = DateTime.UtcNow.Ticks;
    static readonly object fileLock = new object();
    static readonly object logLock = new object();
    static readonly object cacheLock = new object();
    static readonly Dictionary<string, KeyValuePair<DateTime, string>> cache = new Dictionary<string, KeyValuePair<DateTime, string>>();
    static readonly HashSet<string> ranges = new HashSet<string> { "1d", "5d", "1mo", "3mo", "6mo", "1y", "2y", "5y", "10y", "max" };
    static readonly HashSet<string> intervals = new HashSet<string> { "1m", "5m", "15m", "30m", "60m", "1d", "1wk", "1mo" };
    static readonly Regex symbolRe = new Regex(@"^[A-Za-z0-9.\-=^]{1,20}$");
    static readonly Regex stampRe = new Regex("\"updatedAt\"\\s*:\\s*\"([^\"]*)\"");
    static readonly Regex txRe = new Regex("\"transactions\"\\s*:\\s*\\[");
    static readonly Dictionary<string, string> mime = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
    {
        { ".html", "text/html; charset=utf-8" }, { ".js", "application/javascript; charset=utf-8" },
        { ".css", "text/css; charset=utf-8" }, { ".json", "application/json; charset=utf-8" },
        { ".png", "image/png" }, { ".svg", "image/svg+xml" }, { ".ico", "image/x-icon" }, { ".txt", "text/plain; charset=utf-8" }
    };

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int MessageBoxW(IntPtr hWnd, string text, string caption, uint type);

    static void ShowError(string msg)
    {
        Log("ERROR: " + msg.Replace("\n", " "));
        try { MessageBoxW(IntPtr.Zero, msg, "ETF Portfolio", 0x10); }
        catch (Exception) { Console.Error.WriteLine(msg); } // not on Windows (tests)
    }

    [STAThread]
    static int Main()
    {
        baseDir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\', '/');
        appDir = Path.Combine(baseDir, "app");
        appDirFull = Path.GetFullPath(appDir).TrimEnd('\\', '/') + Path.DirectorySeparatorChar;
        logFile = Path.Combine(baseDir, "etf-portfolio.log");
        try
        {
            ServicePointManager.SecurityProtocol = (SecurityProtocolType)3072; // TLS 1.2
            int v;
            if (int.TryParse(Environment.GetEnvironmentVariable("ETFP_IDLE_SECONDS"), out v) && v > 0) idleSeconds = v;

            if (!File.Exists(Path.Combine(appDir, "index.html")))
            {
                ShowError("The \"app\" folder was not found next to ETF Portfolio.exe.\n\n" +
                          "Please unzip the whole download first (right-click the zip file > Extract All), " +
                          "then open ETF Portfolio.exe from the extracted folder.");
                return 1;
            }

            dataDir = FindDataDir();
            dataFile = Path.Combine(dataDir, "portfolio.json");
            backupDir = Path.Combine(dataDir, "backups");

            // Already running (from this folder)? Then just open another window.
            int running = FindRunningServer();
            if (running > 0) { OpenWindow(running); return 0; }

            using (var mutex = new Mutex(false, "Local\\ETFPortfolio-" + StableHash(baseDir.ToLowerInvariant())))
            {
                bool own;
                try { own = mutex.WaitOne(0); } catch (AbandonedMutexException) { own = true; }
                if (!own)
                {
                    for (int i = 0; i < 40; i++)
                    {
                        Thread.Sleep(250);
                        running = FindRunningServer();
                        if (running > 0) { OpenWindow(running); return 0; }
                    }
                    ShowError("ETF Portfolio is already starting. Please try again in a moment.");
                    return 1;
                }
                try { Directory.CreateDirectory(dataDir); }
                catch (Exception e) { Log("Cannot create data folder " + dataDir + ": " + e.Message); }

                if (!StartListener())
                {
                    ShowError("ETF Portfolio could not start: ports 8765-8774 are all in use.");
                    return 1;
                }
                Log("Started v" + Version + " on port " + port + ", data: " + dataFile);
                if (Environment.GetEnvironmentVariable("ETFP_NO_BROWSER") != "1") OpenWindow(port);

                using (new Timer(_ =>
                {
                    long last = Interlocked.Read(ref lastSeenTicks);
                    if ((DateTime.UtcNow - new DateTime(last, DateTimeKind.Utc)).TotalSeconds > idleSeconds)
                    {
                        Log("No window open for " + idleSeconds + "s: stopping.");
                        try { listener.Stop(); } catch (Exception) { }
                    }
                }, null, 5000, 5000))
                {
                    Serve();
                }
                try { listener.Close(); } catch (Exception) { }
                mutex.ReleaseMutex();
                Log("Stopped.");
            }
        }
        catch (Exception e)
        {
            ShowError("ETF Portfolio stopped because of an error:\n" + e.Message);
            return 1;
        }
        return 0;
    }

    // ------------------------------------------------------------------ setup helpers
    static string FindDataDir()
    {
        string env = Environment.GetEnvironmentVariable("ETFP_DATA_DIR");
        if (!string.IsNullOrEmpty(env)) return env;
        string cfg = Path.Combine(baseDir, "data-folder.txt");
        try
        {
            if (File.Exists(cfg))
            {
                string p = File.ReadAllText(cfg, Encoding.UTF8).Trim().Trim('"');
                if (p.Length > 0)
                {
                    p = Environment.ExpandEnvironmentVariables(p);
                    return Path.IsPathRooted(p) ? p : Path.GetFullPath(Path.Combine(baseDir, p));
                }
            }
        }
        catch (Exception e) { Log("Cannot read data-folder.txt: " + e.Message); }
        return Path.Combine(baseDir, "data");
    }

    static string StableHash(string s)
    {
        uint h = 2166136261;
        foreach (char c in s) { h ^= c; h *= 16777619; }
        return h.ToString("x8");
    }

    static bool StartListener()
    {
        for (int p = FirstPort; p < FirstPort + 10; p++)
        {
            var l = new HttpListener();
            l.Prefixes.Add("http://localhost:" + p + "/");
            try
            {
                l.Start();
                listener = l;
                port = p;
                okHosts = new[] { "localhost:" + p, "127.0.0.1:" + p, "[::1]:" + p };
                okOrigins = new[] { "http://localhost:" + p, "http://127.0.0.1:" + p, "http://[::1]:" + p };
                return true;
            }
            catch (Exception) { try { l.Close(); } catch (Exception) { } }
        }
        return false;
    }

    static int FindRunningServer()
    {
        string mine = JsonStr(dataFile);
        for (int p = FirstPort; p < FirstPort + 10; p++)
        {
            try
            {
                var r = (HttpWebRequest)WebRequest.Create("http://localhost:" + p + "/__app/info");
                r.Proxy = null;
                r.Timeout = 800;
                r.ReadWriteTimeout = 800;
                using (var resp = r.GetResponse())
                using (var sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                {
                    string t = sr.ReadToEnd();
                    if (t.Contains("\"app\":\"" + AppId + "\"") && t.Contains(mine)) return p;
                }
            }
            catch (Exception) { }
        }
        return 0;
    }

    static void OpenWindow(int p)
    {
        string url = "http://localhost:" + p + "/";
        var candidates = new List<string>();
        foreach (var folder in new[] { Environment.SpecialFolder.ProgramFilesX86, Environment.SpecialFolder.ProgramFiles })
        {
            string f = Environment.GetFolderPath(folder);
            if (!string.IsNullOrEmpty(f)) candidates.Add(Path.Combine(f, "Microsoft", "Edge", "Application", "msedge.exe"));
        }
        foreach (var folder in new[] { Environment.SpecialFolder.LocalApplicationData, Environment.SpecialFolder.ProgramFiles, Environment.SpecialFolder.ProgramFilesX86 })
        {
            string f = Environment.GetFolderPath(folder);
            if (!string.IsNullOrEmpty(f)) candidates.Add(Path.Combine(f, "Google", "Chrome", "Application", "chrome.exe"));
        }
        foreach (string browser in candidates)
        {
            if (!File.Exists(browser)) continue;
            try
            {
                Process.Start(new ProcessStartInfo(browser, "--app=" + url + " --window-size=1400,900") { UseShellExecute = false });
                return;
            }
            catch (Exception e) { Log("Could not start " + browser + ": " + e.Message); }
        }
        try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); }
        catch (Exception e) { ShowError("Please open this address in your browser:\n" + url + "\n\n(" + e.Message + ")"); }
    }

    static void Log(string msg)
    {
        lock (logLock)
        {
            try
            {
                if (File.Exists(logFile) && new FileInfo(logFile).Length > 1024 * 1024) File.Delete(logFile);
                File.AppendAllText(logFile, DateTime.Now.ToString("s") + " " + msg + Environment.NewLine, new UTF8Encoding(false));
            }
            catch (Exception) { } // read-only folder: no log
        }
    }

    static string JsonStr(string s)
    {
        var sb = new StringBuilder("\"");
        foreach (char c in s ?? "")
        {
            if (c == '\\') sb.Append("\\\\");
            else if (c == '"') sb.Append("\\\"");
            else if (c < 0x20) sb.Append("\\u").Append(((int)c).ToString("x4"));
            else sb.Append(c);
        }
        return sb.Append('"').ToString();
    }

    // ------------------------------------------------------------------ HTTP
    static void Serve()
    {
        while (listener.IsListening)
        {
            HttpListenerContext ctx;
            try { ctx = listener.GetContext(); }
            catch (Exception) { break; } // stopped
            ThreadPool.QueueUserWorkItem(o => Handle((HttpListenerContext)o), ctx);
        }
    }

    static void Send(HttpListenerResponse res, int code, string type, byte[] bytes)
    {
        res.StatusCode = code;
        res.ContentType = type;
        res.AddHeader("Cache-Control", "no-store");
        res.ContentLength64 = bytes.Length;
        res.OutputStream.Write(bytes, 0, bytes.Length);
    }

    static void Json(HttpListenerResponse res, int code, string json)
    {
        Send(res, code, "application/json; charset=utf-8", Encoding.UTF8.GetBytes(json));
    }

    static string Error(string msg) { return "{\"error\":" + JsonStr(msg) + "}"; }

    static void Handle(HttpListenerContext ctx)
    {
        var req = ctx.Request;
        var res = ctx.Response;
        Interlocked.Exchange(ref lastSeenTicks, DateTime.UtcNow.Ticks);
        try
        {
            string path = req.Url.AbsolutePath;
            string method = req.HttpMethod;
            // Only this computer's browser, on this server's own address: blocks other websites
            // and DNS-rebinding tricks from reading or changing your data.
            bool ok = req.IsLocal && Array.IndexOf(okHosts, (req.UserHostName ?? "").ToLowerInvariant()) >= 0;
            string origin = req.Headers["Origin"];
            if (!string.IsNullOrEmpty(origin) && Array.IndexOf(okOrigins, origin.ToLowerInvariant()) < 0) ok = false;
            // A custom header can't be sent cross-site without a CORS preflight, which is never allowed.
            bool hasKey = !string.IsNullOrEmpty(req.Headers["X-Sync-Key"]);

            if (!ok) { Json(res, 403, Error("Forbidden")); return; }

            if (path == "/__app/info")
            {
                Json(res, 200, "{\"app\":\"" + AppId + "\",\"version\":\"" + Version + "\",\"dataFile\":" + JsonStr(dataFile) + ",\"appMode\":true,\"portable\":true}");
            }
            else if (path == "/__app/ping")
            {
                Json(res, 200, "{\"ok\":true}");
            }
            else if (path == "/__app/quit" && method == "POST" && hasKey)
            {
                Json(res, 200, "{\"ok\":true}");
                new Thread(() => { Thread.Sleep(300); try { listener.Stop(); } catch (Exception) { } }).Start();
            }
            else if (path.EndsWith("/proxy.php", StringComparison.Ordinal))
            {
                string sym = (req.QueryString["symbol"] ?? "").Trim();
                string range = req.QueryString["range"] ?? "1d";
                string interval = req.QueryString["interval"] ?? "15m";
                if (!symbolRe.IsMatch(sym) || !ranges.Contains(range) || !intervals.Contains(interval))
                    Json(res, 400, "{\"chart\":{\"result\":null,\"error\":{\"description\":\"Bad parameters\"}}}");
                else
                {
                    int code;
                    string body = GetChart(sym, range, interval, out code);
                    Json(res, code, body);
                }
            }
            else if (path.EndsWith("/sync.php", StringComparison.Ordinal))
            {
                if (!hasKey) Json(res, 403, Error("Forbidden"));
                else if (method == "POST") HandleSave(req, res);
                else HandleLoad(res);
            }
            else ServeStatic(path, res);
        }
        catch (Exception e)
        {
            Log("Request failed: " + e.Message);
            try { Json(res, 500, Error("Server error")); } catch (Exception) { }
        }
        finally
        {
            try { res.Close(); } catch (Exception) { }
        }
    }

    static void ServeStatic(string path, HttpListenerResponse res)
    {
        string rel = Uri.UnescapeDataString(path).TrimStart('/');
        if (rel.Length == 0) rel = "index.html";
        string full;
        try { full = Path.GetFullPath(Path.Combine(appDir, rel.Replace('/', Path.DirectorySeparatorChar))); }
        catch (Exception) { Json(res, 404, Error("Not found")); return; }
        if (!full.StartsWith(appDirFull, StringComparison.OrdinalIgnoreCase) || !File.Exists(full))
        {
            Json(res, 404, Error("Not found"));
            return;
        }
        string type;
        if (!mime.TryGetValue(Path.GetExtension(full), out type)) type = "application/octet-stream";
        Send(res, 200, type, File.ReadAllBytes(full));
    }

    // ------------------------------------------------------------------ prices
    static string GetChart(string sym, string range, string interval, out int code)
    {
        string key = sym + "|" + range + "|" + interval;
        int ttl = (range == "1d" || range == "5d") ? 60 : 6 * 3600;
        KeyValuePair<DateTime, string> hit;
        bool have;
        lock (cacheLock) have = cache.TryGetValue(key, out hit);
        if (have && (DateTime.UtcNow - hit.Key).TotalSeconds < ttl) { code = 200; return hit.Value; }
        int last = 0;
        foreach (string host in new[] { "query1", "query2" })
        {
            string url = "https://" + host + ".finance.yahoo.com/v8/finance/chart/" + Uri.EscapeDataString(sym) +
                         "?range=" + range + "&interval=" + interval + "&events=div%7Csplit&includePrePost=false";
            try
            {
                var r = (HttpWebRequest)WebRequest.Create(url);
                r.UserAgent = UA;
                r.Accept = "application/json";
                r.Timeout = 12000;
                r.ReadWriteTimeout = 12000;
                r.AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate;
                using (var resp = r.GetResponse())
                using (var sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                {
                    string body = sr.ReadToEnd();
                    if (body.TrimStart().StartsWith("{", StringComparison.Ordinal))
                    {
                        lock (cacheLock) cache[key] = new KeyValuePair<DateTime, string>(DateTime.UtcNow, body);
                        code = 200;
                        return body;
                    }
                }
            }
            catch (WebException we)
            {
                var hr = we.Response as HttpWebResponse;
                if (hr != null) last = (int)hr.StatusCode;
            }
            catch (Exception) { }
        }
        if (have) { code = 200; return hit.Value; } // stale data rather than nothing
        code = 502;
        return "{\"chart\":{\"result\":null,\"error\":{\"description\":\"Upstream error " + last + "\"}}}";
    }

    // ------------------------------------------------------------------ data file
    static string Stamp(string json)
    {
        var m = stampRe.Match(json ?? "");
        return m.Success ? m.Groups[1].Value : "";
    }

    static void HandleLoad(HttpListenerResponse res)
    {
        if (!Directory.Exists(dataDir)) { Json(res, 503, Error("Data folder not reachable: " + dataDir)); return; }
        string text;
        lock (fileLock) text = File.Exists(dataFile) ? File.ReadAllText(dataFile, Encoding.UTF8) : "{\"empty\":true}";
        Json(res, 200, text);
    }

    static void HandleSave(HttpListenerRequest req, HttpListenerResponse res)
    {
        if (req.ContentLength64 <= 0 || req.ContentLength64 > MaxBytes) { Json(res, 413, Error("Too large")); return; }
        string body;
        using (var sr = new StreamReader(req.InputStream, Encoding.UTF8)) body = sr.ReadToEnd();
        if (!body.TrimStart().StartsWith("{", StringComparison.Ordinal) || !txRe.IsMatch(body)) { Json(res, 400, Error("Invalid data")); return; }
        if (!Directory.Exists(dataDir)) { Json(res, 503, Error("Data folder not reachable: " + dataDir)); return; }
        bool force = req.Headers["X-Force"] == "1";
        string baseStamp = req.Headers["X-Base-Updated-At"] ?? "";
        lock (fileLock)
        {
            if (File.Exists(dataFile))
            {
                string current = File.ReadAllText(dataFile, Encoding.UTF8);
                // Never overwrite changes made elsewhere (e.g. your other laptop via a shared folder):
                // the window says which version it last saw; if the file changed since, refuse.
                if (!force)
                {
                    string stamp = Stamp(current);
                    bool conflict = baseStamp.Length > 0 ? stamp != baseStamp : string.CompareOrdinal(stamp, Stamp(body)) > 0;
                    if (conflict) { Json(res, 409, Error("The data file was changed elsewhere")); return; }
                }
                Directory.CreateDirectory(backupDir);
                string backup = Path.Combine(backupDir, "portfolio-" + DateTime.Now.ToString("yyyy-MM-dd") + ".json");
                if (!File.Exists(backup))
                {
                    File.Copy(dataFile, backup);
                    var old = new List<string>(Directory.GetFiles(backupDir, "portfolio-*.json"));
                    old.Sort(StringComparer.Ordinal);
                    for (int i = 0; i < old.Count - KeepBackups; i++) { try { File.Delete(old[i]); } catch (Exception) { } }
                }
            }
            string tmp = dataFile + ".tmp";
            File.WriteAllText(tmp, body, new UTF8Encoding(false));
            if (File.Exists(dataFile))
            {
                try { File.Replace(tmp, dataFile, null); }
                catch (Exception) { File.Copy(tmp, dataFile, true); File.Delete(tmp); }
            }
            else File.Move(tmp, dataFile);
        }
        Json(res, 200, "{\"ok\":true,\"savedAt\":\"" + DateTime.Now.ToString("s") + "\"}");
    }
}
