# Gobal POE2 Act Guide Overlay launcher (Windows 10/11, no install needed)
# Opens overlay.html in an Edge app window (v1.8: our own borderless WebView2 window; Edge app window is the fallback), then keeps it always-on-top with
# adjustable opacity and click-through, controlled by global hotkeys.
#   Ctrl+Alt+Up / Down : opacity +/- 10%
#   Ctrl+Alt+X         : click-through on/off (mouse passes to the game)
#   Ctrl+Alt+T         : always-on-top on/off
#   Ctrl+Alt+H         : hide / show overlay
#   Ctrl+Alt+Q         : quit overlay (tray Exit or the window X button also works)
# Also tails the PoE2 log (Client.txt / KakaoClient.txt) and writes state.js
# with the latest character level so the overlay can switch tabs by itself.
# Optional config.txt next to this file:
#   LogPath=D:\...\logs\Client.txt   (or the logs folder)
#   Character=MyCharName              (ignore party members' level-ups)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$errFile = Join-Path $here 'launcher_error.txt'
if (Test-Path $errFile) { Remove-Item $errFile -ErrorAction SilentlyContinue }
trap {
    $msg = "Gobal POE2 Act Guide Overlay launcher error`r`n" + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + "`r`n`r`n" + ($_ | Out-String)
    try { Set-Content -Path $errFile -Value $msg -Encoding UTF8 } catch { }
    try {
        Add-Type -AssemblyName System.Windows.Forms
        [System.Windows.Forms.MessageBox]::Show("실행기에서 오류가 발생했습니다.`r`n폴더의 launcher_error.txt 내용을 보내 주세요.`r`n`r`n" + $_.Exception.Message, 'Gobal POE2 Act Guide Overlay') | Out-Null
    } catch { }
    exit 1
}
# When started hidden, Windows applies "hidden" to the FIRST window this process shows.
# Show and hide an invisible dummy form first so the setup window and message boxes appear normally.
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
try {
    $__f0 = New-Object System.Windows.Forms.Form
    $__f0.ShowInTaskbar = $false; $__f0.Opacity = 0; $__f0.FormBorderStyle = 'None'
    $__f0.StartPosition = 'Manual'; $__f0.Location = New-Object System.Drawing.Point(-32000, -32000); $__f0.Size = New-Object System.Drawing.Size(1, 1)
    $__f0.Show(); $__f0.Hide(); $__f0.Dispose()
} catch { }

$html = Join-Path $here 'overlay.html'
$profileDir = Join-Path $env:LOCALAPPDATA 'GobalPOE2ActOverlay\edge'
$__parts = ($html -replace '\\', '/') -split '/'
$__enc = for ($__i = 0; $__i -lt $__parts.Length; $__i++) {
    if ($__i -eq 0 -and $__parts[$__i] -match '^[A-Za-z]:$') { $__parts[$__i] }
    else { [System.Uri]::EscapeDataString($__parts[$__i]) }
}
$url = 'file:///' + ($__enc -join '/') + '?v=' + (Get-Item -LiteralPath $html).LastWriteTimeUtc.Ticks

$edge = $null
foreach ($p in @("${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
                 "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe")) {
    if (Test-Path $p) { $edge = $p; break }
}
if (-not $edge) { $edge = 'msedge.exe' }

Add-Type -AssemblyName System.Windows.Forms, System.Drawing, System.IO.Compression, System.IO.Compression.FileSystem
$refs = @('System.Windows.Forms', 'System.Drawing',
          [System.IO.Compression.ZipArchive].Assembly.Location,
          [System.IO.Compression.ZipFile].Assembly.Location)
$__csCode = @'
using System;
using System.Text;
using System.Drawing;
using System.Windows.Forms;
using System.Runtime.InteropServices;
using System.IO;
using System.Diagnostics;
using System.Text.RegularExpressions;
using System.Net;
using System.Threading;
using System.IO.Compression;
using System.Collections.Generic;

public class OverlayCtl : NativeWindow, IDisposable {
    [DllImport("user32.dll")] static extern bool RegisterHotKey(IntPtr h, int id, uint mod, uint vk);
    [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr h, int id);
    [DllImport("user32.dll", EntryPoint="GetWindowLongPtr")] static extern IntPtr GetWL64(IntPtr h, int i);
    [DllImport("user32.dll", EntryPoint="SetWindowLongPtr")] static extern IntPtr SetWL64(IntPtr h, int i, IntPtr v);
    [DllImport("user32.dll", EntryPoint="GetWindowLong")] static extern int GetWL32(IntPtr h, int i);
    [DllImport("user32.dll", EntryPoint="SetWindowLong")] static extern int SetWL32(IntPtr h, int i, int v);
    [DllImport("user32.dll")] static extern bool SetLayeredWindowAttributes(IntPtr h, uint key, byte alpha, uint flags);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint f);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    // mouse / modifier state through the standard .NET API (no global key polling)
    static bool LeftDown() { return (Control.MouseButtons & MouseButtons.Left) != 0; }
    static bool ModDown(int vk) {
        Keys k = Control.ModifierKeys;
        if (vk == 0x11) return (k & Keys.Control) != 0;
        if (vk == 0x12) return (k & Keys.Alt) != 0;
        if (vk == 0x10) return (k & Keys.Shift) != 0;
        return false;
    }
    bool seen = false; bool ownTarget = false;   // ownTarget: our own borderless WebView2 window (no Edge frame to cut)
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc p, IntPtr l);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);

    const int GWL_EXSTYLE = -20;
    const long WS_EX_LAYERED = 0x80000, WS_EX_TRANSPARENT = 0x20, WS_EX_TOOLWINDOW = 0x80;
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
    [StructLayout(LayoutKind.Sequential)] public struct PT { public int X, Y; }
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr h, ref PT p);
    [DllImport("user32.dll")] static extern bool GetCursorPos(out PT p);
    [DllImport("user32.dll")] static extern int SetWindowRgn(IntPtr h, IntPtr rgn, bool redraw);
    [DllImport("gdi32.dll")] static extern IntPtr CreateRoundRectRgn(int l, int t, int r, int b, int w, int h);
    [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr o);   // v2.4.5: a region the system did not take must be freed
    string rgnCur = "0";   // auto-hide: window clipped to the guide card ("l x t x r x b x radius" in window pixels), "0" = whole window
    void SetCardRegion(string a) {
        if (target == IntPtr.Zero || !IsWindow(target) || !ownTarget) { rgnCur = "0"; return; }
        string[] v = (a ?? "").Split('x'); int l, t, r, b, rd;
        if (v.Length == 5 && int.TryParse(v[0], out l) && int.TryParse(v[1], out t) && int.TryParse(v[2], out r) && int.TryParse(v[3], out b) && int.TryParse(v[4], out rd) && r - l > 40 && b - t > 40) {
            IntPtr g = CreateRoundRectRgn(l, t, r + 1, b + 1, rd, rd);
            if (g != IntPtr.Zero) { if (SetWindowRgn(target, g, true) != 0) rgnCur = a; else DeleteObject(g); }
        } else {
            try { SetWindowRgn(target, IntPtr.Zero, true); } catch { }
            rgnCur = "0";
        }
        stateDirty = true;
    }
    [DllImport("gdi32.dll")] static extern IntPtr CreateRectRgn(int l, int t, int r, int b);
    [DllImport("user32.dll")] static extern uint GetDpiForWindow(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr ctx);
    // Edge is per-monitor DPI aware but this process is not: window rects come back scaled
    // unless this thread temporarily switches to per-monitor-v2 awareness.
    static IntPtr DpiOn() { try { return SetThreadDpiAwarenessContext(new IntPtr(-4)); } catch { return IntPtr.Zero; } }
    static void DpiOff(IntPtr old) { if (old != IntPtr.Zero) { try { SetThreadDpiAwarenessContext(old); } catch { } } }
    static readonly IntPtr TOPMOST = new IntPtr(-1), NOTOPMOST = new IntPtr(-2);
    // frameless: hide the Edge title bar with a window region; move/resize driven from the page
    bool frameless = false; bool frameTouched = false; string frameKey = ""; int dragMode = 0; PT dragPt; RECT dragWin;
    System.Windows.Forms.Timer dragTimer;
    const uint SWP_FLAGS = 0x0001 | 0x0002 | 0x0010; // NOSIZE|NOMOVE|NOACTIVATE

    IntPtr target = IntPtr.Zero;
    int opacity = 100;         // percent (start fully visible)
    bool clickThrough = false, onTop = false, hidden = false; // v2.2.0: start not on top, no click-through
    NotifyIcon tray;
    ToolStripMenuItem autoItem, titleItem;
    // auto-hide title bar: clip the Edge caption off with a window region while the mouse is away; show it again on hover
    bool titleCut = false; long titleOutSince = 0; int titleW = 0, titleH = 0; int vpW = 0, vpH = 0;
    [DllImport("user32.dll")] static extern int GetSystemMetricsForDpi(int idx, uint dpi);
    [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr h);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc cb, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr h, StringBuilder sb, int n);
    System.Windows.Forms.Timer timer;
    string titleKey;
    string dir;
    string logPath = null;
    long logPos = 0;
    int level = 0; string charName = "", charClass = "", rawLine = "";
    long stamp = 0;
    long stamp2 = 0;
    int detectWait = 0;
    string onlyChar = null;
    System.Windows.Forms.Timer logTimer;
    volatile bool updating = false, pendingRestart = false;
    volatile string pendingMsg = null;
    // update UI state shown on the page: "" | check | down | apply | ready | err
    volatile string updPhase = "", updMsg = "", updNew = "";
    volatile bool stateDirty = false, updHold = false;
    long updDeadline = 0; const int UpdDelaySec = 30;
    readonly object updLock = new object();   // v2.4.5: update fields change on a worker thread and are read by the timer
    void UpdSet(string phase, string msg) { lock (updLock) { updPhase = phase; updMsg = msg ?? ""; } stateDirty = true; }
    int updTicks = 0;
    string area = ""; int areaLevel = 0; string scene = "";
    long parseSeq = 0, areaSeq = -1000, areaLogSec = -1000;
    string note = "";
    string hkFail = "";
    string verText = "?";
    bool slimSized = false; int fullH = 0;
    bool peek = false, slimMode = false; int peekVk = 0x11; string peekName = "Ctrl";
    System.Windows.Forms.Timer peekTimer;
    bool isAdmin = false, gameAdmin = false, adminWarned = false;
    bool charsDirty = false;
    string lastCmd = "";
    System.Windows.Forms.Timer cmdTimer;
    static readonly Regex CmdRx = new Regex(@"#cmd=(?<c>[a-z]+)(?::(?<a>[^@]*))?@(?<id>[0-9a-zA-Z_]+)");
    List<string[]> chars = new List<string[]>(); // name, class, level (most recent last)
    static readonly Regex LogTsRx = new Regex(@"^(?<y>\d{4})/(?<m>\d{2})/(?<d>\d{2})\s+(?<h>\d{2}):(?<mi>\d{2}):(?<s>\d{2})");
    static readonly Regex SceneRx = new Regex(@"\[SCENE\] Set Source \[(?<n>[^\]]+)\]");
    static readonly Regex AreaRx = new Regex(@"Generating level (?<lv>\d+) area ""(?<id>[^""]+)""");
    static readonly Regex EnterAreaRx = new Regex(@"Entering area (?<id>[A-Za-z0-9_]+)\b");
    static readonly Regex LvRx = new Regex(@"\](?:\s*:)?\s+(?<name>[^\s(:]+)\s*\((?<cls>[^)\r\n]+)\)[^\r\n]*?(?:(?:is now level|reached level|level|레벨)\D{0,6}?(?<lv>\d{1,3})\b|(?<lv2>\d{1,3})\s*레벨)", RegexOptions.IgnoreCase);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    public static void FocusExisting(string key) {
        try {
            EnumWindows((h, l) => {
                if (!IsWindowVisible(h)) return true;
                var sb = new StringBuilder(512);
                GetWindowText(h, sb, 512);
                if (sb.ToString().Contains(key)) { ShowWindow(h, 9); SetForegroundWindow(h); return false; }
                return true;
            }, IntPtr.Zero);
        } catch { }
    }

    public OverlayCtl(string titleKey, string dir) {
        this.titleKey = titleKey;
        this.dir = dir;
        CreateHandle(new CreateParams());
        uint M = 0x0001 | 0x0002 | 0x4000; // ALT|CTRL|NOREPEAT
        string[] hkName = { "", "Ctrl+Alt+↑", "Ctrl+Alt+↓", "Ctrl+Alt+X", "Ctrl+Alt+T", "Ctrl+Alt+H", "Ctrl+Alt+Q", "Ctrl+Alt+PgUp", "Ctrl+Alt+PgDn" };
        uint[] hkVk = { 0, 0x26, 0x28, 0x58, 0x54, 0x48, 0x51, 0x21, 0x22 };
        var failed = new List<string>();
        for (int i = 1; i < hkVk.Length; i++) if (!RegisterHotKey(Handle, i, M, hkVk[i])) failed.Add(hkName[i]);
        hkFail = string.Join(", ", failed.ToArray());
        isAdmin = IsAdmin();
        tray = new NotifyIcon();
        string ico = Path.Combine(dir, "icon.ico");
        try { tray.Icon = File.Exists(ico) ? new Icon(ico, 32, 32) : SystemIcons.Information; } catch { tray.Icon = SystemIcons.Information; }
        Version myV = ReadVersion(Path.Combine(dir, "version.txt"));
        verText = myV != null ? myV.ToString() : "?";
        tray.Text = "Gobal POE2 Act Guide Overlay v" + verText;
        tray.Visible = true;
        var menu = new ContextMenuStrip();
        menu.Items.Add("초기 설정 다시 하기 (캐릭터 · 리그 · 로그)...", null, (s, e) => { if (SetupForm.Run(dir, true)) ReconnectLog(); });
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("로그 파일 지정...", null, (s, e) => PickLog());
        menu.Items.Add("로그 자동 찾기로 되돌리기", null, (s, e) => ResetLog());
        menu.Items.Add("로그 폴더 열기", null, (s, e) => OpenLogFolder());
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("지금 업데이트 확인", null, (s, e) => CheckUpdate(true));
        autoItem = new ToolStripMenuItem("자동 업데이트", null, (s, e) => { bool on = !AutoUpdateOn(); SetCfg("AutoUpdate", on ? "1" : "0"); autoItem.Checked = on; Balloon(on ? "자동 업데이트를 켰습니다." : "자동 업데이트를 껐습니다."); });
        autoItem.Checked = AutoUpdateOn();
        menu.Items.Add(autoItem);
        titleItem = new ToolStripMenuItem("윈도우 제목 표시줄 숨기기", null, (s, e) => { bool on = !AutoTitleOn(); SetCfg("AutoHideTitle", on ? "1" : "0"); titleItem.Checked = on; if (!on) TitleShow(); });
        titleItem.Checked = AutoTitleOn();
        menu.Items.Add(titleItem);
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("투명도 +10%   (Ctrl+Alt+↑)", null, (s, e) => Step(10));
        menu.Items.Add("투명도 -10%   (Ctrl+Alt+↓)", null, (s, e) => Step(-10));
        menu.Items.Add("클릭 통과 켜기/끄기   (Ctrl+Alt+X)", null, (s, e) => { clickThrough = !clickThrough; Apply(); });
        menu.Items.Add("항상 위 켜기/끄기   (Ctrl+Alt+T)", null, (s, e) => { onTop = !onTop; Apply(); });
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("창 위치 초기화", null, (s, e) => { SetCardRegion("0"); if (target != IntPtr.Zero) SetWindowPos(target, IntPtr.Zero, 80, 80, 0, 0, 0x0001 | 0x0004 | 0x0010); });
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("관리자 권한으로 다시 실행", null, (s, e) => RestartAsAdmin());
        menu.Items.Add("종료   (Ctrl+Alt+Q)", null, (s, e) => Quit());
        tray.ContextMenuStrip = menu;
        timer = new System.Windows.Forms.Timer();
        timer.Interval = 1500;
        timer.Tick += (s, e) => Tick();
        timer.Start();
        LoadPeekKey();
        frameless = ReadKey(CfgPath, "Frameless") == "1";   // off unless asked for
        dragTimer = new System.Windows.Forms.Timer();
        dragTimer.Interval = 15;
        dragTimer.Tick += (s, e) => DragTick();
        peekTimer = new System.Windows.Forms.Timer();
        peekTimer.Interval = 60;
        peekTimer.Tick += (s, e) => PeekTick();
        peekTimer.Start();
        cmdTimer = new System.Windows.Forms.Timer();
        cmdTimer.Interval = 60;
        cmdTimer.Tick += (s, e) => CmdTick();
        cmdTimer.Start();
        logTimer = new System.Windows.Forms.Timer();
        logTimer.Interval = 1000;
        logTimer.Tick += (s, e) => LogTick();
        logTimer.Start();
        WriteState();
        LogTick();
        if (hkFail.Length > 0) Balloon("일부 단축키를 등록하지 못했습니다: " + hkFail + " (다른 프로그램이 사용 중). 오버레이 하단 버튼이나 트레이 메뉴를 쓰세요.");
    }

    // ---------- log handling ----------
    string FromConfig() {
        string found = null;
        try {
            string cfg = Path.Combine(dir, "config.txt");
            if (!File.Exists(cfg)) return null;
            foreach (string line in File.ReadAllLines(cfg)) {
                string t = line.Trim();
                if (t.StartsWith("LogPath=", StringComparison.OrdinalIgnoreCase)) {
                    string v = t.Substring(8).Trim().Trim('"');
                    if (Directory.Exists(v)) found = Newest(v);
                    else if (File.Exists(v)) found = v;
                }
                if (t.StartsWith("Character=", StringComparison.OrdinalIgnoreCase)) {
                    string cn = t.Substring(10).Trim();
                    onlyChar = cn.Length > 0 ? cn : null;
                }
            }
        } catch { }
        return found;
    }

    static string Newest(string logsDir) {
        string best = null; DateTime bt = DateTime.MinValue;
        foreach (string n in new string[] { "Client.txt", "KakaoClient.txt" }) {
            string f = Path.Combine(logsDir, n);
            if (File.Exists(f)) { DateTime t = File.GetLastWriteTime(f); if (t > bt) { bt = t; best = f; } }
        }
        return best;
    }

    // install folders registered in Windows (Programs and Features)
    // character names seen in level-up lines of the log (most recent first)
    static bool HasLevelWord(string line) {
        return line.IndexOf("level", StringComparison.OrdinalIgnoreCase) >= 0 || line.IndexOf("레벨", StringComparison.Ordinal) >= 0;
    }

    // v2.2.0: walk the log backwards in 4 MB chunks (newest line first) until onLine returns true or maxBytes are read
    public static void ScanBack(string log, long endPos, long maxBytes, Func<string, bool> onLine) {
        try {
            using (var fs = new FileStream(log, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)) {
                long end = Math.Min(endPos, fs.Length), stop = Math.Max(0, end - maxBytes);
                byte[] carry = new byte[0];
                const int CH = 4 * 1024 * 1024;
                while (end > stop) {
                    long start = Math.Max(stop, end - CH);
                    int size = (int)(end - start);
                    var buf = new byte[size + carry.Length];
                    fs.Seek(start, SeekOrigin.Begin);
                    int read = 0;
                    while (read < size) { int n = fs.Read(buf, read, size - read); if (n <= 0) break; read += n; }
                    Buffer.BlockCopy(carry, 0, buf, size, carry.Length);
                    int total = size + carry.Length;
                    int first = 0;
                    if (start > stop) { first = Array.IndexOf(buf, (byte)10, 0, total); if (first < 0) { carry = buf; end = start; continue; } first++; }
                    carry = new byte[first]; Buffer.BlockCopy(buf, 0, carry, 0, first);
                    string[] lines = Encoding.UTF8.GetString(buf, first, total - first).Split('\n');
                    for (int i = lines.Length - 1; i >= 0; i--) { if (onLine(lines[i].TrimEnd('\r'))) return; }
                    end = start;
                }
            }
        } catch { }
    }

    // character names seen in level-up lines (up to 64 MB back). Characters that levelled several times
    // (your own) come before names seen once or twice (usually party members); otherwise most recent first.
    public static List<string> ScanNames(string log) {
        var order = new List<string>(); var cnt = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        long len = 0; try { len = new FileInfo(log).Length; } catch { return order; }
        ScanBack(log, len, 64L * 1024 * 1024, ln => {
            if (!HasLevelWord(ln)) return false;
            Match m = LvRx.Match(ln);
            if (!m.Success) return false;
            string nm = m.Groups["name"].Value;
            int c; cnt.TryGetValue(nm, out c); cnt[nm] = c + 1;
            if (c == 0) order.Add(nm);
            return order.Count >= 24;
        });
        var mine = order.FindAll(x => cnt[x] >= 3); var rest = order.FindAll(x => cnt[x] < 3);
        mine.AddRange(rest);
        if (mine.Count > 10) mine.RemoveRange(10, mine.Count - 10);
        return mine;
    }

    static List<string> FromRegistry() {
        var found = new List<string>();
        string[] keys = { @"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall", @"SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall" };
        foreach (var hive in new Microsoft.Win32.RegistryKey[] { Microsoft.Win32.Registry.LocalMachine, Microsoft.Win32.Registry.CurrentUser }) {
            foreach (string k in keys) {
                try {
                    using (var root = hive.OpenSubKey(k)) {
                        if (root == null) continue;
                        foreach (string sub in root.GetSubKeyNames()) {
                            try {
                                using (var e = root.OpenSubKey(sub)) {
                                    if (e == null) continue;
                                    string name = (e.GetValue("DisplayName") as string) ?? "";
                                    if (name.IndexOf("Path of Exile", StringComparison.OrdinalIgnoreCase) < 0 && name.IndexOf("패스 오브 엑자일", StringComparison.Ordinal) < 0) continue;
                                    string loc = (e.GetValue("InstallLocation") as string) ?? "";
                                    if (loc.Length == 0) {
                                        string icon = (e.GetValue("DisplayIcon") as string) ?? "";
                                        icon = icon.Split(',')[0].Trim('"');
                                        if (icon.Length > 0) loc = Path.GetDirectoryName(icon);
                                    }
                                    if (!string.IsNullOrEmpty(loc)) found.Add(loc.Trim('"'));
                                }
                            } catch { }
                        }
                    }
                } catch { }
            }
        }
        return found;
    }

    string Detect() {
        string c = FromConfig(); if (c != null) return c;
        return AutoDetect();
    }

    // v2.4.4: POE1 and POE2 share exe and registry names, so only folders that look like POE2 count
    static bool IsPoe2(string path) {
        string s = (path ?? "").ToLowerInvariant().Replace(" ", "").Replace("_", "");
        return s.Contains("exile2") || s.Contains("poe2") || s.Contains("엑자일2");
    }

    public static string AutoDetect() {
        // v2.4.4: Korean Kakao client default install first
        foreach (DriveInfo d in DriveInfo.GetDrives()) {
            try {
                if (d.DriveType != DriveType.Fixed || !d.IsReady) continue;
                string k = Path.Combine(d.RootDirectory.FullName, @"Daum Games\Path of Exile2\logs\KakaoClient.txt");
                if (File.Exists(k)) return k;
            } catch { }
        }
        try {
            foreach (Process p in Process.GetProcesses()) {
                if (!p.ProcessName.StartsWith("PathOfExile", StringComparison.OrdinalIgnoreCase)) continue;
                try {
                    string exe = p.MainModule.FileName;
                    if (!IsPoe2(exe)) continue;
                    string f = Newest(Path.Combine(Path.GetDirectoryName(exe), "logs"));
                    if (f != null) return f;
                } catch { }
            }
        } catch { }
        var roots = new System.Collections.Generic.List<string>();
        roots.AddRange(FromRegistry().FindAll(IsPoe2));
        string[] games = { "Path of Exile 2", "Path of Exile2", "PathOfExile2", "POE2" };
        string[] pubs = { "", "Kakaogames", "Kakao Games", "KakaoGames", "Daum Games", "DaumGames", "Grinding Gear Games", "Games", "Game",
                          @"Steam\steamapps\common", @"SteamLibrary\steamapps\common", @"Program Files (x86)\Steam\steamapps\common",
                          @"Program Files\Steam\steamapps\common", @"Program Files (x86)\Grinding Gear Games", @"Program Files\Grinding Gear Games",
                          @"Program Files (x86)\Kakaogames", @"Program Files\Kakaogames", @"Program Files (x86)\Kakao Games", @"Program Files\Kakao Games" };
        foreach (DriveInfo d in DriveInfo.GetDrives()) {
            if (d.DriveType != DriveType.Fixed || !d.IsReady) continue;
            string r = d.RootDirectory.FullName;
            foreach (string pb in pubs)
                foreach (string g in games)
                    roots.Add(Path.Combine(pb.Length > 0 ? Path.Combine(r, pb) : r, g));
        }
        foreach (string r in roots) {
            try { string f = Newest(Path.Combine(r, "logs")); if (f != null) return f; } catch { }
        }
        return null;
    }

    static long ParseLogSec(string line) {
        if (line.Length < 19) return -1;
        Match tm = LogTsRx.Match(line);
        if (!tm.Success) return -1;
        DateTime dt;
        if (DateTime.TryParseExact(tm.Value, "yyyy/MM/dd HH:mm:ss", System.Globalization.CultureInfo.InvariantCulture, System.Globalization.DateTimeStyles.None, out dt))
            return dt.Ticks / TimeSpan.TicksPerSecond;
        return -1;
    }

    bool Parse(string line) {
        if (line.Length == 0) return false;
        parseSeq++;
        if (line.IndexOf("[SCENE]", StringComparison.Ordinal) >= 0) {
            Match sc = SceneRx.Match(line);
            if (sc.Success) {
                string n = sc.Groups["n"].Value.Trim();
                if (n.Length > 0 && n != "(null)" && n != "(unknown)") {
                    scene = n;
                    long sec = ParseLogSec(line);
                    bool staleArea = (parseSeq - areaSeq > 40) || (sec > 0 && areaLogSec > 0 && Math.Abs(sec - areaLogSec) > 15);
                    if (staleArea) { area = ""; areaLevel = 0; }
                    stamp2 = DateTime.Now.Ticks;
                    return true;
                }
            }
        }
        if (line.IndexOf("Generating level", StringComparison.Ordinal) >= 0) {
            Match a = AreaRx.Match(line);
            if (a.Success) {
                area = a.Groups["id"].Value;
                int.TryParse(a.Groups["lv"].Value, out areaLevel);
                areaSeq = parseSeq;
                long sec = ParseLogSec(line);
                if (sec > 0) areaLogSec = sec;
                stamp2 = DateTime.Now.Ticks;
                return true;
            }
        }
        if (line.IndexOf("Entering area ", StringComparison.Ordinal) >= 0) {
            Match ea = EnterAreaRx.Match(line);
            if (ea.Success) {
                area = ea.Groups["id"].Value;
                areaSeq = parseSeq;
                long sec = ParseLogSec(line);
                if (sec > 0) areaLogSec = sec;
                stamp2 = DateTime.Now.Ticks;
                return true;
            }
        }
        if (!HasLevelWord(line)) return false;
        Match m = LvRx.Match(line);
        if (!m.Success) return false;
        string v = m.Groups["lv"].Success ? m.Groups["lv"].Value : m.Groups["lv2"].Value;
        int lv; if (!int.TryParse(v, out lv) || lv < 1 || lv > 100) return false;
        NoteChar(m.Groups["name"].Value, m.Groups["cls"].Value, lv);
        if (onlyChar != null && !string.Equals(onlyChar, m.Groups["name"].Value, StringComparison.OrdinalIgnoreCase)) return false;
        level = lv; charName = m.Groups["name"].Value; charClass = m.Groups["cls"].Value;
        rawLine = line.Length > 200 ? line.Substring(line.Length - 200) : line;
        stamp = DateTime.Now.Ticks;
        return true;
    }

    void ReadFrom(long start, long end, bool skipPartialFirstLine) {
        using (var fs = new FileStream(logPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)) {
            fs.Seek(start, SeekOrigin.Begin);
            var buf = new byte[end - start];
            int read = 0;
            while (read < buf.Length) { int n = fs.Read(buf, read, buf.Length - read); if (n <= 0) break; read += n; }
            if (read <= 0) return;
            int lastNl = Array.LastIndexOf(buf, (byte)10, read - 1);
            if (lastNl < 0) return; // wait for full line
            int off = 0;
            if (skipPartialFirstLine && start > 0) {
                int fn = Array.IndexOf(buf, (byte)10, 0, lastNl + 1);
                if (fn >= 0 && fn + 1 <= lastNl) off = fn + 1;
            }
            string text = Encoding.UTF8.GetString(buf, off, lastNl + 1 - off);
            logPos = start + lastNl + 1;
            foreach (string ln in text.Split('\n')) Parse(ln.TrimEnd('\r'));
        }
    }

    void LogTick() {
        try {
            if (logPath == null || !File.Exists(logPath)) {
                if (detectWait-- > 0) return;
                detectWait = 9;
                string f = Detect();
                if (f == null) { if (logPath != null) { logPath = null; WriteState(); } return; }
                logPath = f;
                long len = new FileInfo(f).Length;
                long start = Math.Max(0, len - 8L * 1024 * 1024);
                logPos = start;
                ReadFrom(start, len, start > 0);
                logPos = len;
                if (level == 0 && start > 0) BackfillLevel(start);
                WriteState();
                return;
            }
            long l2 = new FileInfo(logPath).Length;
            if (l2 < logPos) logPos = 0;
            if (l2 > logPos) {
                int before = level; long st = stamp; long st2 = stamp2;
                ReadFrom(logPos, l2, false);
                if (level != before || stamp != st || stamp2 != st2 || charsDirty) WriteState();
            }
        } catch { }
    }

    static string J(string s) {
        if (s == null) return "";
        var sb = new StringBuilder();
        foreach (char ch in s) {
            if (ch == '\\' || ch == '"') { sb.Append('\\'); sb.Append(ch); }
            else if (ch < 0x20) sb.Append(' ');
            else if (ch == '<') sb.Append("\\u003c");
            else sb.Append(ch);
        }
        return sb.ToString();
    }

    int UpdLeft() {
        lock (updLock) {
            if (updPhase != "ready" || updHold || updDeadline == 0) return -1;
            long d = (updDeadline - DateTime.Now.Ticks) / TimeSpan.TicksPerSecond;
            return d < 0 ? 0 : (int)d;
        }
    }

    void WriteState() {
        try {
            string uPh, uMsg, uNew; bool uHold;
            lock (updLock) { uPh = updPhase; uMsg = updMsg; uNew = updNew; uHold = updHold; }
            string js = "window.__ovState&&window.__ovState({\"level\":" + level + ",\"name\":\"" + J(charName) + "\",\"cls\":\"" + J(charClass) +
                "\",\"t\":" + (stamp % 100000000) + ",\"log\":\"" + J(logPath) + "\",\"raw\":\"" + J(rawLine) + "\",\"area\":\"" + J(area) + "\",\"scene\":\"" + J(scene) + "\",\"alvl\":" + areaLevel + ",\"live\":1,\"note\":\"" + J(note) + "\",\"only\":\"" + J(onlyChar) + "\",\"chars\":" + CharsJson() + ",\"cfgchar\":" + (ReadKey(CfgPath, "Character") != null ? 1 : 0) + ",\"league\":\"" + J(ReadKey(CfgPath, "League")) + "\",\"op\":" + opacity + ",\"top\":" + (onTop ? 1 : 0) + ",\"ct\":" + (clickThrough ? 1 : 0) +
                ",\"hkfail\":\"" + J(hkFail) + "\",\"admin\":" + (isAdmin ? 1 : 0) + ",\"gameadmin\":" + (gameAdmin ? 1 : 0) + ",\"peek\":" + (peek ? 1 : 0) + ",\"peekkey\":\"" + J(peekName) + "\",\"ver\":\"" + J(verText) + "\",\"frameless\":" + (frameless || titleCut || ownTarget ? 1 : 0) + ",\"host\":" + (ownTarget ? 1 : 0) + ",\"rgn\":\"" + J(rgnCur) + "\",\"upd\":\"" + J(uPh) + "\",\"updmsg\":\"" + J(uMsg) + "\",\"updnew\":\"" + J(uNew) + "\",\"updleft\":" + UpdLeft() + ",\"updhold\":" + (uHold ? 1 : 0) + "});";
            charsDirty = false;
            byte[] data = new UTF8Encoding(false).GetBytes(js);
            string stPath = Path.Combine(dir, "state.js");
            // v2.4.5: write a temp file first and swap it in, so the page never reads a half-written state.js
            string tmpPath = stPath + ".tmp";
            bool swapped = false;
            try {
                File.WriteAllBytes(tmpPath, data);
                for (int t = 0; t < 3 && !swapped; t++) {
                    try {
                        if (File.Exists(stPath)) File.Replace(tmpPath, stPath, null, true); else File.Move(tmpPath, stPath);
                        swapped = true;
                    } catch { if (t < 2) Thread.Sleep(15); }
                }
            } catch { }
            if (!swapped) {
                try { if (File.Exists(tmpPath)) File.Delete(tmpPath); } catch { }
                for (int t = 0; t < 3; t++) {
                    try {
                        using (var fs = new FileStream(stPath, FileMode.Create, FileAccess.Write, FileShare.ReadWrite)) {
                            fs.Write(data, 0, data.Length);
                        }
                        break;
                    } catch { if (t < 2) Thread.Sleep(15); }
                }
            }
        } catch { }
    }

    IntPtr GetEx(IntPtr h) { return IntPtr.Size == 8 ? GetWL64(h, GWL_EXSTYLE) : new IntPtr(GetWL32(h, GWL_EXSTYLE)); }
    void SetEx(IntPtr h, long v) { if (IntPtr.Size == 8) SetWL64(h, GWL_EXSTYLE, new IntPtr(v)); else SetWL32(h, GWL_EXSTYLE, (int)v); }

    IntPtr Find() {
        IntPtr found = IntPtr.Zero;
        EnumWindows((h, l) => {
            if (!IsWindowVisible(h)) return true;
            var sb = new StringBuilder(512);
            GetWindowText(h, sb, 512);
            if (sb.ToString().Contains(titleKey)) { found = h; return false; }
            return true;
        }, IntPtr.Zero);
        return found;
    }

    void Tick() {
        if (pendingMsg != null) { string pm = pendingMsg; pendingMsg = null; Balloon(pm); }
        if (pendingRestart) { pendingRestart = false; Restart(); return; }
        bool updWait = false, updGo = false;
        lock (updLock) {
            if (updPhase == "ready" && !updHold) {
                if (updDeadline == 0) updDeadline = DateTime.Now.AddSeconds(UpdDelaySec).Ticks;
                updGo = DateTime.Now.Ticks >= updDeadline; updWait = true;
            }
        }
        if (updGo) { Restart(); return; }
        if (updWait) stateDirty = true;
        if (stateDirty) { stateDirty = false; WriteState(); }
        updTicks++;
        if (updTicks % 10 == 2) CheckGameAdmin();
        if (updTicks == 4 || updTicks % 7200 == 0) CheckUpdate(false); // ~6 s after start, then every 3 h
        if (seen && (target == IntPtr.Zero || !IsWindow(target))) { target = IntPtr.Zero; Quit(); return; }
        if (target == IntPtr.Zero || !IsWindow(target)) {
            var h = Find();
            if (h == IntPtr.Zero) return;
            target = h; seen = true;
            try { uint pid; GetWindowThreadProcessId(h, out pid); ownTarget = pid == (uint)Process.GetCurrentProcess().Id; } catch { ownTarget = false; }
            if (ownTarget) stateDirty = true;
            Apply();
            tray.ShowBalloonTip(2500, "Gobal POE2 Act Guide Overlay", "Ctrl+Alt+Up/Down opacity, Ctrl+Alt+X click-through", ToolTipIcon.Info);
            return;
        }
        if (onTop && !hidden) SetWindowPos(target, TOPMOST, 0, 0, 0, 0, SWP_FLAGS);
    }

    void SetAlpha(byte a) {
        if (target == IntPtr.Zero) return;
        SetLayeredWindowAttributes(target, 0, a, 0x2);
    }

    void Step(int d) { opacity = Math.Max(20, Math.Min(100, opacity + d)); Apply(); }

    void Apply() {
        if (target == IntPtr.Zero) return;
        long ex = GetEx(target).ToInt64() | WS_EX_LAYERED;
        if (clickThrough && !peek) ex |= WS_EX_TRANSPARENT; else ex &= ~WS_EX_TRANSPARENT;
        SetEx(target, ex);
        SetAlpha((byte)(opacity * 255 / 100));
        SetWindowPos(target, onTop ? TOPMOST : NOTOPMOST, 0, 0, 0, 0, SWP_FLAGS);
        tray.Text = "Gobal Act Overlay v" + verText + " " + opacity + "%" + (clickThrough ? " [click-through]" : "") + (onTop ? "" : " [not on top]");
        WriteState();
    }

    void Quit() {
        if (target != IntPtr.Zero && IsWindow(target)) {
            try { SetWindowRgn(target, IntPtr.Zero, false); } catch { }
            long ex = GetEx(target).ToInt64() & ~WS_EX_TRANSPARENT;
            SetEx(target, ex);
            SetAlpha(255);
            SetWindowPos(target, NOTOPMOST, 0, 0, 0, 0, SWP_FLAGS);
            ShowWindow(target, 5);
            PostMessage(target, 0x0010, IntPtr.Zero, IntPtr.Zero);
        }
        Dispose();
        Application.Exit();
    }

    // ---------- settings ----------
    string CfgPath { get { return Path.Combine(dir, "config.txt"); } }

    string ReadKey(string file, string key) {
        try {
            if (!File.Exists(file)) return null;
            string val = null;
            foreach (string line in File.ReadAllLines(file)) {
                string t = line.Trim();
                if (t.StartsWith(key + "=", StringComparison.OrdinalIgnoreCase)) val = t.Substring(key.Length + 1).Trim().Trim('"');
            }
            return val;
        } catch { return null; }
    }

    void SetCfg(string key, string val) {
        try {
            var lines = new List<string>();
            if (File.Exists(CfgPath)) lines.AddRange(File.ReadAllLines(CfgPath));
            bool done = false;
            for (int i = 0; i < lines.Count; i++) {
                if (lines[i].Trim().StartsWith(key + "=", StringComparison.OrdinalIgnoreCase)) {
                    if (!done) { lines[i] = key + "=" + val; done = true; } else { lines.RemoveAt(i); i--; }
                }
            }
            if (!done) lines.Add(key + "=" + val);
            File.WriteAllLines(CfgPath, lines.ToArray(), new UTF8Encoding(true));
        } catch (Exception ex) { Balloon("config.txt 저장 실패: " + ex.Message); }
    }

    bool AutoUpdateOn() { string v = ReadKey(CfgPath, "AutoUpdate"); return v != "0"; }

    void Balloon(string text) {
        try { tray.ShowBalloonTip(4000, "Gobal POE2 Act Guide Overlay", text, ToolTipIcon.Info); } catch { }
        note = DateTime.Now.ToString("HH:mm") + " " + text.Replace("\n", " ");
        WriteState();
    }

    // commands from the overlay page: it appends "#cmd=<name>@<id>" to its title for a moment
    void CmdTick() {
        if (target == IntPtr.Zero || !IsWindow(target)) return;
        var sb = new StringBuilder(512);
        GetWindowText(target, sb, 512);
        Match m = CmdRx.Match(sb.ToString());
        if (!m.Success) return;
        string id = m.Groups["id"].Value;
        if (id == lastCmd) return;
        lastCmd = id;
        switch (m.Groups["c"].Value) {
            case "picklog": PickLog(); break;
            case "autolog": ResetLog(); break;
            case "openlog": OpenLogFolder(); break;
            case "update": CheckUpdate(true); break;
            case "restart": if (updPhase == "ready") Restart(); break;
            case "later": lock (updLock) { if (updPhase == "ready") updHold = true; } stateDirty = true; break;
            case "updclose": if (updPhase == "err") UpdSet("", ""); break;
            case "opup": Step(10); break;
            case "opdn": Step(-10); break;
            case "top": onTop = !onTop; Apply(); break;
            case "ct": clickThrough = !clickThrough; Apply(); break;
            case "admin": RestartAsAdmin(); break;
            case "drag": StartDrag(1); break;
            case "resize": StartDrag(2); break;
            case "min": if (target != IntPtr.Zero) ShowWindow(target, 6); break;
            case "rgn": SetCardRegion(m.Groups["a"].Success ? Uri.UnescapeDataString(m.Groups["a"].Value) : "0"); break;
            case "max": if (target != IntPtr.Zero) ShowWindow(target, IsZoomed(target) ? 9 : 3); break;
            case "vp": { string va = m.Groups["a"].Success ? m.Groups["a"].Value : ""; string[] vs = va.Split('x'); int a1, a2; if (vs.Length == 2 && int.TryParse(vs[0], out a1) && int.TryParse(vs[1], out a2) && a1 > 50 && a2 > 50) { vpW = a1; vpH = a2; titleCut = false; } break; }
            case "quit": Quit(); break;
            case "slim": {
                string sa = m.Groups["a"].Success ? m.Groups["a"].Value : "0";
                string[] sp = sa.Split('x');
                int sdh = 0; if (sp.Length > 1) int.TryParse(sp[1], out sdh);
                slimMode = sp[0] == "1";
                SlimSize(slimMode, sdh);
                break;
            }
            case "char": {
                string n = m.Groups["a"].Success ? Uri.UnescapeDataString(m.Groups["a"].Value).Trim() : "";
                SetCfg("Character", n);
                ReconnectLog();
                Balloon(n.Length > 0 ? "내 캐릭터: " + n : "모든 캐릭터의 레벨을 따라갑니다.");
                break;
            }
        }
    }

    // v2.2.0: the character has not levelled inside the last 8 MB: look further back (up to 160 MB) for its latest level line
    void BackfillLevel(long before) {
        ScanBack(logPath, before, 160L * 1024 * 1024, ln => {
            if (!HasLevelWord(ln)) return false;
            Match m = LvRx.Match(ln);
            if (!m.Success) return false;
            string v = m.Groups["lv"].Success ? m.Groups["lv"].Value : m.Groups["lv2"].Value;
            int lv; if (!int.TryParse(v, out lv) || lv < 1 || lv > 100) return false;
            string nm = m.Groups["name"].Value;
            if (!chars.Exists(x => string.Equals(x[0], nm, StringComparison.OrdinalIgnoreCase)) && chars.Count < 6) { chars.Insert(0, new string[] { nm, m.Groups["cls"].Value, lv.ToString() }); charsDirty = true; }
            if (onlyChar != null && !string.Equals(onlyChar, nm, StringComparison.OrdinalIgnoreCase)) return false;
            level = lv; charName = nm; charClass = m.Groups["cls"].Value;
            rawLine = ln.Length > 200 ? ln.Substring(ln.Length - 200) : ln;
            stamp = DateTime.Now.Ticks;
            return true;
        });
    }

    void NoteChar(string n, string c, int lv) {
        int at = chars.FindIndex(x => string.Equals(x[0], n, StringComparison.OrdinalIgnoreCase));
        if (at >= 0) chars.RemoveAt(at);
        chars.Add(new string[] { n, c, lv.ToString() });
        if (chars.Count > 6) chars.RemoveAt(0);
        charsDirty = true;
    }

    string CharsJson() {
        var sb = new StringBuilder("[");
        for (int i = chars.Count - 1; i >= 0; i--) {
            if (sb.Length > 1) sb.Append(',');
            sb.Append("{\"n\":\"" + J(chars[i][0]) + "\",\"c\":\"" + J(chars[i][1]) + "\",\"l\":" + chars[i][2] + "}");
        }
        return sb.Append(']').ToString();
    }

    // Slim HUD: shrink the window to the page content, and give the old height back afterwards.
    void SlimSize(bool on, int dh) {
        if (target == IntPtr.Zero || !IsWindow(target)) return;
        IntPtr dc = DpiOn();
        try {
            RECT r; if (!GetWindowRect(target, out r)) return;
            int w = r.R - r.L, h = r.B - r.T, ch;
            if (on) {
                if (dh == 0) return;
                int nh = Math.Max(180, h + dh);
                if (!slimSized) {
                    if (h > nh + 40) { fullH = h; SetCfg("FullHeight", h.ToString()); }
                    else if (int.TryParse(ReadKey(CfgPath, "FullHeight"), out ch) && ch > nh) fullH = ch;
                    slimSized = true;
                }
                SetWindowPos(target, IntPtr.Zero, 0, 0, w, nh, 0x0002 | 0x0004 | 0x0010);
            } else {
                int th = fullH;
                if (th <= 0 && int.TryParse(ReadKey(CfgPath, "FullHeight"), out ch)) th = ch;
                if (th > h) SetWindowPos(target, IntPtr.Zero, 0, 0, w, th, 0x0002 | 0x0004 | 0x0010);
                slimSized = false; fullH = 0;
                SetCfg("FullHeight", "");
            }
        } catch { } finally { DpiOff(dc); }
    }

    // While click-through is on, holding the "peek" key makes the overlay clickable for a moment.
    void LoadPeekKey() {
        string k = (ReadKey(CfgPath, "ClickKey") ?? "Ctrl").Trim().ToLowerInvariant();
        switch (k) {
            case "alt": peekVk = 0x12; peekName = "Alt"; break;
            case "shift": peekVk = 0x10; peekName = "Shift"; break;
            case "none": case "off": case "0": peekVk = 0; peekName = ""; break;
            default: peekVk = 0x11; peekName = "Ctrl"; break;
        }
    }

    [DllImport("user32.dll")] static extern int GetWindowRgnBox(IntPtr h, out RECT r);
    void ApplyFrame() { IntPtr dc = DpiOn(); try { ApplyFrameCore(); } finally { DpiOff(dc); } }
    bool rgnCleared = false;
    void ApplyFrameCore() {
        if (target == IntPtr.Zero || !IsWindow(target)) return;
        if (ownTarget) return;
        if (!frameless && !frameTouched) return;   // never touch the Edge frame unless asked
        frameTouched = true;
        // hide the title bar by removing the caption/size-frame styles (DPI independent)
        const long CAP = 0x00C00000L, THICK = 0x00040000L;
        long st = (IntPtr.Size == 8 ? GetWL64(target, -16).ToInt64() : GetWL32(target, -16)) & 0xFFFFFFFFL;
        long want = frameless ? (st & ~(CAP | THICK)) : (st | CAP | THICK);
        if (want == st) return;
        if (IntPtr.Size == 8) SetWL64(target, -16, new IntPtr(want)); else SetWL32(target, -16, unchecked((int)want));
        SetWindowPos(target, IntPtr.Zero, 0, 0, 0, 0, 0x0020 | 0x0001 | 0x0002 | 0x0004 | 0x0010); // FRAMECHANGED
    }

    bool AutoTitleOn() { return ReadKey(CfgPath, "AutoHideTitle") != "0"; }
    void TitleShow() {
        if (!titleCut || target == IntPtr.Zero || !IsWindow(target)) { titleCut = false; return; }
        try { SetWindowRgn(target, IntPtr.Zero, true); } catch { }
        titleCut = false;
    }
    void TitleTick() {
        if (target == IntPtr.Zero || !IsWindow(target) || frameless || ownTarget || hidden) return;
        if (!AutoTitleOnCached()) { if (titleCut) { TitleShow(); stateDirty = true; } return; }
        IntPtr dc = DpiOn();
        try {
            RECT r; if (!GetWindowRect(target, out r)) return;
            int w = r.R - r.L, h = r.B - r.T;
            if (titleCut && (w != titleW || h != titleH)) titleCut = false;   // size changed: rebuild the region
            if (titleCut) { RECT rb; if (GetWindowRgnBox(target, out rb) == 0) titleCut = false; }   // Edge dropped our region: put it back
            if (titleCut) return;
            RECT cr; IntPtr rgn; string how;
            int inset = vpW > 0 ? (w - vpW) / 2 : -1, top = vpH > 0 ? h - vpH - Math.Max(0, inset) : -1;
            bool haveCr = ContentRect(out cr);
            if (inset >= 0 && inset < 40 && top > 0 && top < h / 2) {
                // measured by the page itself: the web view is vpW x vpH physical pixels, centred, sitting on the bottom border
                rgn = CreateRectRgn(inset, top, w - inset, h - inset); how = "viewport";
            } else if (haveCr && cr.B - cr.T > 80 && cr.R - cr.L > 80) {
                // keep exactly the web page: drops the caption and the leftover frame strip, whatever Edge draws there
                rgn = CreateRectRgn(cr.L - r.L, cr.T - r.T, cr.R - r.L, cr.B - r.T); how = "child";
            } else {
                int cut = TitleCut(r);
                if (cut <= 0 || cut >= h - 40) return;
                rgn = CreateRectRgn(0, cut, w, h); how = "metrics";
            }
            if (rgn == IntPtr.Zero) return;
            try { PT o = new PT(); ClientToScreen(target, ref o); uint dpi = 0; try { dpi = GetDpiForWindow(target); } catch { }
                File.WriteAllText(Path.Combine(dir, "launcher_diag.txt"), "title-cut " + how + "  window " + r.L + "," + r.T + " " + w + "x" + h + "  client-origin " + o.X + "," + o.Y + "  viewport " + vpW + "x" + vpH + "  inset " + inset + " top " + top + "  child " + (haveCr ? (cr.L + "," + cr.T + " " + (cr.R - cr.L) + "x" + (cr.B - cr.T)) : "none") + "  dpi " + dpi + "  metrics-cut " + TitleCut(r) + "\r\n"); } catch { }
            if (SetWindowRgn(target, rgn, true) != 0) { titleCut = true; titleW = w; titleH = h; stateDirty = true; }
            else DeleteObject(rgn);
        } catch { } finally { DpiOff(dc); }
    }
    bool ContentRect(out RECT cr) {
        cr = new RECT(); IntPtr found = IntPtr.Zero; long best = 0;
        try {
            EnumChildWindows(target, (h, l) => {
                var sb = new StringBuilder(64); GetClassNameW(h, sb, 64);
                if (sb.ToString() == "Chrome_RenderWidgetHostHWND" && IsWindowVisible(h)) {
                    RECT q; if (GetWindowRect(h, out q)) { long a = (long)(q.R - q.L) * (q.B - q.T); if (a > best) { best = a; found = h; } }
                }
                return true;
            }, IntPtr.Zero);
        } catch { }
        if (found == IntPtr.Zero) return false;
        return GetWindowRect(found, out cr);
    }
    bool autoTitleVal = true; long autoTitleRead = 0;
    bool AutoTitleOnCached() { long now = DateTime.Now.Ticks / 10000; if (now - autoTitleRead > 2000) { autoTitleRead = now; autoTitleVal = AutoTitleOn(); } return autoTitleVal; }
    int TitleCut(RECT r) {
        uint dpi = 96; try { dpi = GetDpiForWindow(target); } catch { } if (dpi == 0) dpi = 96;
        int ov; if (int.TryParse(ReadKey(CfgPath, "CaptionCut"), out ov) && ov > 0) return (int)(ov * dpi / 96);
        PT o = new PT(); ClientToScreen(target, ref o);
        int byClient = o.Y - r.T;
        int sys = 0;
        try { sys = GetSystemMetricsForDpi(4, dpi) + GetSystemMetricsForDpi(33, dpi) + GetSystemMetricsForDpi(92, dpi); } catch { sys = (int)(31 * dpi / 96); }
        return byClient >= (int)(20 * dpi / 96) ? byClient : sys;   // Edge may draw its own caption inside the client area
    }

    void StartDrag(int mode) {
        if (!(frameless || titleCut || ownTarget) || target == IntPtr.Zero || !LeftDown()) return;
        IntPtr dc = DpiOn();
        try { GetCursorPos(out dragPt); GetWindowRect(target, out dragWin); } finally { DpiOff(dc); }
        dragMode = mode; dragTimer.Start();
    }

    void DragTick() {
        if (dragMode == 0 || target == IntPtr.Zero || !LeftDown()) { dragMode = 0; dragTimer.Stop(); ApplyFrame(); return; }
        IntPtr dc = DpiOn(); try {
        PT c; GetCursorPos(out c); int dx = c.X - dragPt.X, dy = c.Y - dragPt.Y;
        if (dragMode == 1) SetWindowPos(target, IntPtr.Zero, dragWin.L + dx, dragWin.T + dy, 0, 0, 0x0001 | 0x0004 | 0x0010);
        else SetWindowPos(target, IntPtr.Zero, 0, 0, Math.Max(320, dragWin.R - dragWin.L + dx), Math.Max(300, dragWin.B - dragWin.T + dy), 0x0002 | 0x0004 | 0x0010);
        } finally { DpiOff(dc); }
    }

    void PeekTick() {
        ApplyFrame();
        TitleTick();
        bool want = false;
        if ((clickThrough || slimMode) && peekVk != 0 && target != IntPtr.Zero && !hidden)
            want = ModDown(peekVk);
        if (want == peek) return;
        peek = want;
        if (target != IntPtr.Zero && IsWindow(target)) {
            long ex = GetEx(target).ToInt64();
            if (clickThrough && !peek) ex |= WS_EX_TRANSPARENT; else ex &= ~WS_EX_TRANSPARENT;
            SetEx(target, ex);
            if (peek) SetAlpha(255);
            else SetAlpha((byte)(opacity * 255 / 100));
        }
        WriteState();
    }

    static bool IsAdmin() {
        try { return new System.Security.Principal.WindowsPrincipal(System.Security.Principal.WindowsIdentity.GetCurrent()).IsInRole(System.Security.Principal.WindowsBuiltInRole.Administrator); }
        catch { return false; }
    }

    void CheckGameAdmin() {
        if (isAdmin) return;
        bool found = false, denied = false;
        try {
            foreach (Process p in Process.GetProcesses()) {
                if (!p.ProcessName.StartsWith("PathOfExile", StringComparison.OrdinalIgnoreCase)) continue;
                found = true;
                try { var mm = p.MainModule; } catch (System.ComponentModel.Win32Exception) { denied = true; } catch { }
            }
        } catch { }
        bool was = gameAdmin;
        gameAdmin = found && denied;
        if (gameAdmin != was) WriteState();
        if (gameAdmin && !adminWarned) {
            adminWarned = true;
            Balloon("게임이 관리자 권한으로 실행 중입니다. 단축키·클릭 통과가 안 되면 트레이 메뉴 [관리자 권한으로 다시 실행]을 눌러 주세요.");
        }
    }

    void RestartAsAdmin() {
        try {
            var psi = new ProcessStartInfo("powershell.exe",
                "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command \"Start-Sleep -Seconds 2; & '" + Path.Combine(dir, "overlay.ps1").Replace("'", "''") + "'\"");
            psi.UseShellExecute = true; psi.Verb = "runas"; psi.WindowStyle = ProcessWindowStyle.Hidden;
            Process.Start(psi);
            Quit();
        } catch { Balloon("관리자 권한 실행이 취소되었습니다."); }
    }

    void OpenLogFolder() {
        try {
            if (logPath != null) Process.Start("explorer.exe", "/select,\"" + logPath + "\"");
            else Balloon("아직 연결된 로그 파일이 없습니다.");
        } catch { }
    }

    class Owner : IWin32Window { public IntPtr Handle { get; set; } }

    // ---------- log file picker ----------
    void PickLog() {
        using (var d = new OpenFileDialog()) {
            d.Title = "POE2 로그 파일 선택 (게임 폴더\\logs\\Client.txt 또는 KakaoClient.txt)";
            d.Filter = "POE2 로그 (Client.txt, KakaoClient.txt)|Client.txt;KakaoClient.txt|텍스트 파일 (*.txt)|*.txt";
            try { if (logPath != null) d.InitialDirectory = Path.GetDirectoryName(logPath); } catch { }
            DialogResult r;
            if (target != IntPtr.Zero && IsWindow(target)) {
                bool wasClick = clickThrough;
                if (wasClick) { clickThrough = false; Apply(); }
                r = d.ShowDialog(new Owner { Handle = target });
                if (wasClick) { clickThrough = true; Apply(); }
            } else r = d.ShowDialog();
            if (r != DialogResult.OK) { note = DateTime.Now.ToString("HH:mm") + " 로그 파일 선택을 취소했습니다."; WriteState(); return; }
            SetCfg("LogPath", d.FileName);
            ReconnectLog();
            Balloon("로그 파일을 지정했습니다:\n" + d.FileName);
        }
    }

    void ResetLog() {
        SetCfg("LogPath", "");
        ReconnectLog();
        Balloon(logPath != null ? "자동으로 찾은 로그:\n" + logPath : "로그 파일을 자동으로 찾지 못했습니다. [로그 파일 지정]을 이용해 주세요.");
    }

    void ReconnectLog() {
        logPath = null; logPos = 0; detectWait = 0;
        level = 0; charName = ""; charClass = ""; rawLine = ""; area = ""; areaLevel = 0; scene = ""; parseSeq = 0; areaSeq = -1000; areaLogSec = -1000; onlyChar = null; chars.Clear();
        LogTick();
        if (logPath == null) WriteState();
    }

    // ---------- GitHub auto update ----------
    // update.txt (shipped with the files):  Repo=owner/name   Branch=main
    // config.txt (personal) may override with UpdateRepo= / UpdateBranch= and turn it off with AutoUpdate=0
    static readonly string[] Keep = { "config.txt", "state.js", "state.js.tmp", "update_sha.txt", "launcher_error.txt", "launcher_diag.txt", "launcher_webview2.txt" };

    void CheckUpdate(bool manual) {
        if (!manual && !AutoUpdateOn()) return;
        string upd = Path.Combine(dir, "update.txt");
        string repo = ReadKey(CfgPath, "UpdateRepo"); if (string.IsNullOrEmpty(repo)) repo = ReadKey(upd, "Repo");
        string branch = ReadKey(CfgPath, "UpdateBranch"); if (string.IsNullOrEmpty(branch)) branch = ReadKey(upd, "Branch");
        if (string.IsNullOrEmpty(branch)) branch = "main";
        if (string.IsNullOrEmpty(repo) || repo.Contains("YOUR-ID")) {
            if (manual) Balloon("update.txt 에 GitHub 저장소(Repo=아이디/저장소이름)를 먼저 적어 주세요.");
            return;
        }
        repo = repo.Trim().Trim('/');
        if (repo.StartsWith("https://github.com/", StringComparison.OrdinalIgnoreCase)) repo = repo.Substring(19).Trim('/');
        if (repo.EndsWith(".git")) repo = repo.Substring(0, repo.Length - 4);
        if (updating) return;
        updating = true;
        if (updPhase == "ready") { if (manual) Balloon("업데이트가 이미 준비되어 있습니다. [지금 재시작]을 눌러 적용해 주세요."); return; }
        if (manual) UpdSet("check", "업데이트를 확인하는 중입니다...");
        string r = repo, b = branch;
        ThreadPool.QueueUserWorkItem(_ => {
            try { DoUpdate(r, b, manual); }
            catch (Exception ex) {
                if (manual || updPhase == "down" || updPhase == "apply") UpdSet("err", ex.Message);
                else if (updPhase == "check") UpdSet("", "");
            }
            finally { updating = false; if (updPhase == "check") UpdSet("", ""); }
        });
    }

    void DoUpdate(string repo, string branch, bool manual) {
        ServicePointManager.SecurityProtocol |= (SecurityProtocolType)3072; // TLS 1.2
        string sha;
        using (var wc = new WebClient()) {
            wc.Headers["User-Agent"] = "GobalPOE2ActGuideOverlay";
            wc.Encoding = Encoding.UTF8;
            string j = wc.DownloadString("https://api.github.com/repos/" + repo + "/commits/" + Uri.EscapeDataString(branch));
            Match m = Regex.Match(j, "\"sha\"\\s*:\\s*\"([0-9a-f]{40})\"");
            if (!m.Success) throw new Exception("저장소 정보를 읽지 못했습니다.");
            sha = m.Groups[1].Value;
        }
        string shaFile = Path.Combine(dir, "update_sha.txt");
        string last = File.Exists(shaFile) ? File.ReadAllText(shaFile).Trim() : "";
        if (last == sha) { if (manual) pendingMsg = "이미 최신 버전입니다."; return; }
        Version localV = ReadVersion(Path.Combine(dir, "version.txt"));
        Version rawV = null;
        try {
            using (var wc = new WebClient()) {
                wc.Headers["User-Agent"] = "GobalPOE2ActGuideOverlay"; wc.Encoding = Encoding.UTF8;
                string vt = wc.DownloadString("https://raw.githubusercontent.com/" + repo + "/" + sha + "/version.txt");
                foreach (string line in vt.Split('\n')) { string t = line.Trim(); if (t.Length == 0 || t.StartsWith("#")) continue; Version.TryParse(t, out rawV); break; }
            }
        } catch { }
        if (rawV != null && localV != null && rawV <= localV) {
            File.WriteAllText(shaFile, sha);
            if (manual) pendingMsg = "이미 최신 버전입니다 (현재 " + localV + ").";
            return;
        }
        if (rawV != null) lock (updLock) { updNew = rawV.ToString(); }
        UpdSet("down", "새 버전" + (rawV != null ? " v" + rawV : "") + "을 내려받는 중입니다...");

        string tmp = Path.Combine(Path.GetTempPath(), "GobalActUpd_" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(tmp);
        try {
            string zip = Path.Combine(tmp, "u.zip");
            var req = (HttpWebRequest)WebRequest.Create("https://api.github.com/repos/" + repo + "/zipball/" + sha);
            req.UserAgent = "GobalPOE2ActGuideOverlay";
            using (var resp = req.GetResponse())
            using (var rs = resp.GetResponseStream())
            using (var fs = File.Create(zip)) {
                long total = resp.ContentLength, got = 0, shown = 0; byte[] buf = new byte[65536]; int n;
                while ((n = rs.Read(buf, 0, buf.Length)) > 0) {
                    fs.Write(buf, 0, n); got += n;
                    if (got - shown >= 131072) {
                        shown = got;
                        string mb = (got / 1048576.0).ToString("0.0") + " MB";
                        UpdSet("down", "새 버전" + (updNew != "" ? " v" + updNew : "") + "을 내려받는 중입니다... " + (total > 0 ? (got * 100 / total) + "% (" + mb + ")" : mb));
                    }
                }
            }
            UpdSet("apply", "내려받기 완료. 파일을 교체하는 중입니다...");
            string ex = Path.Combine(tmp, "x");
            ZipFile.ExtractToDirectory(zip, ex);
            string[] hits = Directory.GetFiles(ex, "overlay.html", SearchOption.AllDirectories);
            if (hits.Length == 0) throw new Exception("저장소에서 overlay.html 을 찾지 못했습니다.");
            string src = Path.GetDirectoryName(hits[0]);
            // apply only when the repository holds a NEWER build than this folder
            Version remoteV = ReadVersion(Path.Combine(src, "version.txt"));
            if (remoteV == null || (localV != null && remoteV <= localV)) {
                File.WriteAllText(shaFile, sha);
                UpdSet("", "");
                if (manual) pendingMsg = "이미 최신 버전입니다 (현재 " + (localV != null ? localV.ToString() : "?") + ", 저장소 " + (remoteV != null ? remoteV.ToString() : "버전 정보 없음") + ").";
                return;
            }
            var changed = new List<string>();
            foreach (string f in Directory.GetFiles(src, "*", SearchOption.AllDirectories)) {
                string rel = f.Substring(src.Length).TrimStart('\\');
                if (rel.StartsWith(".git", StringComparison.OrdinalIgnoreCase)) continue;
                if (Array.IndexOf(Keep, rel.ToLowerInvariant()) >= 0) continue;
                string dst = Path.Combine(dir, rel);
                byte[] nb = File.ReadAllBytes(f);
                if (File.Exists(dst)) {
                    byte[] ob = File.ReadAllBytes(dst);
                    if (ob.Length == nb.Length && Same(ob, nb)) continue;
                }
                Directory.CreateDirectory(Path.GetDirectoryName(dst));
                try { File.WriteAllBytes(dst, nb); }
                catch {
                    string old = dst + ".old";
                    try { if (File.Exists(old)) File.Delete(old); } catch { }
                    File.Move(dst, old);
                    File.WriteAllBytes(dst, nb);
                }
                changed.Add(rel);
            }
            File.WriteAllText(shaFile, sha);
            if (changed.Count == 0) { UpdSet("", ""); if (manual) pendingMsg = "이미 최신 버전입니다."; return; }
            lock (updLock) {
                updNew = remoteV.ToString();
                updHold = false; updDeadline = 0;
                updPhase = "ready"; updMsg = "v" + updNew + " 업데이트 준비 완료 (" + changed.Count + "개 파일)";
            }
            stateDirty = true;
            pendingMsg = "v" + updNew + " 업데이트가 준비되었습니다. " + UpdDelaySec + "초 뒤 자동으로 다시 시작합니다.";
        } finally {
            try { Directory.Delete(tmp, true); } catch { }
        }
    }

    public static Version ReadVersion(string f) {
        try {
            if (!File.Exists(f)) return null;
            foreach (string line in File.ReadAllLines(f)) {
                string t = line.Trim();
                if (t.Length == 0 || t.StartsWith("#")) continue;
                Version v; if (Version.TryParse(t, out v)) return v;
            }
        } catch { }
        return null;
    }

    static bool Same(byte[] a, byte[] b) {
        for (int i = 0; i < a.Length; i++) if (a[i] != b[i]) return false;
        return true;
    }

    void Restart() {
        try {
            string ps1 = Path.Combine(dir, "overlay.ps1").Replace("'", "''");
            var psi = new ProcessStartInfo("powershell.exe",
                "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command \"Start-Sleep -Seconds 3; & '" + ps1 + "'\"");
            psi.UseShellExecute = false; psi.CreateNoWindow = true;
            Process.Start(psi);
        } catch { }
        Quit();
    }

    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x0312) {
            switch (m.WParam.ToInt32()) {
                case 1: Step(10); break;
                case 2: Step(-10); break;
                case 3: clickThrough = !clickThrough; Apply(); break;
                case 4: onTop = !onTop; Apply(); break;
                case 5: if (target != IntPtr.Zero) { hidden = !hidden; ShowWindow(target, hidden ? 0 : 5); if (!hidden) Apply(); } break;
                case 6: Quit(); break;
                case 7: Step(10); break;
                case 8: Step(-10); break;
            }
        }
        base.WndProc(ref m);
    }

    public void Dispose() {
        for (int i = 1; i <= 8; i++) UnregisterHotKey(Handle, i);
        if (timer != null) timer.Stop();
        if (logTimer != null) logTimer.Stop();
        if (cmdTimer != null) cmdTimer.Stop();
        if (peekTimer != null) peekTimer.Stop();
        if (dragTimer != null) dragTimer.Stop();
        if (tray != null) { tray.Visible = false; tray.Dispose(); }
        DestroyHandle();
    }
}

public class SetupForm : Form {
    public static readonly string[] Leagues = {
        "Conquerors of Wraeclast (1.0 챌린지 리그)",
        "Conquerors of Wraeclast 하드코어",
        "스탠다드",
        "하드코어 스탠다드",
        "기타 (SSF·개인 리그 등)"
    };
    string dir;
    ComboBox name, league;
    TextBox log;
    Label logInfo;
    string autoLog;
    Label ttl2, ttlG;
    int LogicalToDeviceUnits6() { try { using (var g = CreateGraphics()) return (int)Math.Round(6 * g.DpiX / 96f); } catch { return 6; } }

    static string Cfg(string dir) { return Path.Combine(dir, "config.txt"); }

    static string Read(string dir, string key) {
        try {
            string f = Cfg(dir); if (!File.Exists(f)) return null;
            string v = null;
            foreach (string line in File.ReadAllLines(f)) {
                string t = line.Trim();
                if (t.StartsWith(key + "=", StringComparison.OrdinalIgnoreCase)) v = t.Substring(key.Length + 1).Trim().Trim('"');
            }
            return v;
        } catch { return null; }
    }

    static void Write(string dir, string key, string val) {
        var lines = new List<string>();
        string f = Cfg(dir);
        if (File.Exists(f)) lines.AddRange(File.ReadAllLines(f));
        bool done = false;
        for (int i = 0; i < lines.Count; i++) {
            if (lines[i].Trim().StartsWith(key + "=", StringComparison.OrdinalIgnoreCase)) {
                if (!done) { lines[i] = key + "=" + val; done = true; } else { lines.RemoveAt(i); i--; }
            }
        }
        if (!done) lines.Add(key + "=" + val);
        File.WriteAllLines(f, lines.ToArray(), new UTF8Encoding(true));
    }

    public static bool Needed(string dir) {
        return Read(dir, "Character") == null || Read(dir, "League") == null;
    }

    public static bool Run(string dir, bool again) {
        // v2.4.10: draw at the real screen scale (125%/150%) instead of a stretched, blurry 100% bitmap
        IntPtr oldDpi = IntPtr.Zero;
        try { oldDpi = SetThreadDpiAwarenessContext(new IntPtr(-2)); } catch { }   // DPI_AWARENESS_CONTEXT_SYSTEM_AWARE
        try {
            LoadFonts(dir);
            using (var f = new SetupForm(dir, again)) return f.ShowDialog() == DialogResult.OK;
        } finally {
            if (oldDpi != IntPtr.Zero) { try { SetThreadDpiAwarenessContext(oldDpi); } catch { } }
        }
    }
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr ctx);
    // v2.4.9: same look as the overlay (Pretendard text, Cinzel "GOBAL"), loaded from the fonts folder; Malgun Gothic if anything fails
    [DllImport("gdi32.dll", CharSet = CharSet.Unicode)] static extern int AddFontResourceEx(string name, uint fl, IntPtr res);
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int attr, ref int val, int size);
    static System.Drawing.Text.PrivateFontCollection pfc;
    static FontFamily famMed, famBold, famTitle;
    static void LoadFonts(string dir) {
        if (pfc != null) return;
        pfc = new System.Drawing.Text.PrivateFontCollection();
        foreach (string fn in new[] { "Pretendard-Medium.ttf", "Pretendard-Bold.ttf", "Cinzel-Bold.ttf" }) {
            try {
                string f = Path.Combine(dir, "fonts", fn);
                if (!File.Exists(f)) continue;
                pfc.AddFontFile(f);
                AddFontResourceEx(f, 0x10, IntPtr.Zero);   // FR_PRIVATE: lets GDI text drawing find it too
            } catch { }
        }
        try {
            foreach (FontFamily ff in pfc.Families) {
                if (ff.Name == "Pretendard Medium" && ff.IsStyleAvailable(FontStyle.Regular)) famMed = ff;
                else if (ff.Name == "Pretendard" && ff.IsStyleAvailable(FontStyle.Bold)) famBold = ff;
                else if (ff.Name == "Cinzel" && ff.IsStyleAvailable(FontStyle.Bold)) famTitle = ff;
            }
        } catch { }
    }
    static Font Installed(string name, float size, FontStyle st) {
        try { var f = new Font(name, size, st); if (f.Name == name) return f; f.Dispose(); } catch { }
        return null;
    }
    static Font UiFont(float size, bool bold) {
        Font sys = bold ? Installed("Pretendard", size, FontStyle.Bold) : Installed("Pretendard Medium", size, FontStyle.Regular);
        if (sys != null) return sys;   // Pretendard already installed on this PC
        try {
            if (bold && famBold != null) return new Font(famBold, size, FontStyle.Bold);
            if (!bold && famMed != null) return new Font(famMed, size, FontStyle.Regular);
        } catch { }
        return new Font("Malgun Gothic", size, bold ? FontStyle.Bold : FontStyle.Regular);
    }
    static Font TitleFont(float size) {
        Font sys = Installed("Cinzel", size, FontStyle.Bold); if (sys != null) return sys;
        try { if (famTitle != null) return new Font(famTitle, size, FontStyle.Bold); } catch { }
        return UiFont(size, true);
    }
    protected override void OnHandleCreated(EventArgs e) {
        base.OnHandleCreated(e);
        try { int on = 1; DwmSetWindowAttribute(Handle, 20, ref on, 4); } catch { }          // dark title bar (Windows 10 20H1+)
        try { int c = 0x00201C1A; DwmSetWindowAttribute(Handle, 35, ref c, 4); } catch { }   // caption colour #1a1c20 (Windows 11)
        try { int c = 0x003E3734; DwmSetWindowAttribute(Handle, 34, ref c, 4); } catch { }   // border colour #34373e (Windows 11)
    }

    static Label L(string t, int y, Color c, float size, bool bold) {
        var l = new Label();
        l.Text = t; l.AutoSize = false; l.Left = 20; l.Top = y; l.Width = 420; l.Height = (int)(size * 2.1f);
        l.ForeColor = c; l.Font = UiFont(size, bold); l.BackColor = Color.Transparent;
        return l;
    }

    SetupForm(string dir, bool again) {
        this.dir = dir;
        // v2.4.9: overlay theme (grey tool window, white text, gold accents)
        Color bg = Color.FromArgb(29, 31, 35), gold = Color.FromArgb(240, 215, 138), txt = Color.FromArgb(230, 232, 236), dim = Color.FromArgb(154, 160, 170), box = Color.FromArgb(22, 24, 27);
        Text = "Gobal POE2 Act Guide Overlay · 초기 설정";
        FormBorderStyle = FormBorderStyle.FixedDialog; MaximizeBox = false; MinimizeBox = false;
        StartPosition = FormStartPosition.CenterScreen; TopMost = true;
        ClientSize = new Size(460, 430); BackColor = bg; ForeColor = txt;
        Font = UiFont(9.5f, false);
        try { string ico = Path.Combine(dir, "icon.ico"); if (File.Exists(ico)) Icon = new Icon(ico); } catch { }

        try { string pi = Path.Combine(dir, "paw.png"); if (File.Exists(pi)) { var pb = new PictureBox(); pb.Image = Image.FromStream(new MemoryStream(File.ReadAllBytes(pi))); pb.SizeMode = PictureBoxSizeMode.Zoom; pb.Left = 18; pb.Top = 10; pb.Width = 34; pb.Height = 34; Controls.Add(pb); } } catch { }
        var ttl = L("GOBAL", 14, gold, 15f, true); ttl.Font = TitleFont(15f); ttl.AutoSize = true; ttl.Left = 58; Controls.Add(ttl);
        ttl2 = L("액트 가이드 오버레이", 17, txt, 12f, true); ttl2.AutoSize = true; ttl2.Left = ttl.Right + 6; Controls.Add(ttl2); ttlG = ttl;
        Controls.Add(L(again ? "설정을 다시 고릅니다." : "처음 실행입니다. 아래 세 가지를 확인한 뒤 [시작]을 누르세요.", 50, dim, 9.5f, false));

        // 1. character
        Controls.Add(L("1. 캐릭터 이름", 84, gold, 10.5f, true));
        name = new ComboBox(); name.DropDownStyle = ComboBoxStyle.DropDown; name.Font = UiFont(10f, false);   // v2.4.11: input boxes get their own font (they shrank when they inherited it)
        name.SetBounds(20, 110, 420, 26); name.BackColor = box; name.ForeColor = txt; name.FlatStyle = FlatStyle.Flat;
        Controls.Add(name);
        Controls.Add(L("로그에서 찾은 이름은 목록에 나옵니다. 없으면 직접 입력하세요. 비워 두면 모든 캐릭터를 따라갑니다.", 138, dim, 8.5f, false));
        Controls[Controls.Count - 1].Height = 34;

        // 2. league
        Controls.Add(L("2. 리그", 178, gold, 10.5f, true));
        league = new ComboBox(); league.DropDownStyle = ComboBoxStyle.DropDownList; league.Font = UiFont(10f, false);
        league.SetBounds(20, 204, 420, 26); league.BackColor = box; league.ForeColor = txt; league.FlatStyle = FlatStyle.Flat;
        league.Items.AddRange(Leagues);
        Controls.Add(league);

        // 3. log file
        Controls.Add(L("3. 게임 로그 파일 (Client.txt / KakaoClient.txt)", 244, gold, 10.5f, true));
        log = new TextBox(); log.Font = UiFont(10f, false); log.SetBounds(20, 270, 330, 26); log.BackColor = box; log.ForeColor = txt; log.BorderStyle = BorderStyle.FixedSingle;
        Controls.Add(log);
        var browse = new Button(); browse.Text = "찾아보기"; browse.SetBounds(356, 268, 84, 28);
        Style(browse, gold);
        browse.Click += (s, e) => Browse();
        Controls.Add(browse);
        logInfo = L("", 300, dim, 8.5f, false); logInfo.Height = 34;
        Controls.Add(logInfo);

        var ok = new Button(); ok.Text = "시작"; ok.SetBounds(240, 376, 96, 34); Style(ok, gold);
        var cancel = new Button(); cancel.Text = again ? "취소" : "닫기"; cancel.SetBounds(344, 376, 96, 34); Style(cancel, dim);
        ok.Click += (s, e) => Save();
        cancel.Click += (s, e) => { DialogResult = DialogResult.Cancel; Close(); };
        Controls.Add(ok); Controls.Add(cancel);
        AcceptButton = ok; CancelButton = cancel;

        // fill current values
        string cfgLog = Read(dir, "LogPath");
        autoLog = OverlayCtl.AutoDetect();
        string useLog = (!string.IsNullOrEmpty(cfgLog) && File.Exists(cfgLog)) ? cfgLog : autoLog;
        log.Text = useLog ?? "";
        logInfo.Text = useLog == null ? "로그 파일을 자동으로 찾지 못했습니다. [찾아보기]로 게임 폴더\\logs 안의 파일을 골라 주세요."
                     : (useLog == autoLog ? "자동으로 찾았습니다." : "config.txt 에 지정된 경로입니다.");
        FillNames(useLog);
        string ch = Read(dir, "Character");
        if (!string.IsNullOrEmpty(ch)) name.Text = ch; else if (name.Items.Count > 0) name.SelectedIndex = 0;
        string lg = Read(dir, "League");
        int li = lg == null ? -1 : Array.IndexOf(Leagues, lg);
        league.SelectedIndex = li >= 0 ? li : 0;
        // layout above is in 100% pixels; scale it to the screen DPI (fonts are in points and already follow the DPI)
        AutoScaleDimensions = new SizeF(96F, 96F);
        AutoScaleMode = AutoScaleMode.Dpi;
        try { PerformAutoScale(); } catch { }
        // the title text sits right after "GOBAL" at the scaled size, centred on it
        try { ttl2.Left = ttlG.Right + LogicalToDeviceUnits6(); ttl2.Top = ttlG.Top + Math.Max(0, (ttlG.Height - ttl2.Height) / 2); } catch { }
    }

    static void Style(Button b, Color c) {
        b.FlatStyle = FlatStyle.Flat; b.FlatAppearance.BorderColor = c; b.ForeColor = c;
        b.BackColor = Color.FromArgb(37, 39, 44); b.Font = UiFont(9.5f, true);
        b.FlatAppearance.MouseOverBackColor = Color.FromArgb(48, 52, 59); b.FlatAppearance.MouseDownBackColor = Color.FromArgb(58, 62, 70);
    }

    void FillNames(string logFile) {
        name.Items.Clear();
        if (string.IsNullOrEmpty(logFile) || !File.Exists(logFile)) return;
        foreach (string n in OverlayCtl.ScanNames(logFile)) name.Items.Add(n);
    }

    void Browse() {
        using (var d = new OpenFileDialog()) {
            d.Title = "POE2 로그 파일 선택";
            d.Filter = "POE2 로그 (Client.txt, KakaoClient.txt)|Client.txt;KakaoClient.txt|텍스트 파일 (*.txt)|*.txt";
            try { if (log.Text.Length > 0) d.InitialDirectory = Path.GetDirectoryName(log.Text); } catch { }
            if (d.ShowDialog(this) != DialogResult.OK) return;
            log.Text = d.FileName;
            logInfo.Text = "직접 고른 파일입니다.";
            string keep = name.Text;
            FillNames(d.FileName);
            name.Text = keep;
            if (name.Text.Length == 0 && name.Items.Count > 0) name.SelectedIndex = 0;
        }
    }

    void Save() {
        string lp = log.Text.Trim().Trim('"');
        if (lp.Length > 0 && !File.Exists(lp) && !Directory.Exists(lp)) {
            MessageBox.Show(this, "로그 파일 경로가 올바르지 않습니다.\n[찾아보기]로 다시 골라 주세요.", Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            return;
        }
        try {
            Write(dir, "Character", name.Text.Trim());
            Write(dir, "League", league.SelectedItem as string ?? Leagues[0]);
            Write(dir, "LogPath", (lp.Length > 0 && !string.Equals(lp, autoLog, StringComparison.OrdinalIgnoreCase)) ? lp : "");
        } catch (Exception ex) {
            MessageBox.Show(this, "config.txt 저장 실패: " + ex.Message, Text);
            return;
        }
        DialogResult = DialogResult.OK;
        Close();
    }
}
'@

for ($__try = 1; $__try -le 3; $__try++) {
    if ('OverlayCtl' -as [type]) { break }
    try {
        Add-Type -ReferencedAssemblies $refs -IgnoreWarnings -TypeDefinition $__csCode
        break
    } catch {
        if ($__try -eq 3) { throw }
        Start-Sleep -Milliseconds 400
    }
}

$__hostCode = @'
using System;
using System.IO;
using System.Drawing;
using System.Diagnostics;
using System.Windows.Forms;
using System.Runtime.InteropServices;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

// Our own borderless window with the overlay page inside WebView2 (no Edge title bar at all).
public class OvHost : Form {
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr c);
    [DllImport("user32.dll")] static extern uint GetDpiForWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RC r);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint f);
    [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr MonitorFromRect(ref RC r, uint flags);
    [StructLayout(LayoutKind.Sequential)] struct RC { public int L, T, R, B; }

    public static string LastError = "";
    WebView2 wv;
    string url, udf, winFile, edgeExe, edgeArgs, logFile;
    bool ready = false, failed = false;
    Timer guard;

    static IntPtr DpiOn() { try { return SetThreadDpiAwarenessContext(new IntPtr(-4)); } catch { return IntPtr.Zero; } }
    static void DpiOff(IntPtr o) { if (o != IntPtr.Zero) { try { SetThreadDpiAwarenessContext(o); } catch { } } }

    protected override CreateParams CreateParams {
        get { CreateParams cp = base.CreateParams; cp.Style |= 0x00020000; return cp; }   // WS_MINIMIZEBOX: taskbar click restores
    }

    public static OvHost Start(string url, string udf, string loaderDir, string ico, string winFile, string logFile, string edgeExe, string edgeArgs) {
        try { if (!string.IsNullOrEmpty(loaderDir)) CoreWebView2Environment.SetLoaderDllFolderPath(loaderDir); } catch (Exception ex) { LastError = "loader: " + ex.Message; }
        string v = null;
        try { v = CoreWebView2Environment.GetAvailableBrowserVersionString((string)null); } catch (Exception ex) { LastError = "runtime: " + ex.Message; }
        if (string.IsNullOrEmpty(v)) { if (LastError.Length == 0) LastError = "WebView2 runtime not found"; return null; }
        IntPtr old = DpiOn();
        try {
            OvHost f = new OvHost(url, udf, ico, winFile, logFile, edgeExe, edgeArgs);
            IntPtr h = f.Handle;   // create the window (hidden) so we can size it in real pixels first
            f.PlaceWindow(h);
            f.Show();
            return f;
        } catch (Exception ex) { LastError = "form: " + ex.Message; return null; }
        finally { DpiOff(old); }
    }

    OvHost(string url, string udf, string ico, string winFile, string logFile, string edgeExe, string edgeArgs) {
        this.url = url; this.udf = udf; this.winFile = winFile; this.logFile = logFile; this.edgeExe = edgeExe; this.edgeArgs = edgeArgs;
        AutoScaleMode = AutoScaleMode.None;
        FormBorderStyle = FormBorderStyle.None;
        StartPosition = FormStartPosition.Manual;
        ShowInTaskbar = true;
        BackColor = Color.FromArgb(29, 31, 35);
        Text = "Gobal Overlay (loading)";   // the launcher looks for the page title, so it ignores us until the page is in
        try { if (File.Exists(ico)) Icon = new Icon(ico); } catch { }
        Location = new Point(20, 80); Size = new Size(390, 860);
        wv = new WebView2();
        wv.Dock = DockStyle.Fill;
        wv.DefaultBackgroundColor = BackColor;
        CoreWebView2CreationProperties cp = new CoreWebView2CreationProperties();
        cp.UserDataFolder = udf;
        wv.CreationProperties = cp;
        wv.CoreWebView2InitializationCompleted += OnInit;
        Controls.Add(wv);
        Shown += (s, e) => {
            try { wv.EnsureCoreWebView2Async(null); } catch (Exception ex) { Fail("ensure: " + ex.Message); }
        };
        guard = new Timer(); guard.Interval = 20000;
        guard.Tick += (s, e) => { guard.Stop(); if (!ready) Fail("timeout: WebView2 did not start in 20 s"); };
        guard.Start();
        FormClosing += (s, e) => SaveBounds();
    }

    void PlaceWindow(IntPtr h) {
        uint dpi = 96; try { dpi = GetDpiForWindow(h); } catch { } if (dpi == 0) dpi = 96;
        int x = 20 * (int)dpi / 96, y = 80 * (int)dpi / 96, w = 390 * (int)dpi / 96, hh = 860 * (int)dpi / 96;
        try {
            if (File.Exists(winFile)) {
                string[] p = File.ReadAllText(winFile).Trim().Split(',');
                int a, b, c, d;
                if (p.Length == 4 && int.TryParse(p[0], out a) && int.TryParse(p[1], out b) && int.TryParse(p[2], out c) && int.TryParse(p[3], out d) && c >= 200 && d >= 150) {
                    RC r = new RC(); r.L = a; r.T = b; r.R = a + c; r.B = b + 40;
                    if (MonitorFromRect(ref r, 0) != IntPtr.Zero) { x = a; y = b; w = c; hh = d; }   // 0 = MONITOR_DEFAULTTONULL: only if still on a screen
                }
            }
        } catch { }
        SetWindowPos(h, IntPtr.Zero, x, y, w, hh, 0x0004 | 0x0010);   // NOZORDER|NOACTIVATE
    }

    void SaveBounds() {
        try {
            if (!IsHandleCreated || IsZoomed(Handle) || IsIconic(Handle)) return;
            IntPtr old = DpiOn(); RC r;
            try { if (!GetWindowRect(Handle, out r)) return; } finally { DpiOff(old); }
            File.WriteAllText(winFile, r.L + "," + r.T + "," + (r.R - r.L) + "," + (r.B - r.T));
        } catch { }
    }

    void OnInit(object sender, CoreWebView2InitializationCompletedEventArgs e) {
        if (!e.IsSuccess) { Fail("init: " + (e.InitializationException != null ? e.InitializationException.Message : "unknown")); return; }
        try {
            CoreWebView2 c = wv.CoreWebView2;
            c.Settings.IsStatusBarEnabled = false;
            c.Settings.IsZoomControlEnabled = false;
            c.Settings.AreDefaultContextMenusEnabled = true;
            c.DocumentTitleChanged += (s, a) => { string t = c.DocumentTitle; if (!string.IsNullOrEmpty(t) && t.IndexOf("Gobal POE2 Act Guide Overlay", StringComparison.Ordinal) >= 0) Text = t; };
            c.NewWindowRequested += (s, a) => { a.Handled = true; try { Process.Start(a.Uri); } catch { } };
            c.ProcessFailed += (s, a) => { try { c.Reload(); } catch { } };
            ready = true; guard.Stop();
            c.Navigate(url);
        } catch (Exception ex) { Fail("setup: " + ex.Message); }
    }

    void Fail(string why) {
        if (failed || ready && why.StartsWith("timeout")) return;
        failed = true; LastError = why;
        try { File.WriteAllText(logFile, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + " WebView2 failed, using Edge window instead\r\n" + why + "\r\n"); } catch { }
        try { Process.Start(edgeExe, edgeArgs); } catch { }
        try { guard.Stop(); Close(); } catch { }
    }
}
'@

$__createdNew = $false
$__mutex = New-Object System.Threading.Mutex($true, 'Local\GobalPOE2ActGuideOverlay_Mutex', [ref]$__createdNew)
if (-not $__createdNew) {
    try {
        if (-not $__mutex.WaitOne(4000)) {
            [OverlayCtl]::FocusExisting('Gobal POE2 Act Guide Overlay')
            exit 0
        }
    } catch [System.Threading.AbandonedMutexException] { }
}

try {
    [System.Windows.Forms.Application]::EnableVisualStyles()

    # First run: character name / league / log file, before the overlay opens
    if ([SetupForm]::Needed($here)) {
        if (-not [SetupForm]::Run($here, $false)) { exit 0 }
    }

    $__edgeArgs = @(
        "`"--app=$url`"", "`"--user-data-dir=$profileDir`"", '--window-size=390,860',
        '--window-position=20,80', '--no-first-run', '--disable-background-mode',
        '--disable-features=Translate,msEdgeStartupBoost')

    # Preferred: our own borderless window with WebView2 inside (no Edge title bar at all).
    # Falls back to the old Edge app window if WebView2 is unavailable, or if config.txt has Host=edge.
    $__host = $null
    $__hostMode = ''
    try {
        $__cfgFile = Join-Path $here 'config.txt'
        if (Test-Path $__cfgFile) {
            foreach ($__ln in (Get-Content -LiteralPath $__cfgFile -Encoding UTF8)) {
                if ($__ln -match '^\s*Host\s*=\s*(\S+)') { $__hostMode = $Matches[1].ToLower() }
            }
        }
    } catch { }
    $__wvLog = Join-Path $here 'launcher_webview2.txt'
    if (Test-Path $__wvLog) { Remove-Item -LiteralPath $__wvLog -ErrorAction SilentlyContinue }
    if ($__hostMode -ne 'edge') {
        try {
            $__arch = switch ($env:PROCESSOR_ARCHITECTURE) { 'ARM64' { 'arm64' } 'x86' { 'x86' } default { if ([Environment]::Is64BitProcess) { 'x64' } else { 'x86' } } }
            $__appData = Join-Path $env:LOCALAPPDATA 'GobalPOE2ActOverlay'
            $__wvDir = $null
            foreach ($__d in @((Join-Path $here 'wv2'), (Join-Path $__appData 'wv2'))) {
                if ((Test-Path (Join-Path $__d 'Microsoft.Web.WebView2.Core.dll')) -and (Test-Path (Join-Path $__d 'Microsoft.Web.WebView2.WinForms.dll')) -and (Test-Path (Join-Path $__d "$__arch\WebView2Loader.dll"))) { $__wvDir = $__d; break }
            }
            if (-not $__wvDir) {
                # First run: fetch the WebView2 SDK files (Microsoft's NuGet package, ~10 MB) once
                $__wvDir = Join-Path $__appData 'wv2'
                New-Item -ItemType Directory -Force -Path $__wvDir | Out-Null
                $__splash = $null
                try {
                    $__splash = New-Object System.Windows.Forms.Form
                    $__splash.FormBorderStyle = 'None'; $__splash.StartPosition = 'CenterScreen'; $__splash.TopMost = $true
                    $__splash.Size = New-Object System.Drawing.Size(360, 70); $__splash.BackColor = [System.Drawing.Color]::FromArgb(29, 31, 35)
                    $__lb = New-Object System.Windows.Forms.Label
                    $__lb.Dock = 'Fill'; $__lb.TextAlign = 'MiddleCenter'; $__lb.ForeColor = [System.Drawing.Color]::White
                    $__lb.Text = "처음 실행 준비 중… (화면 구성 요소 내려받기, 한 번만)"
                    $__splash.Controls.Add($__lb); $__splash.Show(); $__splash.Refresh()
                } catch { }
                try {
                    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
                    $__pkg = Join-Path $__wvDir 'webview2.nupkg'
                    $__got = $false
                    foreach ($__u in @('https://www.nuget.org/api/v2/package/Microsoft.Web.WebView2/1.0.2903.40',
                                       'https://www.nuget.org/api/v2/package/Microsoft.Web.WebView2')) {
                        try {
                            $__rq = [Net.HttpWebRequest]::Create($__u); $__rq.Timeout = 30000; $__rq.ReadWriteTimeout = 30000; $__rq.UserAgent = 'GobalOverlay'
                            $__rs = $__rq.GetResponse(); $__st = $__rs.GetResponseStream(); $__fs = [IO.File]::Create($__pkg)
                            try { $__st.CopyTo($__fs) } finally { $__fs.Close(); $__rs.Close() }
                            $__got = $true; break
                        } catch { Add-Content -Path $__wvLog -Value ("download " + $__u + " : " + $_.Exception.Message) -Encoding UTF8 }
                    }
                    if ($__got) {
                        $__z = [IO.Compression.ZipFile]::OpenRead($__pkg)
                        try {
                            foreach ($__e in $__z.Entries) {
                                $__n = $__e.FullName -replace '\\', '/'
                                $__out = $null
                                if ($__n -match '^lib/net4[0-9]*/(Microsoft\.Web\.WebView2\.(Core|WinForms)\.dll)$') { $__out = Join-Path $__wvDir $Matches[1] }
                                elseif ($__n -match '^runtimes/win-(x64|x86|arm64)/native/WebView2Loader\.dll$') {
                                    $__sub = Join-Path $__wvDir $Matches[1]; New-Item -ItemType Directory -Force -Path $__sub | Out-Null
                                    $__out = Join-Path $__sub 'WebView2Loader.dll'
                                }
                                if ($__out) { [IO.Compression.ZipFileExtensions]::ExtractToFile($__e, $__out, $true) }
                            }
                        } finally { $__z.Dispose() }
                        Remove-Item -LiteralPath $__pkg -ErrorAction SilentlyContinue
                    }
                } finally { if ($__splash) { $__splash.Close(); $__splash.Dispose() } }
                if (-not ((Test-Path (Join-Path $__wvDir 'Microsoft.Web.WebView2.WinForms.dll')) -and (Test-Path (Join-Path $__wvDir "$__arch\WebView2Loader.dll")))) { $__wvDir = $null }
            }
            if ($__wvDir) {
                $__core = Join-Path $__wvDir 'Microsoft.Web.WebView2.Core.dll'
                $__wf = Join-Path $__wvDir 'Microsoft.Web.WebView2.WinForms.dll'
                if (-not ('OvHost' -as [type])) {
                    Add-Type -Path $__core
                    Add-Type -Path $__wf
                    Add-Type -ReferencedAssemblies @('System.Windows.Forms', 'System.Drawing', $__core, $__wf) -IgnoreWarnings -TypeDefinition $__hostCode
                }
                $__udf = Join-Path $__appData 'wv2data'
                # Keep progress saved by the old Edge window (localStorage of the page)
                $__oldLs = Join-Path $profileDir 'Default\Local Storage'
                $__newLs = Join-Path $__udf 'EBWebView\Default\Local Storage'
                if ((Test-Path $__oldLs) -and -not (Test-Path $__newLs)) {
                    try {
                        New-Item -ItemType Directory -Force -Path $__newLs | Out-Null
                        Get-ChildItem -LiteralPath $__oldLs -Recurse -File | ForEach-Object {
                            if ($_.Name -ne 'LOCK') {
                                $__rel = $_.FullName.Substring($__oldLs.Length).TrimStart('\')
                                $__dst = Join-Path $__newLs $__rel
                                New-Item -ItemType Directory -Force -Path (Split-Path -Parent $__dst) | Out-Null
                                try { Copy-Item -LiteralPath $_.FullName -Destination $__dst -Force } catch { }
                            }
                        }
                    } catch { }
                }
                $__host = [OvHost]::Start($url, $__udf, (Join-Path $__wvDir $__arch), (Join-Path $here 'icon.ico'),
                    (Join-Path $__appData 'window.txt'), $__wvLog, $edge, ($__edgeArgs -join ' '))
                if (-not $__host) { Add-Content -Path $__wvLog -Value ("start: " + [OvHost]::LastError) -Encoding UTF8 }
            }
        } catch {
            try { Add-Content -Path $__wvLog -Value ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + " " + ($_ | Out-String)) -Encoding UTF8 } catch { }
            $__host = $null
        }
    }
    if (-not $__host) {
        Start-Process -FilePath $edge -ArgumentList $__edgeArgs
    }

    $ctl = New-Object OverlayCtl -ArgumentList 'Gobal POE2 Act Guide Overlay', $here
    [System.Windows.Forms.Application]::Run()
} finally {
    try { $__mutex.ReleaseMutex() } catch { }
    try { $__mutex.Dispose() } catch { }
}
