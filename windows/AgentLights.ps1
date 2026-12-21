# Agent Lights pill: always-on-top status dots for your AI agents - one dot per agent session running in a
# terminal tab (Antigravity, Claude Code, Codex, Cursor, Grok, Hermes, ...), so two sessions = two dots.
# The agent machine picks each agent's tag: its first letter, or two letters when two agents share one.
# Left-click = bring up your terminal window (a normal local Windows Terminal with tabs) / click again
# to tuck it away. Drag = move. Hover a dot = highlight + details.
# Right-click a dot = 1-click Open or Close for that dot right at the top of the menu; plus Quick close,
# Close all with no window, Close terminal window, Reopen a closed session, Terminal transparency & scale,
# and Rave Neon / Classic pill colors & sizing.
# Ctrl+Wheel over the pill adjusts terminal transparency live; Shift+Wheel adjusts terminal scale;
# Alt+Wheel adjusts pill background tint.
# Needs nothing beyond Windows PowerShell 5.1 and Windows Terminal (both built into Windows 11).
# Settings: %APPDATA%\AgentLights\config.json (written by install.ps1); a parameter passed here wins.
# Appearance: %APPDATA%\AgentLights\appearance.json (saved automatically when you adjust settings).
# Log: %APPDATA%\AgentLights\pill.log (start, connected / can't reach and why, errors).
param(
    [string]$Server      = "",   # host[:port] or full status URL; several = comma-separated, tried in order
    [string]$Token       = "",   # from ~/.config/agent-lights/token on the agent machine
    [string]$SshHost     = "",   # what you type after `ssh` to reach the agent machine
    [string]$OpenCmd     = "",   # on the agent machine: attach / resume (default ~/.local/bin/agent-lights-open)
    [string]$TermProfile = ""    # empty = your Windows Terminal default profile
)
$cfgFile = Join-Path $env:APPDATA "AgentLights\config.json"
if (Test-Path $cfgFile) {
    try {
        $cfg = Get-Content -Raw $cfgFile | ConvertFrom-Json
        if (-not $Server      -and $cfg.server)      { $Server      = [string]$cfg.server }
        if (-not $Token       -and $cfg.token)       { $Token       = [string]$cfg.token }
        if (-not $SshHost     -and $cfg.sshHost)     { $SshHost     = [string]$cfg.sshHost }
        if (-not $OpenCmd     -and $cfg.openCmd)     { $OpenCmd     = [string]$cfg.openCmd }
        if (-not $TermProfile -and $cfg.termProfile) { $TermProfile = [string]$cfg.termProfile }
    } catch { }
}
if (-not $OpenCmd) { $OpenCmd = "~/.local/bin/agent-lights-open" }
$PillVersion = "2026.12.20c"
# what the pill did and why it stopped, if it ever does: %APPDATA%\AgentLights\pill.log
$logFile = Join-Path $env:APPDATA "AgentLights\pill.log"
function Write-PillLog([string]$line) {
    try {
        New-Item -ItemType Directory -Force (Split-Path $logFile) | Out-Null
        Add-Content -Path $logFile -Value ((Get-Date -Format "yyyy-MM-dd HH:mm:ss") + "  " + $line)
    } catch { }
}
$urls = @()
foreach ($s in ($Server -split ",")) {
    $s = $s.Trim()
    if (-not $s) { continue }
    if ($s -notmatch "^https?://") { if ($s -notmatch ":\d+$") { $s += ":8777" }; $s = "http://$s/status" }
    $urls += $s
}
$StatusUrls = $urls -join ","

try {
Add-Type -IgnoreWarnings -ErrorAction Stop -ReferencedAssemblies System.Windows.Forms, System.Drawing, System.Core -TypeDefinition @'
using Microsoft.Win32;
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.Net;
using System.Net.NetworkInformation;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;

public class DotRow {
    public string Letter = "", Color = "off", Id = "", Label = "", Text = "", Target = "";
    public bool Window = true;     // false = runs in tmux with nobody attached (no window shows it)
}

public class DotHit {
    public Rectangle Rect;
    public DotRow Row;
    public int Index;
}

public class UsageRow {
    public string Tag = "", Agent = "", Name = "", FiveReset = "", WeekReset = "", Credits = "", Detail = "";
    public int FivePct = -1, WeekPct = -1;
}

public class UsageHit {
    public Rectangle Rect;
    public UsageRow Row;
}

public class ToggleRow {
    public string Id = "", Label = "", Name = "", Detail = "", Health = "ok", Model = "", Spec = "";
    public bool On = false, Ready = false;
    public int Level = -1, Step = 0, Standard = -1, Max = 100, Min = 0;
}

public class ToggleHit {
    public Rectangle Rect;
    public ToggleRow Row;
}

public class TintPreset {
    public string Name;
    public Color Color;
    public TintPreset(string name, int r, int g, int b) {
        Name = name;
        Color = Color.FromArgb(r, g, b);
    }
}

public class SettingsDialog : Form {
    AgentLightsPill owner;
    TrackBar termOpSlider, termScaleSlider, pillScaleSlider, bgSlider;
    Label termOpVal, termScaleVal, pillScaleVal, bgVal;
    Button raveBtn, classicBtn;
    CheckBox borderChk, usageChk, togglesChk;
    Panel customPreview;
    ToolTip swTip = new ToolTip();
    bool raveMode;
    bool termScaleActive;
    bool loading = true;

    public SettingsDialog(AgentLightsPill owner, int termOpacity, int termScale, bool rave, int pillScale,
                          int bgAlpha, Color tintColor, bool showBorder, bool showUsage, bool showToggles, TintPreset[] presets) {
        this.owner = owner;
        this.raveMode = rave;
        this.termScaleActive = (termScale > 0);

        Text = "Agent Lights - Terminal & Pill Style";
        FormBorderStyle = FormBorderStyle.FixedToolWindow;
        StartPosition = FormStartPosition.Manual;
        TopMost = true;
        ShowInTaskbar = false;
        BackColor = Color.FromArgb(20, 18, 28);
        ForeColor = Color.FromArgb(234, 238, 248);
        Font = new Font("Segoe UI", 8.5f);
        ClientSize = new Size(340, 436);

        // ----- Section 1: Terminal Window -----
        Label h1 = new Label();
        h1.Text = "TERMINAL WINDOW (PowerShell / Windows Terminal)";
        h1.Font = new Font("Segoe UI", 8f, FontStyle.Bold);
        h1.ForeColor = Color.FromArgb(80, 235, 255);
        h1.Location = new Point(12, 10); h1.AutoSize = true;

        Label l1 = new Label(); l1.Text = "Transparency (opacity)"; l1.Location = new Point(12, 32); l1.AutoSize = true;
        termOpVal = new Label(); termOpVal.Location = new Point(236, 32); termOpVal.Size = new Size(92, 18); termOpVal.TextAlign = ContentAlignment.TopRight;
        termOpSlider = MakeSlider(12, 50, 316, 15, 100, Clamp(termOpacity, 15, 100));
        termOpSlider.ValueChanged += delegate { ApplyTerminal(false, false); };
        termOpSlider.MouseUp += delegate { ApplyTerminal(false, true); };
        termOpSlider.KeyUp += delegate { ApplyTerminal(false, true); };

        Label l2 = new Label(); l2.Text = "Window scale"; l2.Location = new Point(12, 82); l2.AutoSize = true;
        termScaleVal = new Label(); termScaleVal.Location = new Point(236, 82); termScaleVal.Size = new Size(92, 18); termScaleVal.TextAlign = ContentAlignment.TopRight;
        termScaleSlider = MakeSlider(12, 100, 244, 35, 100, termScale > 0 ? Clamp(termScale, 35, 100) : 70);
        termScaleSlider.ValueChanged += delegate {
            if (loading) return;
            termScaleActive = true;
            ApplyTerminal(true, false);
        };
        termScaleSlider.MouseUp += delegate {
            if (loading) return;
            termScaleActive = true;
            ApplyTerminal(true, true);
        };
        termScaleSlider.KeyUp += delegate {
            if (loading) return;
            termScaleActive = true;
            ApplyTerminal(true, true);
        };

        Button manualBtn = MakeBtn("Manual", 264, 99, 64, 24);
        manualBtn.Click += delegate {
            termScaleActive = false;
            SyncLabels();
            owner.SetTerminalStyle(termOpSlider.Value, 0, false, true);
        };
        swTip.SetToolTip(manualBtn, "Keep whatever terminal window size you drag manually");

        Panel div = new Panel();
        div.Location = new Point(12, 136); div.Size = new Size(316, 1);
        div.BackColor = Color.FromArgb(62, 56, 86);

        // ----- Section 2: Pill Style & Colors -----
        Label h2 = new Label();
        h2.Text = "PILL COLORS, SCALE & TINT";
        h2.Font = new Font("Segoe UI", 8f, FontStyle.Bold);
        h2.ForeColor = Color.FromArgb(206, 128, 255);
        h2.Location = new Point(12, 146); h2.AutoSize = true;

        Label lTheme = new Label(); lTheme.Text = "Color theme"; lTheme.Location = new Point(12, 172); lTheme.AutoSize = true;
        raveBtn = MakeBtn("Rave Neon", 122, 168, 98, 24);
        raveBtn.Click += delegate { raveMode = true; SyncThemeButtons(); ApplyPill(true); };
        classicBtn = MakeBtn("Classic", 228, 168, 98, 24);
        classicBtn.Click += delegate { raveMode = false; SyncThemeButtons(); ApplyPill(true); };

        Label l3 = new Label(); l3.Text = "Pill scale"; l3.Location = new Point(12, 202); l3.AutoSize = true;
        pillScaleVal = new Label(); pillScaleVal.Location = new Point(236, 202); pillScaleVal.Size = new Size(92, 18); pillScaleVal.TextAlign = ContentAlignment.TopRight;
        pillScaleSlider = MakeSlider(12, 220, 316, 80, 175, Clamp(pillScale, 80, 175));
        pillScaleSlider.ValueChanged += delegate { ApplyPill(false); };
        pillScaleSlider.MouseUp += delegate { ApplyPill(true); };
        pillScaleSlider.KeyUp += delegate { ApplyPill(true); };

        Label l4 = new Label(); l4.Text = "Pill background tint"; l4.Location = new Point(12, 252); l4.AutoSize = true;
        bgVal = new Label(); bgVal.Location = new Point(236, 252); bgVal.Size = new Size(92, 18); bgVal.TextAlign = ContentAlignment.TopRight;
        bgSlider = MakeSlider(12, 270, 316, 0, 100, Clamp(bgAlpha, 0, 100));
        bgSlider.ValueChanged += delegate { ApplyPill(false); };
        bgSlider.MouseUp += delegate { ApplyPill(true); };
        bgSlider.KeyUp += delegate { ApplyPill(true); };

        int sx = 12;
        for (int i = 0; i < presets.Length; i++) {
            TintPreset p = presets[i];
            Button sw = new Button();
            sw.Size = new Size(24, 22);
            sw.Location = new Point(sx, 304);
            sw.BackColor = p.Color;
            sw.FlatStyle = FlatStyle.Flat;
            sw.FlatAppearance.BorderColor = Color.FromArgb(115, 110, 138);
            sw.FlatAppearance.BorderSize = 1;
            sw.TabStop = false;
            sw.Click += delegate {
                customPreview.BackColor = p.Color;
                if (bgSlider.Value == 0) bgSlider.Value = 45;
                ApplyPill(true);
            };
            swTip.SetToolTip(sw, p.Name);
            Controls.Add(sw);
            sx += 28;
        }
        customPreview = new Panel();
        customPreview.Size = new Size(20, 22);
        customPreview.Location = new Point(sx + 6, 304);
        customPreview.BackColor = tintColor;
        customPreview.BorderStyle = BorderStyle.FixedSingle;

        Button pickBtn = MakeBtn("Custom...", sx + 32, 303, 92, 24);
        pickBtn.Click += delegate {
            using (ColorDialog cd = new ColorDialog()) {
                cd.Color = customPreview.BackColor;
                cd.FullOpen = true;
                if (cd.ShowDialog(this) == DialogResult.OK) {
                    customPreview.BackColor = cd.Color;
                    if (bgSlider.Value == 0) bgSlider.Value = 45;
                    ApplyPill(true);
                }
            }
        };

        borderChk = new CheckBox();
        borderChk.Text = "Show border";
        borderChk.Location = new Point(12, 342);
        borderChk.AutoSize = true;
        borderChk.Checked = showBorder;
        borderChk.CheckedChanged += delegate { ApplyPill(true); };

        usageChk = new CheckBox();
        usageChk.Text = "Show usage battery";
        usageChk.Location = new Point(132, 342);
        usageChk.AutoSize = true;
        usageChk.Checked = showUsage;
        usageChk.CheckedChanged += delegate { ApplyPill(true); };
        swTip.SetToolTip(usageChk, "Show 5h & weekly battery % when a supported service is active");

        togglesChk = new CheckBox();
        togglesChk.Text = "Show on/off buttons";
        togglesChk.Location = new Point(12, 366);
        togglesChk.AutoSize = true;
        togglesChk.Checked = showToggles;
        togglesChk.CheckedChanged += delegate { ApplyPill(true); };
        swTip.SetToolTip(togglesChk, "Show 1-click toggle chips (e.g. Cloud Orch) configured on the agent machine");

        Button resetBtn = MakeBtn("Reset", 190, 396, 64, 26);
        resetBtn.Click += delegate {
            loading = true;
            termOpSlider.Value = 88;
            termScaleActive = false;
            termScaleSlider.Value = 70;
            raveMode = true;
            pillScaleSlider.Value = 100;
            bgSlider.Value = 80;
            customPreview.BackColor = Color.FromArgb(16, 14, 24);
            borderChk.Checked = true;
            usageChk.Checked = true;
            togglesChk.Checked = true;
            SyncThemeButtons();
            SyncLabels();
            loading = false;
            owner.ResetAllAppearance();
        };

        Button doneBtn = MakeBtn("Done", 262, 396, 66, 26);
        doneBtn.BackColor = Color.FromArgb(72, 46, 128);
        doneBtn.FlatAppearance.BorderColor = Color.FromArgb(148, 102, 235);
        doneBtn.ForeColor = Color.White;
        doneBtn.Click += delegate { Close(); };

        Controls.AddRange(new Control[] {
            h1, l1, termOpVal, termOpSlider, l2, termScaleVal, termScaleSlider, manualBtn, div,
            h2, lTheme, raveBtn, classicBtn, l3, pillScaleVal, pillScaleSlider, l4, bgVal, bgSlider,
            customPreview, pickBtn, borderChk, usageChk, togglesChk, resetBtn, doneBtn
        });
        SyncThemeButtons();
        SyncLabels();
        loading = false;

        // park cleanly below the pill, clamped to the current screen
        Rectangle wa = Screen.FromControl(owner).WorkingArea;
        int x = owner.Left + (owner.Width - Width) / 2;
        int y = owner.Bottom + 8;
        if (y + Height > wa.Bottom) y = owner.Top - Height - 8;
        if (x < wa.Left + 4) x = wa.Left + 4;
        if (x + Width > wa.Right - 4) x = wa.Right - Width - 4;
        if (y < wa.Top + 4) y = wa.Top + 4;
        Location = new Point(x, y);
    }

    TrackBar MakeSlider(int x, int y, int w, int min, int max, int val) {
        TrackBar tb = new TrackBar();
        tb.AutoSize = false;
        tb.TickStyle = TickStyle.None;
        tb.Location = new Point(x, y);
        tb.Size = new Size(w, 24);
        tb.Minimum = min; tb.Maximum = max;
        tb.SmallChange = 5; tb.LargeChange = 10;
        tb.Value = val;
        tb.BackColor = BackColor;
        return tb;
    }

    Button MakeBtn(string text, int x, int y, int w, int h) {
        Button b = new Button();
        b.Text = text;
        b.Location = new Point(x, y);
        b.Size = new Size(w, h);
        b.FlatStyle = FlatStyle.Flat;
        b.FlatAppearance.BorderColor = Color.FromArgb(84, 78, 112);
        b.BackColor = Color.FromArgb(36, 33, 50);
        b.ForeColor = ForeColor;
        return b;
    }

    void SyncThemeButtons() {
        raveBtn.BackColor = raveMode ? Color.FromArgb(62, 34, 112) : Color.FromArgb(34, 32, 46);
        raveBtn.FlatAppearance.BorderColor = raveMode ? Color.FromArgb(0, 235, 255) : Color.FromArgb(78, 74, 96);
        classicBtn.BackColor = !raveMode ? Color.FromArgb(46, 68, 98) : Color.FromArgb(34, 32, 46);
        classicBtn.FlatAppearance.BorderColor = !raveMode ? Color.FromArgb(140, 175, 220) : Color.FromArgb(78, 74, 96);
    }

    protected override void OnFormClosing(FormClosingEventArgs e) {
        if (!loading) {
            owner.SetTerminalStyle(termOpSlider.Value, termScaleActive ? termScaleSlider.Value : 0, false, true);
            ApplyPill(true);
        }
        base.OnFormClosing(e);
    }

    protected override void OnFormClosed(FormClosedEventArgs e) {
        try { swTip.Dispose(); } catch { }
        base.OnFormClosed(e);
    }

    static int Clamp(int v, int lo, int hi) { return v < lo ? lo : v > hi ? hi : v; }

    public void SyncFromOwner(int termOpacity, int termScale, bool rave, int pillScale, int bgAlpha, Color tintColor, bool showBorder, bool showUsage, bool showToggles) {
        loading = true;
        termOpSlider.Value = Clamp(termOpacity, 15, 100);
        termScaleActive = (termScale > 0);
        if (termScale > 0) termScaleSlider.Value = Clamp(termScale, 35, 100);
        raveMode = rave;
        pillScaleSlider.Value = Clamp(pillScale, 80, 175);
        bgSlider.Value = Clamp(bgAlpha, 0, 100);
        customPreview.BackColor = tintColor;
        borderChk.Checked = showBorder;
        usageChk.Checked = showUsage;
        togglesChk.Checked = showToggles;
        SyncThemeButtons();
        SyncLabels();
        loading = false;
    }

    void SyncLabels() {
        termOpVal.Text = termOpSlider.Value == 100 ? "100% (solid)" : termOpSlider.Value + "%";
        termScaleVal.Text = termScaleActive ? termScaleSlider.Value + "% screen" : "Manual";
        pillScaleVal.Text = pillScaleSlider.Value + "%";
        bgVal.Text = bgSlider.Value == 0 ? "0% (clear)" : bgSlider.Value + "%";
    }

    void ApplyTerminal(bool applySize, bool save) {
        if (loading) return;
        SyncLabels();
        owner.SetTerminalStyle(termOpSlider.Value, termScaleActive ? termScaleSlider.Value : 0, applySize, save);
    }

    void ApplyPill(bool save) {
        if (loading) return;
        SyncLabels();
        owner.SetPillAppearance(raveMode, pillScaleSlider.Value, bgSlider.Value, owner.OverallAlpha, customPreview.BackColor, borderChk.Checked, usageChk.Checked, togglesChk.Checked, save);
    }
}

public class AgentLightsPill : Form {
    [StructLayout(LayoutKind.Sequential)]
    struct POINT { public int x, y; public POINT(int x, int y) { this.x = x; this.y = y; } }
    [StructLayout(LayoutKind.Sequential)]
    struct SIZE { public int cx, cy; public SIZE(int cx, int cy) { this.cx = cx; this.cy = cy; } }
    [StructLayout(LayoutKind.Sequential)]
    struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    struct BLENDFUNCTION {
        public byte BlendOp;
        public byte BlendFlags;
        public byte SourceConstantAlpha;
        public byte AlphaFormat;
    }

    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr p);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern void SwitchToThisWindow(IntPtr h, bool altTab);
    [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll", SetLastError = true)] static extern int GetWindowLong(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll", SetLastError = true)] static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);
    [DllImport("user32.dll", SetLastError = true)] static extern bool SetLayeredWindowAttributes(IntPtr hwnd, uint crKey, byte bAlpha, uint dwFlags);
    [DllImport("user32.dll", ExactSpelling = true, SetLastError = true)]
    static extern bool UpdateLayeredWindow(IntPtr hwnd, IntPtr hdcDst, ref POINT pptDst, ref SIZE psize,
        IntPtr hdcSrc, ref POINT pprSrc, int crKey, ref BLENDFUNCTION pblend, int dwFlags);
    [DllImport("user32.dll", ExactSpelling = true, SetLastError = true)]
    static extern IntPtr GetDC(IntPtr hWnd);
    [DllImport("user32.dll", ExactSpelling = true, SetLastError = true)]
    static extern int ReleaseDC(IntPtr hWnd, IntPtr hDC);
    [DllImport("gdi32.dll", ExactSpelling = true, SetLastError = true)]
    static extern IntPtr CreateCompatibleDC(IntPtr hDC);
    [DllImport("gdi32.dll", ExactSpelling = true, SetLastError = true)]
    static extern bool DeleteDC(IntPtr hdc);
    [DllImport("gdi32.dll", ExactSpelling = true, SetLastError = true)]
    static extern IntPtr SelectObject(IntPtr hDC, IntPtr hObject);
    [DllImport("gdi32.dll", ExactSpelling = true, SetLastError = true)]
    static extern bool DeleteObject(IntPtr hObject);

    static readonly IntPtr HWND_TOPMOST = new IntPtr(-1), HWND_NOTOPMOST = new IntPtr(-2), HWND_BOTTOM = new IntPtr(1);
    const uint SWP_NOSIZE = 0x1, SWP_NOMOVE = 0x2, SWP_NOZORDER = 0x4, SWP_NOACTIVATE = 0x10, SWP_SHOWWINDOW = 0x40;
    const uint WM_CLOSE = 0x0010;
    const int GWL_EXSTYLE = -20;
    const int WS_EX_LAYERED = 0x00080000;
    const uint LWA_ALPHA = 0x02;
    const int ULW_ALPHA = 0x02;
    delegate bool EnumProc(IntPtr h, IntPtr p);
    const string WtClass = "CASCADIA_HOSTING_WINDOW_CLASS";
    const string WinName = "AgentLights";   // our own named Windows Terminal window

    static readonly TintPreset[] Presets = new TintPreset[] {
        new TintPreset("Rave Obsidian",  16, 14, 24),
        new TintPreset("Pure Black",      6,  6,  8),
        new TintPreset("Midnight Cyan",  10, 26, 44),
        new TintPreset("Ultraviolet",    32, 14, 56),
        new TintPreset("Acid Forest",    10, 34, 28),
        new TintPreset("Charcoal",       28, 28, 32),
        new TintPreset("Frosted Light", 220, 228, 240),
    };

    string[] urls; string token, profile, posFile, appearFile, sshHost, openCmd, appDir;
    volatile bool reachable;
    volatile string dotstr = "?:off";   // "tag:color,..." for every dot; also the pill's shape while offline
    volatile DotRow[] rows = null;   // per-dot detail from the agent machine (null = older server: dotstr only)
    volatile string[][] closedRows = new string[0][];   // recently ended: {tag, id, text}
    volatile UsageRow[] usageRows = new UsageRow[0];    // live 5h + weekly battery % for active services only
    volatile ToggleRow[] toggleRows = new ToggleRow[0]; // configurable 1-click on/off chips (e.g. Cloud Orch)
    volatile string tip = "connecting to your agent machine...";
    int pollSeq = 0;
    int renderedSeq = -1;
    bool dirty = true;
    int animTick = 0;
    Stopwatch animClock = Stopwatch.StartNew();
    int hoverIdx = -1;
    string hoverUsageAgent = "";
    string hoverToggleId = "";
    List<DotHit> hitBoxes = new List<DotHit>();
    List<UsageHit> usageHits = new List<UsageHit>();
    List<ToggleHit> toggleHits = new List<ToggleHit>();
    readonly object closeLock = new object();
    HashSet<string> closingIds = new HashSet<string>();
    readonly object toggleLock = new object();
    HashSet<string> togglingIds = new HashSet<string>();
    AutoResetEvent pollWake = new AutoResetEvent(false);
    volatile bool stopping = false;
    readonly object urlLock = new object();
    string stickyUrl = null;
    Dictionary<string, DateTime> urlCooldown = new Dictionary<string, DateTime>();
    volatile HttpWebRequest activePollReq = null;
    PowerModeChangedEventHandler powerHandler = null;
    NetworkAddressChangedEventHandler netHandler = null;

    // appearance & terminal controls (saved to %APPDATA%\AgentLights\appearance.json)
    int termOpacity = 88;                  // 15..100 Windows Terminal opacity (transparent overlay over games!)
    int termScale = 0;                     // 0 = manual size, 35..100 = % of screen working area
    bool raveMode = true;                  // true = electric neon glow LEDs + synthwave rim; false = Classic
    int pillScale = 100;                   // 80..175 % pill size
    int bgAlpha = 80;                      // 0 = fully transparent floating dots, 100 = solid pill
    int overallAlpha = 100;                // 25..100 overall pill opacity
    Color tintColor = Color.FromArgb(16, 14, 24);
    bool showBorder = true;
    bool showUsage = true;                 // true = show 5h & weekly battery % when a supported service is active
    bool showToggles = true;               // true = show 1-click toggle chips (e.g. Cloud Orch) on the pill
    bool zenAutoDim = true;                // true = softly dim when calm/unhovered; snap 100% on red, burst, or hover
    SettingsDialog settingsDlg = null;

    public int OverallAlpha { get { return overallAlpha; } }

    Point downAt; Point formAt; bool dragging; bool mouseDown;
    const double ToggleHoldSec = 0.75; // click-and-hold to toggle ON/OFF (prevents accidental taps)
    string holdToggleId = "";
    ToggleRow holdToggleRow = null;
    double holdStartSec = 0.0;
    bool holdFired = false;
    bool mouseInside = false;
    double zenFactor = 1.0;
    bool prevColorsReady = false;
    Dictionary<string, string> prevDotColors = new Dictionary<string, string>();
    Dictionary<string, double> doneBurstStart = new Dictionary<string, double>();
    Bitmap glowSprite = null;
    NeonHudForm hud = null;
    string lastHudKey = "";
    System.Windows.Forms.Timer uiTimer = new System.Windows.Forms.Timer();
    System.Windows.Forms.Timer adoptTimer = new System.Windows.Forms.Timer();
    Font labelFont = new Font("Segoe UI", 8f, FontStyle.Bold);
    Font microFont = new Font("Segoe UI", 6.8f, FontStyle.Bold);
    Font specFont = new Font("Segoe UI", 5.6f, FontStyle.Regular);
    int fontScale = 100;
    IntPtr term = IntPtr.Zero;               // the terminal window this pill shows / hides / tints / scales
    IntPtr app = IntPtr.Zero;                // the window you were in (game, movie...): it gets the keyboard back
    HashSet<IntPtr> before = new HashSet<IntPtr>();
    int adoptTicks;

    // ---------- log: %APPDATA%\AgentLights\pill.log (kept under 256 KB, one older copy) ----------
    public static string Version = "";
    public static string LogFile = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "AgentLights\\pill.log");
    static readonly object logLock = new object();
    public static void Log(string line) {
        try {
            lock (logLock) {
                Directory.CreateDirectory(Path.GetDirectoryName(LogFile));
                FileInfo fi = new FileInfo(LogFile);
                if (fi.Exists && fi.Length > 256 * 1024) { File.Copy(LogFile, LogFile + ".old", true); File.Delete(LogFile); }
                File.AppendAllText(LogFile, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + line + "\r\n",
                    new UTF8Encoding(false));
            }
        } catch { }
    }
    // an error in a click or a menu is logged and the pill keeps going (no "Unhandled exception" box over your game)
    public static void Guard() {
        try {
            Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException);
            Application.ThreadException += delegate (object s, ThreadExceptionEventArgs e) {
                Log("error (kept running): " + e.Exception);
            };
            AppDomain.CurrentDomain.UnhandledException += delegate (object s, UnhandledExceptionEventArgs e) {
                Log("crash: " + e.ExceptionObject);
            };
        } catch (Exception e) { Log("guard: " + e.Message); }
    }

    // scaled metrics for pillScale (80..175%)
    int Sc(int basePx) { return Math.Max(1, (int)Math.Round(basePx * (pillScale / 100.0))); }
    int DotPx { get { return Sc(13); } }
    int DotGapPx { get { return Sc(7); } }
    int LabelWPx { get { return Sc(13); } }
    int GroupGapPx { get { return Sc(11); } }
    int PadPx { get { return Sc(12); } }
    int PillH { get { return Sc(raveMode ? 36 : 28); } }
    int BattW { get { return Sc(46); } }
    int BattH { get { return Sc(8); } }
    int BattGapPx { get { return Sc(7); } }

    void SyncFont() {
        if (fontScale == pillScale) return;
        fontScale = pillScale;
        Font old = labelFont;
        Font oldM = microFont;
        Font oldS = specFont;
        labelFont = new Font("Segoe UI", (float)(8.0 * pillScale / 100.0), FontStyle.Bold);
        microFont = new Font("Segoe UI", (float)(6.8 * pillScale / 100.0), FontStyle.Bold);
        specFont = new Font("Segoe UI", (float)(5.6 * pillScale / 100.0), FontStyle.Regular);
        try { if (old != null) old.Dispose(); } catch { }
        try { if (oldM != null) oldM.Dispose(); } catch { }
        try { if (oldS != null) oldS.Dispose(); } catch { }
    }

    int TagW(string tag) {
        SyncFont();
        if (tag.Length <= 1) return LabelWPx;
        return Math.Max(LabelWPx, TextRenderer.MeasureText(tag, labelFont, Size.Empty, TextFormatFlags.NoPadding).Width + Sc(4));
    }

    static string BrandKey(string tag, string hint) {
        string h = (hint ?? "").ToLowerInvariant();
        if (h.IndexOf("antigravity") >= 0) return "antigravity";
        if (h.IndexOf("claude") >= 0) return "claude";
        if (h.IndexOf("codex") >= 0 || h.IndexOf("openai") >= 0) return "codex";
        if (h.IndexOf("cursor") >= 0) return "cursor";
        if (h.IndexOf("gemini") >= 0) return "gemini";
        if (h.IndexOf("hermes") >= 0) return "hermes";
        string t = (tag ?? "").Trim().ToUpperInvariant();
        if (t == "A" || t == "AG") return "antigravity";
        if (t == "CL" || t == "C") return "claude";
        if (t == "CX") return "codex";
        if (t == "CU") return "cursor";
        if (t == "GE" || t == "G") return "gemini";
        if (t == "HE" || t == "H") return "hermes";
        return null;
    }

    int TagW(string tag, string hint) {
        if (BrandKey(tag, hint) != null) return Math.Max(LabelWPx, Sc(16));
        return TagW(tag);
    }

    static Color BrandTint(string brand, Color fallback, bool rave, bool lightBg, bool reach) {
        int a = reach ? 245 : 110;
        if (!rave || lightBg) return Color.FromArgb(a, fallback.R, fallback.G, fallback.B);
        if (brand == "antigravity") return Color.FromArgb(a, 56, 189, 248);
        if (brand == "claude") return Color.FromArgb(a, 251, 146, 60);
        if (brand == "codex") return Color.FromArgb(a, 226, 248, 255);
        if (brand == "cursor") return Color.FromArgb(a, 196, 181, 253);
        if (brand == "gemini") return Color.FromArgb(a, 96, 165, 250);
        if (brand == "hermes") return Color.FromArgb(a, 250, 204, 21);
        return Color.FromArgb(a, fallback.R, fallback.G, fallback.B);
    }

    void DrawBrandGlyph(Graphics g, string brand, float cx, float cy, float r, Color col, float strokeW) {
        using (Pen p = new Pen(col, strokeW))
        using (SolidBrush br = new SolidBrush(col)) {
            p.StartCap = LineCap.Round;
            p.EndCap = LineCap.Round;
            p.LineJoin = LineJoin.Round;
            if (brand == "antigravity") {
                // Sleek orbit-chevron A + subtle orbital arc
                PointF[] v = new PointF[] {
                    new PointF(cx - r * 0.72f, cy + r * 0.78f),
                    new PointF(cx, cy - r * 0.85f),
                    new PointF(cx + r * 0.72f, cy + r * 0.78f)
                };
                g.DrawLines(p, v);
                g.DrawLine(p, cx - r * 0.36f, cy + r * 0.28f, cx + r * 0.36f, cy + r * 0.28f);
                using (Pen op = new Pen(Color.FromArgb((int)(col.A * 0.72f), col.R, col.G, col.B), Math.Max(1.0f, strokeW * 0.72f))) {
                    op.StartCap = LineCap.Round; op.EndCap = LineCap.Round;
                    g.DrawArc(op, cx - r * 1.02f, cy - r * 0.92f, r * 2.04f, r * 1.84f, 195f, 130f);
                }
            } else if (brand == "claude") {
                // Iconic 8-ray starburst + bright center dot
                for (int k = 0; k < 8; k++) {
                    double ang = k * Math.PI / 4.0;
                    float len = (k % 2 == 0) ? r * 0.95f : r * 0.76f;
                    float x1 = cx + (float)Math.Cos(ang) * (r * 0.26f);
                    float y1 = cy + (float)Math.Sin(ang) * (r * 0.26f);
                    float x2 = cx + (float)Math.Cos(ang) * len;
                    float y2 = cy + (float)Math.Sin(ang) * len;
                    g.DrawLine(p, x1, y1, x2, y2);
                }
                float cr = r * 0.26f;
                g.FillEllipse(br, cx - cr, cy - cr, cr * 2f, cr * 2f);
            } else if (brand == "codex") {
                // Crisp hexagonal blossom knot (outer hex + inner hex)
                PointF[] outer = new PointF[6];
                PointF[] inner = new PointF[6];
                for (int k = 0; k < 6; k++) {
                    double a1 = (k * 60.0 - 30.0) * Math.PI / 180.0;
                    double a2 = (k * 60.0) * Math.PI / 180.0;
                    outer[k] = new PointF(cx + (float)Math.Cos(a1) * r * 0.92f, cy + (float)Math.Sin(a1) * r * 0.92f);
                    inner[k] = new PointF(cx + (float)Math.Cos(a2) * r * 0.46f, cy + (float)Math.Sin(a2) * r * 0.46f);
                }
                g.DrawPolygon(p, outer);
                using (Pen ip = new Pen(Color.FromArgb((int)(col.A * 0.85f), col.R, col.G, col.B), Math.Max(1.0f, strokeW * 0.8f)))
                    g.DrawPolygon(ip, inner);
            } else if (brand == "cursor") {
                // 3D isometric cursor cube (outer hex + bright top facet + Y edges)
                PointF[] hex = new PointF[6];
                for (int k = 0; k < 6; k++) {
                    double ang = (k * 60.0 - 90.0) * Math.PI / 180.0;
                    hex[k] = new PointF(cx + (float)Math.Cos(ang) * r * 0.94f, cy + (float)Math.Sin(ang) * r * 0.94f);
                }
                PointF[] topFacet = new PointF[] { hex[0], hex[1], new PointF(cx, cy), hex[5] };
                using (SolidBrush tb = new SolidBrush(Color.FromArgb((int)(col.A * 0.45f), col.R, col.G, col.B)))
                    g.FillPolygon(tb, topFacet);
                g.DrawPolygon(p, hex);
                g.DrawLine(p, cx, cy, hex[1].X, hex[1].Y);
                g.DrawLine(p, cx, cy, hex[5].X, hex[5].Y);
                g.DrawLine(p, cx, cy, hex[3].X, hex[3].Y);
            } else if (brand == "gemini") {
                // 4-point diamond sparkle star
                PointF[] star = new PointF[] {
                    new PointF(cx, cy - r * 0.96f),
                    new PointF(cx + r * 0.28f, cy - r * 0.28f),
                    new PointF(cx + r * 0.96f, cy),
                    new PointF(cx + r * 0.28f, cy + r * 0.28f),
                    new PointF(cx, cy + r * 0.96f),
                    new PointF(cx - r * 0.28f, cy + r * 0.28f),
                    new PointF(cx - r * 0.96f, cy),
                    new PointF(cx - r * 0.28f, cy - r * 0.28f)
                };
                g.FillPolygon(br, star);
            } else if (brand == "hermes") {
                // Sleek winged bolt
                PointF[] bolt = new PointF[] {
                    new PointF(cx + r * 0.18f, cy - r * 0.94f),
                    new PointF(cx - r * 0.56f, cy + r * 0.08f),
                    new PointF(cx + r * 0.02f, cy + r * 0.08f),
                    new PointF(cx - r * 0.18f, cy + r * 0.94f),
                    new PointF(cx + r * 0.56f, cy - r * 0.08f),
                    new PointF(cx - r * 0.02f, cy - r * 0.08f)
                };
                g.FillPolygon(br, bolt);
            }
        }
    }

    void DrawBrandLogo(Graphics g, string brand, float cx, float cy, float sz, Color baseCol, bool rave, bool lightBg, bool reach, int shadowA) {
        float r = sz * 0.46f;
        float sw = Math.Max(1.25f, sz * 0.125f);
        Color tint = BrandTint(brand, baseCol, rave, lightBg, reach);
        if (shadowA > 0) {
            DrawBrandGlyph(g, brand, cx, cy + 1f, r, Color.FromArgb(shadowA, 0, 0, 0), sw);
        } else if (rave && reach && !lightBg) {
            DrawBrandGlyph(g, brand, cx, cy, r, Color.FromArgb(65, tint.R, tint.G, tint.B), sw * 2.1f);
        }
        DrawBrandGlyph(g, brand, cx, cy, r, tint, sw);
    }

    public AgentLightsPill(string urlList, string token, string profile, string sshHost, string openCmd) {
        this.urls = urlList.Split(new char[] { ',' }, StringSplitOptions.RemoveEmptyEntries);
        this.token = token;
        this.profile = profile;
        this.sshHost = sshHost;
        this.openCmd = openCmd;
        appDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "AgentLights");
        Directory.CreateDirectory(appDir);
        posFile = Path.Combine(appDir, "pos.txt");
        appearFile = Path.Combine(appDir, "appearance.json");
        LoadAppearance();
        CleanOldCmdFiles();

        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        Size = new Size(WidthFor(FromDotstr(dotstr)), PillH);
        Location = LoadPos();

        ContextMenu cm = new ContextMenu();
        cm.Popup += delegate { HideHud(); BuildMenu(cm); };
        ContextMenu = cm;

        uiTimer.Interval = 60;
        uiTimer.Tick += delegate { UpdateVisuals(true); };
        uiTimer.Start();

        adoptTimer.Interval = 200;
        adoptTimer.Tick += delegate { AdoptNewWindow(); };

        try { ServicePointManager.DefaultConnectionLimit = 16; } catch { }
        powerHandler = new PowerModeChangedEventHandler(OnPowerModeChanged);
        netHandler = new NetworkAddressChangedEventHandler(OnNetworkChanged);
        try { SystemEvents.PowerModeChanged += powerHandler; } catch { }
        try { NetworkChange.NetworkAddressChanged += netHandler; } catch { }

        Thread t = new Thread(PollLoop); t.IsBackground = true; t.Start();
    }

    void OnPowerModeChanged(object sender, PowerModeChangedEventArgs e) {
        if (e.Mode == PowerModes.Resume) {
            Log("system resumed - resetting server failover and re-polling");
            ResetFailoverAndWake();
        }
    }

    void OnNetworkChanged(object sender, EventArgs e) {
        ResetFailoverAndWake();
    }

    void ResetFailoverAndWake() {
        lock (urlLock) { urlCooldown.Clear(); }
        try { HttpWebRequest r = activePollReq; if (r != null) r.Abort(); } catch { }
        try { if (!stopping) pollWake.Set(); } catch { }
    }

    protected override bool ShowWithoutActivation { get { return true; } }
    protected override CreateParams CreateParams {
        get {
            CreateParams cp = base.CreateParams;
            // TOOLWINDOW | NOACTIVATE | TOPMOST | LAYERED (true per-pixel alpha)
            cp.ExStyle |= 0x00000080 | 0x08000000 | 0x00000008 | WS_EX_LAYERED;
            return cp;
        }
    }

    protected override void OnHandleCreated(EventArgs e) {
        base.OnHandleCreated(e);
        RenderLayered(Current());
    }

    protected override void OnShown(EventArgs e) {
        base.OnShown(e);
        dirty = true;
        UpdateVisuals(false);
        // if a Windows Terminal is already open and user chose transparency, apply it cleanly
        if (termOpacity < 100 && EnsureTerminal() != IntPtr.Zero) ApplyTerminalOpacity();
    }

    protected override void OnFormClosed(FormClosedEventArgs e) {
        stopping = true;
        try { if (powerHandler != null) SystemEvents.PowerModeChanged -= powerHandler; } catch { }
        try { if (netHandler != null) NetworkChange.NetworkAddressChanged -= netHandler; } catch { }
        try { HttpWebRequest r = activePollReq; if (r != null) r.Abort(); } catch { }
        try { pollWake.Set(); } catch { }
        try { if (settingsDlg != null && !settingsDlg.IsDisposed) settingsDlg.Close(); } catch { }
        try { if (hud != null && !hud.IsDisposed) { hud.HideHud(); hud.Close(); hud.Dispose(); } } catch { }
        try { uiTimer.Stop(); uiTimer.Dispose(); } catch { }
        try { adoptTimer.Stop(); adoptTimer.Dispose(); } catch { }
        try { if (glowSprite != null) { glowSprite.Dispose(); glowSprite = null; } } catch { }
        try { if (labelFont != null) labelFont.Dispose(); } catch { }
        try { if (microFont != null) microFont.Dispose(); } catch { }
        try { if (specFont != null) specFont.Dispose(); } catch { }
        base.OnFormClosed(e);
    }

    // ---------- appearance & terminal controls ----------
    static int Clamp(int v, int lo, int hi) { return v < lo ? lo : v > hi ? hi : v; }
    static double Clamp01(double v) { return v < 0.0 ? 0.0 : (v > 1.0 ? 1.0 : v); }
    static string HexColor(Color c) { return string.Format("#{0:X2}{1:X2}{2:X2}", c.R, c.G, c.B); }

    void LoadAppearance() {
        try {
            if (!File.Exists(appearFile)) return;
            string raw = File.ReadAllText(appearFile, Encoding.UTF8);
            Match mto = Regex.Match(raw, "\"termOpacity\"\\s*:\\s*(\\d+)");
            if (mto.Success) termOpacity = Clamp(int.Parse(mto.Groups[1].Value), 15, 100);
            Match mts = Regex.Match(raw, "\"termScale\"\\s*:\\s*(\\d+)");
            if (mts.Success) {
                int v = int.Parse(mts.Groups[1].Value);
                termScale = v <= 0 ? 0 : Clamp(v, 35, 100);
            }
            Match mr = Regex.Match(raw, "\"raveMode\"\\s*:\\s*(true|false)");
            if (mr.Success) raveMode = mr.Groups[1].Value == "true";
            Match mps = Regex.Match(raw, "\"pillScale\"\\s*:\\s*(\\d+)");
            if (mps.Success) pillScale = Clamp(int.Parse(mps.Groups[1].Value), 80, 175);
            Match mb = Regex.Match(raw, "\"bgAlpha\"\\s*:\\s*(\\d+)");
            if (mb.Success) bgAlpha = Clamp(int.Parse(mb.Groups[1].Value), 0, 100);
            Match mo = Regex.Match(raw, "\"opacity\"\\s*:\\s*(\\d+)");
            if (mo.Success) overallAlpha = Clamp(int.Parse(mo.Groups[1].Value), 25, 100);
            Match mt = Regex.Match(raw, "\"tint\"\\s*:\\s*\"#([0-9A-Fa-f]{6})\"");
            if (mt.Success) {
                string h = mt.Groups[1].Value;
                tintColor = Color.FromArgb(
                    int.Parse(h.Substring(0, 2), NumberStyles.HexNumber),
                    int.Parse(h.Substring(2, 2), NumberStyles.HexNumber),
                    int.Parse(h.Substring(4, 2), NumberStyles.HexNumber));
            }
            Match ms = Regex.Match(raw, "\"showBorder\"\\s*:\\s*(true|false)");
            if (ms.Success) showBorder = ms.Groups[1].Value == "true";
            Match mu = Regex.Match(raw, "\"showUsage\"\\s*:\\s*(true|false)");
            if (mu.Success) showUsage = mu.Groups[1].Value == "true";
            Match mtg = Regex.Match(raw, "\"showToggles\"\\s*:\\s*(true|false)");
            if (mtg.Success) showToggles = mtg.Groups[1].Value == "true";
            Match mzd = Regex.Match(raw, "\"zenAutoDim\"\\s*:\\s*(true|false)");
            if (mzd.Success) zenAutoDim = mzd.Groups[1].Value == "true";
        } catch { }
    }

    void SaveAppearance() {
        try {
            string json = string.Format(
                "{{\"termOpacity\":{0},\"termScale\":{1},\"raveMode\":{2},\"pillScale\":{3},\"bgAlpha\":{4},\"opacity\":{5},\"tint\":\"{6}\",\"showBorder\":{7},\"showUsage\":{8},\"showToggles\":{9},\"zenAutoDim\":{10}}}\r\n",
                termOpacity, termScale, raveMode ? "true" : "false", pillScale, bgAlpha, overallAlpha,
                HexColor(tintColor), showBorder ? "true" : "false", showUsage ? "true" : "false", showToggles ? "true" : "false",
                zenAutoDim ? "true" : "false");
            string tmp = appearFile + ".tmp";
            File.WriteAllText(tmp, json, new UTF8Encoding(false));
            if (File.Exists(appearFile)) File.Delete(appearFile);
            File.Move(tmp, appearFile);
        } catch { }
    }

    public void SetTerminalStyle(int newOpacity, int newScale, bool applySizeNow, bool save) {
        termOpacity = Clamp(newOpacity, 15, 100);
        termScale = newScale <= 0 ? 0 : Clamp(newScale, 35, 100);
        if (save) SaveAppearance();
        IntPtr h = EnsureTerminal();
        if (h != IntPtr.Zero) {
            ApplyTerminalOpacity();
            if (applySizeNow && termScale > 0) ApplyTerminalScale();
        }
        if (settingsDlg != null && !settingsDlg.IsDisposed) {
            settingsDlg.SyncFromOwner(termOpacity, termScale, raveMode, pillScale, bgAlpha, tintColor, showBorder, showUsage, showToggles);
        }
    }

    public void SetPillAppearance(bool newRave, int newPillScale, int newBgAlpha, int newOverallAlpha,
                                  Color newTint, bool newBorder, bool newShowUsage, bool newShowToggles, bool save) {
        raveMode = newRave;
        pillScale = Clamp(newPillScale, 80, 175);
        bgAlpha = Clamp(newBgAlpha, 0, 100);
        overallAlpha = Clamp(newOverallAlpha, 25, 100);
        tintColor = newTint;
        showBorder = newBorder;
        showUsage = newShowUsage;
        showToggles = newShowToggles;
        if (save) SaveAppearance();
        dirty = true;
        UpdateVisuals(false);
        if (settingsDlg != null && !settingsDlg.IsDisposed) {
            settingsDlg.SyncFromOwner(termOpacity, termScale, raveMode, pillScale, bgAlpha, tintColor, showBorder, showUsage, showToggles);
        }
    }

    public void ResetAllAppearance() {
        zenAutoDim = true;
        zenFactor = 1.0;
        SetTerminalStyle(88, 0, false, false);
        SetPillAppearance(true, 100, 80, 100, Color.FromArgb(16, 14, 24), true, true, true, true);
    }

    void OpenSettingsDialog() {
        if (settingsDlg != null && !settingsDlg.IsDisposed) {
            settingsDlg.SyncFromOwner(termOpacity, termScale, raveMode, pillScale, bgAlpha, tintColor, showBorder, showUsage, showToggles);
            Bring(settingsDlg.Handle);
            return;
        }
        IntPtr prevFg = GetForegroundWindow();
        settingsDlg = new SettingsDialog(this, termOpacity, termScale, raveMode, pillScale, bgAlpha, tintColor, showBorder, showUsage, showToggles, Presets);
        settingsDlg.FormClosed += delegate {
            settingsDlg = null;
            GiveBack(prevFg);
        };
        settingsDlg.Show();
    }

    void CleanOldCmdFiles() {
        try {
            DateTime cutoff = DateTime.UtcNow.AddDays(-1);
            foreach (string f in Directory.GetFiles(appDir, "open-*.cmd")) {
                try { if (File.GetLastWriteTimeUtc(f) < cutoff) File.Delete(f); } catch { }
            }
        } catch { }
    }

    // ---------- layout ----------
    static DotRow[] FromDotstr(string ds) {
        // "C:green,C:yellow,G:off,H:red" (older servers send only this)
        List<DotRow> l = new List<DotRow>();
        foreach (string part in ds.Split(',')) {
            string[] kv = part.Split(':');
            if (kv.Length != 2) continue;
            DotRow r = new DotRow(); r.Letter = kv[0]; r.Color = kv[1]; r.Label = kv[0];
            l.Add(r);
        }
        return l.ToArray();
    }
    static DotRow[] ParseRows(string s) {
        // one line per dot: letter TAB color TAB window(1/0) TAB id TAB label TAB text TAB tmux-target
        List<DotRow> l = new List<DotRow>();
        foreach (string line in s.Split('\n')) {
            string[] f = line.Split('\t');
            if (f.Length < 7) continue;
            DotRow r = new DotRow();
            r.Letter = f[0]; r.Color = f[1]; r.Window = f[2] != "0"; r.Id = f[3]; r.Label = f[4]; r.Text = f[5]; r.Target = f[6];
            l.Add(r);
        }
        return l.ToArray();
    }
    static string[][] ParseClosed(string s) {
        List<string[]> l = new List<string[]>();
        foreach (string line in s.Split('\n')) {
            string[] f = line.Split('\t');
            if (f.Length >= 3 && f[1].Length > 0) l.Add(f);
        }
        return l.ToArray();
    }
    static UsageRow[] ParseUsage(string s) {
        // tag TAB agent TAB name TAB five_h_pct TAB five_h_reset TAB weekly_pct TAB weekly_reset TAB credits TAB detail
        List<UsageRow> l = new List<UsageRow>();
        foreach (string line in s.Split('\n')) {
            if (line.Length == 0) continue;
            string[] f = line.Split('\t');
            if (f.Length < 9) continue;
            UsageRow u = new UsageRow();
            u.Tag = f[0]; u.Agent = f[1]; u.Name = f[2];
            int v;
            if (f[3].Length > 0 && int.TryParse(f[3], out v)) u.FivePct = Clamp(v, 0, 100);
            u.FiveReset = f[4];
            if (f[5].Length > 0 && int.TryParse(f[5], out v)) u.WeekPct = Clamp(v, 0, 100);
            u.WeekReset = f[6];
            u.Credits = f[7];
            u.Detail = f[8];
            if (u.FivePct >= 0 || u.WeekPct >= 0) l.Add(u);
        }
        return l.ToArray();
    }
    UsageRow[] CurrentUsage() {
        if (!reachable || !showUsage) return new UsageRow[0];
        UsageRow[] u = usageRows;
        return u != null ? u : new UsageRow[0];
    }
    int UsageSlotW(UsageRow u, bool showTag) {
        int n = (u.FivePct >= 0 ? 1 : 0) + (u.WeekPct >= 0 ? 1 : 0);
        if (n == 0) return 0;
        int w = n * BattW + (n - 1) * BattGapPx;
        if (showTag) w += TagW(u.Tag, u.Agent) + Sc(3);
        return w;
    }
    static ToggleRow[] ParseToggles(string s) {
        // id TAB label TAB name TAB on(1/0) TAB ready(1/0) TAB detail [TAB level TAB step TAB standard [TAB max TAB min [TAB health TAB model TAB spec]]]
        List<ToggleRow> l = new List<ToggleRow>();
        foreach (string line in s.Split('\n')) {
            if (line.Length == 0) continue;
            string[] f = line.Split('\t');
            if (f.Length < 6 || f[0].Length == 0) continue;
            ToggleRow tg = new ToggleRow();
            tg.Id = f[0]; tg.Label = f[1]; tg.Name = f[2];
            tg.On = f[3] == "1"; tg.Ready = f[4] == "1"; tg.Detail = f[5];
            int v;
            if (f.Length >= 7 && f[6].Length > 0 && int.TryParse(f[6], out v)) tg.Level = Clamp(v, 0, 100);
            if (f.Length >= 8 && f[7].Length > 0 && int.TryParse(f[7], out v)) tg.Step = Clamp(v, 0, 50);
            if (f.Length >= 9 && f[8].Length > 0 && int.TryParse(f[8], out v)) tg.Standard = Clamp(v, 0, 100);
            if (f.Length >= 10 && f[9].Length > 0 && int.TryParse(f[9], out v)) tg.Max = Clamp(v, 10, 100);
            if (f.Length >= 11 && f[10].Length > 0 && int.TryParse(f[10], out v)) tg.Min = Clamp(v, 0, tg.Max);
            if (f.Length >= 12 && f[11].Length > 0) tg.Health = f[11].Trim().ToLowerInvariant();
            else tg.Health = tg.Ready ? "ok" : (tg.On ? "down" : "ok");
            if (f.Length >= 13) tg.Model = f[12].Trim();
            if (f.Length >= 14) tg.Spec = f[13].Trim();
            l.Add(tg);
        }
        return l.ToArray();
    }
    static int ToggleAlertState(ToggleRow tg) {
        if (tg == null || !tg.On) return 0;
        string h = (tg.Health ?? "").ToLowerInvariant();
        if (h == "down") return 2;
        if (h == "partial" || h == "degraded" || h == "warming") return 1;
        return tg.Ready ? 0 : 2;
    }
    bool HasToggleAlert() {
        foreach (ToggleRow tg in CurrentToggles()) {
            if (ToggleAlertState(tg) > 0) return true;
        }
        return false;
    }
    static string ToggleChipText(ToggleRow tg) {
        if (tg.Step > 0 && tg.Level >= 0) {
            return tg.Label + " " + (tg.On ? (tg.Level + "%") : "OFF");
        }
        return tg.Label;
    }
    static string ToggleSubText(ToggleRow tg) {
        if (tg == null) return "";
        int alert = ToggleAlertState(tg);
        if (alert == 2) return "LOCAL AI DOWN";
        if (alert == 1) return "LOCAL AI PARTIAL";
        string h = (tg.Health ?? "").ToLowerInvariant();
        if (!tg.On && (h == "down" || h == "partial")) {
            return h == "down" ? "LOCAL AI DOWN" : "LOCAL AI PARTIAL";
        }
        string m = (tg.Model ?? "").Trim();
        string sp = (tg.Spec ?? "").Trim();
        if (m.Length > 0 && sp.Length > 0) {
            string both = m + " \u00B7 " + sp;
            return both.Length > 26 ? both.Substring(0, 26) : both;
        }
        if (m.Length > 0) return m.Length > 24 ? m.Substring(0, 24) : m;
        if (sp.Length > 0) return sp.Length > 24 ? sp.Substring(0, 24) : sp;
        return "";
    }
    ToggleRow[] CurrentToggles() {
        if (!reachable || !showToggles) return new ToggleRow[0];
        ToggleRow[] t = toggleRows;
        return t != null ? t : new ToggleRow[0];
    }
    int ToggleSlotW(ToggleRow tg) {
        SyncFont();
        string txt = ToggleChipText(tg);
        string sub = ToggleSubText(tg);
        int lblW = TextRenderer.MeasureText(txt, microFont, Size.Empty, TextFormatFlags.NoPadding).Width;
        if (raveMode && sub.Length > 0) {
            int subW = TextRenderer.MeasureText(sub, specFont, Size.Empty, TextFormatFlags.NoPadding).Width;
            if (subW > lblW) lblW = subW;
        } else if (!raveMode && sub.Length > 0) {
            string inline = txt + " \u00B7 " + (sub.Length > 16 ? sub.Substring(0, 16) : sub);
            lblW = TextRenderer.MeasureText(inline, microFont, Size.Empty, TextFormatFlags.NoPadding).Width;
        }
        int extra = (tg.Step > 0 && tg.Level >= 0) ? Sc(40) : Sc(34);
        return Math.Max(Sc(56), lblW + extra);
    }
    static string Offline(string ds) {
        // can't reach the agent machine: one grey ring per agent we last saw
        List<string> tags = new List<string>();
        foreach (string part in ds.Split(',')) {
            string[] kv = part.Split(':');
            if (kv.Length == 2 && (tags.Count == 0 || tags[tags.Count - 1] != kv[0] + ":off")) tags.Add(kv[0] + ":off");
        }
        return tags.Count > 0 ? string.Join(",", tags.ToArray()) : "?:off";
    }
    DotRow[] Current() {
        if (!reachable) return FromDotstr(Offline(dotstr));
        DotRow[] r = rows;
        return r != null ? r : FromDotstr(dotstr);
    }
    static List<List<DotRow>> Groups(DotRow[] all) {
        // consecutive dots with the same tag = one group (Claude's dots, then Codex's, ...)
        List<List<DotRow>> groups = new List<List<DotRow>>();
        List<DotRow> cur = null;
        foreach (DotRow r in all) {
            if (cur == null || cur[0].Letter != r.Letter) { cur = new List<DotRow>(); groups.Add(cur); }
            cur.Add(r);
        }
        return groups;
    }
    int WidthFor(DotRow[] all) {
        List<List<DotRow>> g = Groups(all);
        int dot = DotPx, gap = DotGapPx, ggap = GroupGapPx, pad = PadPx;
        int w = 2 * pad;
        for (int i = 0; i < g.Count; i++) {
            int n = g[i].Count;
            w += TagW(g[i][0].Letter, g[i][0].Text) + n * dot + (n - 1) * gap;
            if (i > 0) w += ggap;
        }
        UsageRow[] ulist = CurrentUsage();
        if (ulist.Length > 0) {
            bool multi = ulist.Length > 1;
            int uw = 0;
            for (int i = 0; i < ulist.Length; i++) {
                int sw = UsageSlotW(ulist[i], multi);
                if (sw <= 0) continue;
                if (uw > 0) uw += Sc(10);
                uw += sw;
            }
            if (uw > 0) w += Sc(14) + uw;
        }
        ToggleRow[] tlist = CurrentToggles();
        if (tlist.Length > 0) {
            int tw = 0;
            for (int i = 0; i < tlist.Length; i++) {
                if (tw > 0) tw += Sc(6);
                tw += ToggleSlotW(tlist[i]);
            }
            if (tw > 0) w += Sc(14) + tw;
        }
        return Math.Max(w, Sc(64));
    }

    // park neatly to the LEFT of Windows' Minimize / Maximize / Close buttons so it never blocks closing windows
    Point DefaultPos() {
        Rectangle wa = Screen.PrimaryScreen.WorkingArea;
        return new Point(Math.Max(wa.Left + 8, wa.Right - Width - 165), wa.Top + 4);
    }
    Point LoadPos() {
        try {
            string[] p = File.ReadAllText(posFile).Split(',');
            Point pt = new Point(int.Parse(p[0]), int.Parse(p[1]));
            foreach (Screen s in Screen.AllScreens) if (s.Bounds.Contains(pt)) return pt;
        } catch { }
        return DefaultPos();
    }
    void SavePos() { try { File.WriteAllText(posFile, Location.X + "," + Location.Y); } catch { } }

    DotHit HitAt(Point p) {
        foreach (DotHit h in hitBoxes) {
            Rectangle padded = Rectangle.Inflate(h.Rect, 3, 5);
            if (padded.Contains(p)) return h;
        }
        return null;
    }

    UsageHit UsageHitAt(Point p) {
        foreach (UsageHit h in usageHits) {
            Rectangle padded = Rectangle.Inflate(h.Rect, 3, 4);
            if (padded.Contains(p)) return h;
        }
        return null;
    }

    ToggleHit ToggleHitAt(Point p) {
        foreach (ToggleHit h in toggleHits) {
            Rectangle padded = Rectangle.Inflate(h.Rect, 2, 3);
            if (padded.Contains(p)) return h;
        }
        return null;
    }

    // ---------- polling (sticky failover + hard-bounded connect/read timeout) ----------
    List<string> OrderedUrls() {
        List<string> primary = new List<string>();
        List<string> fallback = new List<string>();
        DateTime now = DateTime.UtcNow;
        lock (urlLock) {
            string pref = stickyUrl;
            if (!string.IsNullOrEmpty(pref)) {
                DateTime until;
                if (!urlCooldown.TryGetValue(pref, out until) || now >= until) primary.Add(pref);
                else fallback.Add(pref);
            }
            foreach (string raw in urls) {
                string u = raw.Trim();
                if (u.Length == 0 || u == pref) continue;
                DateTime until;
                if (!urlCooldown.TryGetValue(u, out until) || now >= until) primary.Add(u);
                else fallback.Add(u);
            }
        }
        // Only try cooled-down URLs if every healthy URL failed (or all are in cooldown)
        primary.AddRange(fallback);
        return primary;
    }

    void MarkUrlGood(string u) {
        lock (urlLock) {
            stickyUrl = u;
            urlCooldown.Remove(u);
        }
    }

    void MarkUrlDead(string u) {
        lock (urlLock) {
            if (stickyUrl == u) stickyUrl = null;
            urlCooldown[u] = DateTime.UtcNow.AddSeconds(30);
        }
    }

    static WebResponse GetResponseBounded(HttpWebRequest req, int timeoutMs) {
        IAsyncResult ar = req.BeginGetResponse(null, null);
        using (WaitHandle wh = ar.AsyncWaitHandle) {
            if (!wh.WaitOne(timeoutMs)) {
                try { req.Abort(); } catch { }
                throw new WebException("timed out after " + timeoutMs + " ms", WebExceptionStatus.Timeout);
            }
        }
        return req.EndGetResponse(ar);
    }

    static Stream GetRequestStreamBounded(HttpWebRequest req, int timeoutMs) {
        IAsyncResult ar = req.BeginGetRequestStream(null, null);
        using (WaitHandle wh = ar.AsyncWaitHandle) {
            if (!wh.WaitOne(timeoutMs)) {
                try { req.Abort(); } catch { }
                throw new WebException("connect timed out after " + timeoutMs + " ms", WebExceptionStatus.Timeout);
            }
        }
        return req.EndGetRequestStream(ar);
    }

    string Fetch(out string err, out string from) {
        err = urls.Length == 0 ? "not set up yet. Run windows\\install.ps1 -Server ... -Token ... (the Linux installer prints the line)" : "";
        from = "";
        string authErr = null;
        foreach (string u in OrderedUrls()) {
            if (stopping) return null;
            HttpWebRequest req = null;
            try {
                req = (HttpWebRequest)WebRequest.Create(u);
                req.Timeout = 1800; req.ReadWriteTimeout = 1800; req.Proxy = null;
                try { req.ServicePoint.ConnectionLeaseTimeout = 30000; } catch { }
                req.Headers["X-Agent-Lights-Token"] = token;
                req.Headers["X-Agent-Lights-Pill"] = Version.Length > 0 ? Version : "?";   // the agent machine lists who checks in
                activePollReq = req;
                from = u;
                using (WebResponse r = GetResponseBounded(req, 1800))
                using (StreamReader sr = new StreamReader(r.GetResponseStream())) {
                    string body = sr.ReadToEnd();
                    MarkUrlGood(u);
                    return body;
                }
            } catch (WebException e) {
                HttpWebResponse hr = e.Response as HttpWebResponse;
                if (hr != null && (int)hr.StatusCode == 403) {
                    authErr = "wrong token (403). Copy it again from ~/.config/agent-lights/token";
                    err = authErr;
                } else {
                    if (!stopping && e.Status != WebExceptionStatus.RequestCanceled) MarkUrlDead(u);
                    err = e.Message;
                }
            } catch (Exception e) {
                if (!stopping) MarkUrlDead(u);
                err = e.Message;
            } finally {
                if (activePollReq == req) activePollReq = null;
            }
        }
        if (authErr != null) err = authErr;
        return null;
    }

    void PollLoop() {
        string logged = null;   // the log gets a line when this changes, not every 2 s
        string lastBody = null;
        while (!stopping) {
          try {
            string err, from;
            string body = Fetch(out err, out from);
            if (stopping) break;
            string state = body == null ? "can't reach the agent machine: " + err : "connected to " + from;
            if (state != logged) { Log(state); logged = state; }
            if (body == null) {
                string newTip = "Can't reach your agent machine: " + err;
                if (reachable || tip != newTip) {
                    reachable = false;
                    tip = newTip;
                    Interlocked.Increment(ref pollSeq);
                }
                lastBody = null;
            } else {
                bool wasReachable = reachable;
                Match d = Regex.Match(body, "\"dotstr\"\\s*:\\s*\"([^\"]*)\"");
                string newDotstr = (d.Success && d.Groups[1].Value.Length > 0) ? d.Groups[1].Value : dotstr;
                Match t = Regex.Match(body, "\"tip\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"");
                string newTip = "";
                try { newTip = t.Success ? Regex.Unescape(t.Groups[1].Value) : ""; } catch { newTip = ""; }
                Match rw = Regex.Match(body, "\"rows\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"");
                string newRowsRaw = rw.Success ? rw.Groups[1].Value : "";
                Match cl = Regex.Match(body, "\"closed\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"");
                string newClosedRaw = cl.Success ? cl.Groups[1].Value : "";
                Match ur = Regex.Match(body, "\"usage_rows\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"");
                string newUsageRaw = ur.Success ? ur.Groups[1].Value : "";
                Match tr = Regex.Match(body, "\"toggle_rows\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"");
                string newToggleRaw = tr.Success ? tr.Groups[1].Value : "";
                string sig = newDotstr + "\u001f" + newTip + "\u001f" + newRowsRaw + "\u001f" + newClosedRaw + "\u001f" + newUsageRaw + "\u001f" + newToggleRaw;
                if (!wasReachable || sig != lastBody) {
                    dotstr = newDotstr;
                    tip = newTip;
                    try { rows = rw.Success ? ParseRows(Regex.Unescape(newRowsRaw)) : null; } catch { rows = null; }
                    try { closedRows = cl.Success ? ParseClosed(Regex.Unescape(newClosedRaw)) : new string[0][]; }
                    catch { closedRows = new string[0][]; }
                    try { usageRows = ur.Success ? ParseUsage(Regex.Unescape(newUsageRaw)) : new UsageRow[0]; }
                    catch { usageRows = new UsageRow[0]; }
                    try { toggleRows = tr.Success ? ParseToggles(Regex.Unescape(newToggleRaw)) : new ToggleRow[0]; }
                    catch { toggleRows = new ToggleRow[0]; }
                    reachable = true;
                    lastBody = sig;
                    Interlocked.Increment(ref pollSeq);
                }
            }
          } catch (Exception e) { if (!stopping) Log("poll error (kept polling): " + e); }
            if (stopping) break;
            try { pollWake.WaitOne(2000); } catch { break; }
        }
    }

    // ---------- visual update & true per-pixel alpha rave rendering ----------
    bool HasActiveDoneBurst(double nowSec) {
        if (doneBurstStart.Count == 0) return false;
        List<string> expired = null;
        foreach (KeyValuePair<string, double> kv in doneBurstStart) {
            if (nowSec - kv.Value >= 1.40) {
                if (expired == null) expired = new List<string>();
                expired.Add(kv.Key);
            }
        }
        if (expired != null) {
            for (int i = 0; i < expired.Count; i++) doneBurstStart.Remove(expired[i]);
        }
        return doneBurstStart.Count > 0;
    }

    void TrackTransitions(DotRow[] cur, double nowSec) {
        if (!reachable || cur == null) {
            prevColorsReady = false;
            prevDotColors.Clear();
            doneBurstStart.Clear();
            return;
        }
        HashSet<string> alive = new HashSet<string>();
        for (int i = 0; i < cur.Length; i++) {
            string id = cur[i].Id;
            if (id.Length == 0) continue;
            alive.Add(id);
            string prev;
            if (prevColorsReady && prevDotColors.TryGetValue(id, out prev)) {
                if ((prev == "yellow" || prev == "subagent") && cur[i].Color == "green") {
                    doneBurstStart[id] = nowSec;
                }
            }
            prevDotColors[id] = cur[i].Color;
        }
        if (prevDotColors.Count > alive.Count) {
            List<string> gone = new List<string>();
            foreach (string k in prevDotColors.Keys) {
                if (!alive.Contains(k)) gone.Add(k);
            }
            for (int i = 0; i < gone.Count; i++) {
                prevDotColors.Remove(gone[i]);
                doneBurstStart.Remove(gone[i]);
            }
        }
        prevColorsReady = true;
    }

    bool HasAnimated(DotRow[] all) {
        if (!reachable) return false;
        if (HasActiveDoneBurst(animClock.Elapsed.TotalSeconds)) return true;
        foreach (DotRow r in all) {
            if (r.Color == "red") return true;
            if (raveMode && (r.Color == "yellow" || r.Color == "green" || r.Color == "subagent")) return true;
        }
        if (HasToggleAlert()) return true;
        if (holdToggleId.Length > 0 && mouseDown && !dragging) return true;
        if (raveMode) {
            foreach (UsageRow u in CurrentUsage()) {
                if ((u.FivePct >= 0 && u.FivePct <= 15) || (u.WeekPct >= 0 && u.WeekPct <= 15)) return true;
            }
        }
        return false;
    }

    // ---------- custom click-through Neon Glass Hover HUD (never steals focus from games) ----------
    class HudLine {
        public Color DotColor;
        public string Text;
        public int BarPct; // -1 = no bar, 0..100 = inline mini bar
        public HudLine(Color dotCol, string text, int barPct) {
            DotColor = dotCol; Text = text; BarPct = barPct;
        }
    }

    class NeonHudForm : Form {
        const int WS_EX_TRANSPARENT = 0x00000020;
        const int SW_HIDE = 0;
        Font titleFont = new Font("Segoe UI", 9.0f, FontStyle.Bold);
        Font badgeFont = new Font("Segoe UI", 7.2f, FontStyle.Bold);
        Font bodyFont = new Font("Segoe UI", 8.3f, FontStyle.Regular);
        Font hintFont = new Font("Segoe UI", 7.3f, FontStyle.Regular);
        bool shown = false;

        public NeonHudForm() {
            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            TopMost = true;
            StartPosition = FormStartPosition.Manual;
            Size = new Size(1, 1);
        }

        protected override bool ShowWithoutActivation { get { return true; } }
        protected override CreateParams CreateParams {
            get {
                CreateParams cp = base.CreateParams;
                // TOOLWINDOW | NOACTIVATE | TOPMOST | LAYERED | TRANSPARENT (click-through, zero focus steal)
                cp.ExStyle |= 0x00000080 | 0x08000000 | 0x00000008 | WS_EX_LAYERED | WS_EX_TRANSPARENT;
                return cp;
            }
        }

        public void HideHud() {
            if (!shown) return;
            shown = false;
            if (IsHandleCreated) ShowWindow(Handle, SW_HIDE);
        }

        public bool ShowCard(int anchorCenterX, Rectangle pillBounds, Rectangle workArea,
                             string title, string badge, Color accent, bool showHeaderDot,
                             List<HudLine> lines, string footer, bool lightBg, bool rave) {
            IntPtr h = Handle; // ensure layered window handle exists without activating
            if (h == IntPtr.Zero) return false;

            int padX = 12, padY = 9;
            int maxW = 385, minW = 195;
            int headerH = 22;
            int lineH = 18;
            int footerH = footer.Length > 0 ? 18 : 0;

            int contentW = minW;
            using (Bitmap meas = new Bitmap(1, 1))
            using (Graphics mg = Graphics.FromImage(meas)) {
                int tw = (int)Math.Ceiling(mg.MeasureString(title, titleFont).Width) + (showHeaderDot ? 18 : 0);
                if (badge.Length > 0) tw += (int)Math.Ceiling(mg.MeasureString(badge, badgeFont).Width) + 22;
                if (tw > contentW) contentW = tw;
                for (int i = 0; i < lines.Count; i++) {
                    int lw = (int)Math.Ceiling(mg.MeasureString(lines[i].Text, bodyFont).Width) +
                             (!lines[i].DotColor.IsEmpty ? 15 : 0) +
                             (lines[i].BarPct >= 0 ? 58 : 0);
                    if (lw > contentW) contentW = lw;
                }
                if (footer.Length > 0) {
                    int fw = (int)Math.Ceiling(mg.MeasureString(footer, hintFont).Width);
                    if (fw > contentW) contentW = fw;
                }
            }

            int w = Clamp(contentW + padX * 2, minW, maxW);
            int cardH = padY * 2 + headerH + (lines.Count > 0 ? 4 + lines.Count * lineH : 0) + (footerH > 0 ? 6 + footerH : 0);
            int bw = w + 6, bh = cardH + 6; // 3px outer glow margin on all sides

            int x = anchorCenterX - bw / 2;
            if (x < workArea.Left + 6) x = workArea.Left + 6;
            if (x + bw > workArea.Right - 6) x = workArea.Right - bw - 6;
            int y = pillBounds.Bottom + 5;
            if (y + bh > workArea.Bottom - 6) {
                y = pillBounds.Top - bh - 5;
                if (y < workArea.Top + 6) y = workArea.Top + 6;
            }

            using (Bitmap bmp = new Bitmap(bw, bh, PixelFormat.Format32bppPArgb)) {
                using (Graphics g = Graphics.FromImage(bmp)) {
                    g.Clear(Color.Transparent);
                    g.SmoothingMode = SmoothingMode.AntiAlias;
                    g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;

                    RectangleF card = new RectangleF(3f, 3f, w - 1f, cardH - 1f);
                    Color bgCol = lightBg ? Color.FromArgb(242, 240, 244, 252) : Color.FromArgb(238, 13, 13, 22);
                    using (SolidBrush bg = new SolidBrush(bgCol))
                        DrawRoundedRect(g, null, bg, card.X, card.Y, card.Width, card.Height, 10f);

                    // subtle top glass sheen
                    if (rave) {
                        using (LinearGradientBrush sg = new LinearGradientBrush(
                            new RectangleF(card.X, card.Y, card.Width, Math.Max(12f, card.Height * 0.32f)),
                            Color.FromArgb(lightBg ? 44 : 22, 255, 255, 255),
                            Color.FromArgb(0, 255, 255, 255), LinearGradientMode.Vertical)) {
                            DrawRoundedRect(g, null, sg, card.X + 1f, card.Y + 1f, card.Width - 2f, Math.Max(12f, card.Height * 0.30f), 9f);
                        }
                        using (Pen glowPen = new Pen(Color.FromArgb(85, accent.R, accent.G, accent.B), 3.4f))
                            DrawRoundedRect(g, glowPen, null, card.X, card.Y, card.Width, card.Height, 10f);
                    }
                    using (Pen rimPen = new Pen(Color.FromArgb(rave ? 220 : 165, accent.R, accent.G, accent.B), 1.2f))
                        DrawRoundedRect(g, rimPen, null, card.X, card.Y, card.Width, card.Height, 10f);

                    float cy = card.Y + padY;
                    float tx = card.X + padX;
                    if (showHeaderDot) {
                        if (rave) {
                            using (SolidBrush dg = new SolidBrush(Color.FromArgb(85, accent.R, accent.G, accent.B)))
                                g.FillEllipse(dg, tx - 2.5f, cy + 2.5f, 13f, 13f);
                        }
                        using (SolidBrush db = new SolidBrush(accent))
                            g.FillEllipse(db, tx, cy + 5f, 8f, 8f);
                        if (badge == "SUBAGENT")
                            using (SolidBrush sb = new SolidBrush(Color.FromArgb(255, 255, 212, 32))) g.FillEllipse(sb, tx + 2f, cy + 7f, 4f, 4f);
                        tx += 15f;
                    }

                    float badgeW = 0f;
                    if (badge.Length > 0) {
                        SizeF bs = g.MeasureString(badge, badgeFont);
                        badgeW = bs.Width + 12f;
                        float bx = card.Right - padX - badgeW;
                        float by = cy + 2f;
                        using (SolidBrush bbg = new SolidBrush(Color.FromArgb(lightBg ? 42 : 48, accent.R, accent.G, accent.B)))
                        using (Pen bpen = new Pen(Color.FromArgb(175, accent.R, accent.G, accent.B), 1f))
                            DrawRoundedRect(g, bpen, bbg, bx, by, badgeW, 15f, 7.5f);
                        using (StringFormat bsf = new StringFormat()) {
                            bsf.Alignment = StringAlignment.Center;
                            bsf.LineAlignment = StringAlignment.Center;
                            Color bTxt = lightBg ? Color.FromArgb(240, 22, 26, 36) : Color.FromArgb(250, 245, 250, 255);
                            using (SolidBrush btb = new SolidBrush(bTxt))
                                g.DrawString(badge, badgeFont, btb, new RectangleF(bx, by, badgeW, 15.5f), bsf);
                        }
                    }

                    using (StringFormat tsf = new StringFormat()) {
                        tsf.FormatFlags = StringFormatFlags.NoWrap;
                        tsf.Trimming = StringTrimming.EllipsisCharacter;
                        Color titleCol = lightBg ? Color.FromArgb(245, 18, 22, 32) : Color.FromArgb(250, 236, 248, 255);
                        float availW = Math.Max(40f, card.Right - padX - tx - (badgeW > 0 ? badgeW + 6f : 0f));
                        using (SolidBrush tb = new SolidBrush(titleCol))
                            g.DrawString(title, titleFont, tb, new RectangleF(tx, cy + 1f, availW, headerH), tsf);
                    }

                    cy += headerH;
                    if (lines.Count > 0) {
                        using (Pen sep = new Pen(Color.FromArgb(lightBg ? 38 : 42, accent.R, accent.G, accent.B), 1f))
                            g.DrawLine(sep, card.X + padX, cy, card.Right - padX, cy);
                        cy += 4f;
                        Color bodyCol = lightBg ? Color.FromArgb(225, 36, 42, 54) : Color.FromArgb(228, 204, 218, 236);
                        using (StringFormat lsf = new StringFormat()) {
                            lsf.FormatFlags = StringFormatFlags.NoWrap;
                            lsf.Trimming = StringTrimming.EllipsisCharacter;
                            for (int i = 0; i < lines.Count; i++) {
                                HudLine ln = lines[i];
                                float lx = card.X + padX;
                                if (!ln.DotColor.IsEmpty) {
                                    using (SolidBrush ldb = new SolidBrush(ln.DotColor))
                                        g.FillEllipse(ldb, lx + 1f, cy + 5f, 6.5f, 6.5f);
                                    lx += 13f;
                                }
                                float rightPad = ln.BarPct >= 0 ? 54f : 0f;
                                float lw = Math.Max(40f, card.Right - padX - lx - rightPad);
                                using (SolidBrush ltb = new SolidBrush(bodyCol))
                                    g.DrawString(ln.Text, bodyFont, ltb, new RectangleF(lx, cy + 1f, lw, lineH), lsf);
                                if (ln.BarPct >= 0) {
                                    float barW = 46f, barH = 6f;
                                    float bx = card.Right - padX - barW;
                                    float by = cy + 6f;
                                    Color barCol = ln.BarPct > 50 ? Color.FromArgb(255, 24, 255, 152)
                                        : (ln.BarPct > 20 ? Color.FromArgb(255, 255, 210, 32) : Color.FromArgb(255, 255, 42, 78));
                                    using (SolidBrush tr = new SolidBrush(Color.FromArgb(lightBg ? 45 : 90, 60, 68, 86)))
                                        DrawRoundedRect(g, null, tr, bx, by, barW, barH, 3f);
                                    float fw = Math.Max(2f, (float)(barW * Clamp(ln.BarPct, 0, 100) / 100.0));
                                    using (SolidBrush fb = new SolidBrush(barCol))
                                        DrawRoundedRect(g, null, fb, bx, by, fw, barH, 3f);
                                }
                                cy += lineH;
                            }
                        }
                    }

                    if (footer.Length > 0) {
                        cy += 4f;
                        Color hintCol = lightBg ? Color.FromArgb(165, 64, 74, 92) : Color.FromArgb(168, 128, 178, 206);
                        using (StringFormat fsf = new StringFormat()) {
                            fsf.FormatFlags = StringFormatFlags.NoWrap;
                            fsf.Trimming = StringTrimming.EllipsisCharacter;
                            using (SolidBrush fbr = new SolidBrush(hintCol))
                                g.DrawString(footer, hintFont, fbr, new RectangleF(card.X + padX, cy + 1f, card.Width - padX * 2f, footerH), fsf);
                        }
                    }
                }

                // blit layered HUD bitmap at (x, y) without activating
                IntPtr screenDc = GetDC(IntPtr.Zero);
                IntPtr memDc = CreateCompatibleDC(screenDc);
                IntPtr hBitmap = IntPtr.Zero;
                IntPtr oldBitmap = IntPtr.Zero;
                try {
                    hBitmap = bmp.GetHbitmap(Color.FromArgb(0));
                    oldBitmap = SelectObject(memDc, hBitmap);
                    SIZE size = new SIZE(bmp.Width, bmp.Height);
                    POINT pointSource = new POINT(0, 0);
                    POINT topPos = new POINT(x, y);
                    BLENDFUNCTION blend = new BLENDFUNCTION();
                    blend.BlendOp = 0;
                    blend.BlendFlags = 0;
                    blend.SourceConstantAlpha = 255;
                    blend.AlphaFormat = 1;
                    // blit layered alpha bitmap first so DWM never flashes an empty 1x1 frame at (0,0)
                    UpdateLayeredWindow(h, screenDc, ref topPos, ref size, memDc, ref pointSource, 0, ref blend, ULW_ALPHA);
                    SetWindowPos(h, HWND_TOPMOST, x, y, bw, bh, SWP_NOACTIVATE | SWP_SHOWWINDOW);
                    shown = true;
                    return true;
                } finally {
                    if (hBitmap != IntPtr.Zero) {
                        SelectObject(memDc, oldBitmap);
                        DeleteObject(hBitmap);
                    }
                    DeleteDC(memDc);
                    ReleaseDC(IntPtr.Zero, screenDc);
                }
            }
        }

        protected override void Dispose(bool disposing) {
            if (disposing) {
                try { titleFont.Dispose(); } catch { }
                try { badgeFont.Dispose(); } catch { }
                try { bodyFont.Dispose(); } catch { }
                try { hintFont.Dispose(); } catch { }
            }
            base.Dispose(disposing);
        }
    }

    static Color StateAccentColor(string col) {
        if (col == "red") return Color.FromArgb(255, 255, 36, 72);
        if (col == "yellow") return Color.FromArgb(255, 255, 206, 28);
        if (col == "green") return Color.FromArgb(255, 28, 255, 168);
        if (col == "subagent") return Color.FromArgb(255, 28, 255, 168);
        return Color.FromArgb(255, 0, 224, 255);
    }

    static string StateBadgeText(string col) {
        if (col == "red") return "NEEDS YOU";
        if (col == "yellow") return "WORKING";
        if (col == "green") return "DONE";
        if (col == "subagent") return "SUBAGENT";
        return "IDLE";
    }

    void HideHud() {
        lastHudKey = "";
        if (hud != null && !hud.IsDisposed) hud.HideHud();
    }

    void UpdateHud(DotRow[] cur) {
        if (!IsHandleCreated) return;
        try {
            if (hud == null || hud.IsDisposed) hud = new NeonHudForm();

            double lum = (0.299 * tintColor.R + 0.587 * tintColor.G + 0.114 * tintColor.B) / 255.0;
            bool lightBg = (bgAlpha >= 45 && lum > 0.62);
            Rectangle pillBounds = Bounds;
            Rectangle workArea = Screen.FromControl(this).WorkingArea;
            int anchorX = pillBounds.Left + pillBounds.Width / 2;

            string title = "Agent Lights";
            string badge = reachable ? "LIVE" : "OFFLINE";
            Color accent = reachable ? Color.FromArgb(255, 0, 224, 255) : Color.FromArgb(255, 255, 45, 75);
            bool showDot = !reachable;
            List<HudLine> lines = new List<HudLine>();
            string footer = "";

            if (!reachable) {
                title = "Agent machine offline";
                string safeTip = (tip ?? "connecting...").Replace("\r", "");
                lines.Add(new HudLine(Color.Empty, safeTip.Split('\n')[0], -1));
                footer = "Retrying every 2s  |  Right-click: menu";
            } else if (hoverToggleId.Length > 0) {
                foreach (ToggleRow tg in CurrentToggles()) {
                    if (tg.Id == hoverToggleId) {
                        for (int ti = 0; ti < toggleHits.Count; ti++) {
                            if (toggleHits[ti].Row.Id == tg.Id) {
                                anchorX = pillBounds.Left + toggleHits[ti].Rect.Left + toggleHits[ti].Rect.Width / 2;
                                break;
                            }
                        }
                        title = tg.Name ?? "";
                        bool hasLvl = (tg.Step > 0 && tg.Level >= 0);
                        int alertSt = ToggleAlertState(tg);
                        badge = alertSt == 2 ? "AI DOWN"
                            : (alertSt == 1 ? "PARTIAL"
                            : (hasLvl ? (tg.On ? (tg.Level + "%") : "OFF") : (tg.On ? "ON" : "OFF")));
                        accent = alertSt > 0 ? Color.FromArgb(255, 255, 36, 68) : ToggleAccentColor(tg, lightBg);
                        showDot = true;
                        if (alertSt > 0) {
                            string alertMsg = alertSt == 2
                                ? "ALERT: Local AI is DOWN \u2014 requests cannot offload"
                                : "ALERT: Local AI is PARTIAL / DEGRADED";
                            lines.Add(new HudLine(Color.FromArgb(255, 255, 42, 72), alertMsg, -1));
                        }
                        if ((tg.Model ?? "").Length > 0 || (tg.Spec ?? "").Length > 0) {
                            string ms = (tg.Model ?? "").Trim();
                            if ((tg.Spec ?? "").Trim().Length > 0) {
                                ms = ms.Length > 0 ? (ms + "  \u00B7  " + tg.Spec.Trim()) : tg.Spec.Trim();
                            }
                            lines.Add(new HudLine(Color.Empty, "Local AI: " + ms, -1));
                        }
                        if (hasLvl) {
                            string lvlNote = tg.On
                                ? ("Offload level: " + tg.Level + "%" + (tg.Standard >= 0 ? ("  (standard: " + tg.Standard + "%)") : ""))
                                : ("Offload level: OFF" + (tg.Standard >= 0 ? ("  (standard: " + tg.Standard + "%)") : ""));
                            lines.Add(new HudLine(Color.Empty, lvlNote, tg.On ? tg.Level : -1));
                        }
                        string det = tg.Detail ?? "";
                        if (det.Length > 0) lines.Add(new HudLine(Color.Empty, det, -1));
                        footer = hasLvl
                            ? ("Hold 0.8s: on/off  |  Wheel: +/-" + tg.Step + "%  |  Right-click: presets")
                            : ("Hold 0.8s: turn " + (tg.On ? "OFF" : "ON") + "  |  Right-click: menu");
                        break;
                    }
                }
            } else if (hoverUsageAgent.Length > 0) {
                foreach (UsageRow u in CurrentUsage()) {
                    if (u.Agent == hoverUsageAgent) {
                        for (int ui = 0; ui < usageHits.Count; ui++) {
                            if (usageHits[ui].Row.Agent == u.Agent) {
                                anchorX = pillBounds.Left + usageHits[ui].Rect.Left + usageHits[ui].Rect.Width / 2;
                                break;
                            }
                        }
                        title = (u.Name ?? "") + " Usage";
                        int minPct = (u.FivePct >= 0 && u.WeekPct >= 0) ? Math.Min(u.FivePct, u.WeekPct)
                            : (u.FivePct >= 0 ? u.FivePct : u.WeekPct);
                        badge = minPct >= 0 ? (minPct + "%") : "";
                        accent = minPct <= 20 ? Color.FromArgb(255, 255, 42, 78)
                            : (minPct <= 50 ? Color.FromArgb(255, 255, 206, 28) : Color.FromArgb(255, 28, 255, 168));
                        showDot = true;
                        if (u.FivePct >= 0) {
                            string fr = u.FiveReset ?? "";
                            lines.Add(new HudLine(Color.Empty, "5-hour: " + u.FivePct + "%" + (fr.Length > 0 ? "  (resets " + fr + ")" : ""), u.FivePct));
                        }
                        if (u.WeekPct >= 0) {
                            string wr = u.WeekReset ?? "";
                            lines.Add(new HudLine(Color.Empty, "Weekly: " + u.WeekPct + "%" + (wr.Length > 0 ? "  (resets " + wr + ")" : ""), u.WeekPct));
                        }
                        string ud = u.Detail ?? "";
                        if (ud.Length > 0) lines.Add(new HudLine(Color.Empty, ud, -1));
                        footer = "Right-click: hide/show battery gauges";
                        break;
                    }
                }
            } else if (hoverIdx >= 0 && hoverIdx < hitBoxes.Count && hitBoxes[hoverIdx].Row.Id.Length > 0) {
                DotHit dh = hitBoxes[hoverIdx];
                DotRow r = dh.Row;
                string rText = r.Text ?? "";
                anchorX = pillBounds.Left + dh.Rect.Left + dh.Rect.Width / 2;
                title = (r.Label ?? "") + "  " + Short(rText);
                badge = StateBadgeText(r.Color);
                accent = StateAccentColor(r.Color);
                showDot = true;
                string detail = rText;
                int sep = detail.IndexOf(" - ");
                if (sep >= 0 && sep + 3 < detail.Length) detail = detail.Substring(sep + 3);
                lines.Add(new HudLine(Color.Empty, detail, -1));
                if (!r.Window) lines.Add(new HudLine(accent, "Detached tmux session (no open window)", -1));
                footer = "Shift+Click: open  |  Mid-Click: close  |  Right-click: menu";
            } else {
                // Pill overview card
                int worstAlert = 0;
                foreach (ToggleRow tg in CurrentToggles()) {
                    int ast = ToggleAlertState(tg);
                    if (ast > 0) {
                        if (ast > worstAlert) worstAlert = ast;
                        string al = (tg.Name ?? tg.Label ?? "Local AI") + ": " + (ast == 2 ? "LOCAL AI DOWN" : "LOCAL AI PARTIAL");
                        lines.Add(new HudLine(Color.FromArgb(255, 255, 42, 72), al, -1));
                    }
                }
                int liveCount = 0;
                int shownSessions = 0;
                if (cur != null) {
                    for (int i = 0; i < cur.Length; i++) {
                        if (cur[i].Id.Length == 0) continue;
                        liveCount++;
                        if (shownSessions < 8) {
                            lines.Add(new HudLine(StateAccentColor(cur[i].Color), (cur[i].Label ?? "") + "  " + (cur[i].Text ?? ""), -1));
                            shownSessions++;
                        }
                    }
                }
                if (liveCount > shownSessions) lines.Add(new HudLine(Color.Empty, "+" + (liveCount - shownSessions) + " more sessions...", -1));
                if (lines.Count == 0) lines.Add(new HudLine(Color.Empty, "No active agent sessions", -1));
                if (worstAlert > 0) {
                    badge = worstAlert == 2 ? "AI DOWN" : "AI PARTIAL";
                    accent = Color.FromArgb(255, 255, 36, 68);
                    showDot = true;
                } else {
                    badge = liveCount + (liveCount == 1 ? " AGENT" : " AGENTS");
                }
                footer = "Click: terminal  |  Ctrl/Shift+Wheel: opacity/scale  |  Right-click: menu";
            }

            StringBuilder kb = new StringBuilder();
            kb.Append(anchorX).Append('|').Append(pillBounds.Top).Append('|').Append(pillBounds.Bottom)
              .Append('|').Append(raveMode ? '1' : '0').Append('|').Append(lightBg ? '1' : '0')
              .Append('|').Append(title).Append('|').Append(badge).Append('|').Append(footer);
            for (int i = 0; i < lines.Count; i++) {
                kb.Append('\n').Append(lines[i].Text).Append('#').Append(lines[i].BarPct).Append('#').Append(lines[i].DotColor.ToArgb());
            }
            string hudKey = kb.ToString();
            if (hudKey == lastHudKey) return;
            if (hud.ShowCard(anchorX, pillBounds, workArea, title, badge, accent, showDot, lines, footer, lightBg, raveMode)) {
                lastHudKey = hudKey;
            }
        } catch (Exception ex) {
            Log("hud error: " + ex.Message);
            HideHud();
        }
    }

    void UpdateVisuals(bool fromTimer) {
        if (IsDisposed || !IsHandleCreated) return;
        // Fallback cursor-bounds guard so hover HUD can never stay stuck if WinForms drops OnMouseLeave
        if (mouseInside && !dragging && !Bounds.Contains(Cursor.Position)) {
            mouseInside = false;
            hoverIdx = -1;
            hoverUsageAgent = "";
            hoverToggleId = "";
            dirty = true;
            HideHud();
        }
        DotRow[] cur = Current();
        double nowSec = animClock.Elapsed.TotalSeconds;
        // Click-and-hold toggle guard: fire only after continuous 0.75s hold inside the chip
        if (holdToggleId.Length > 0) {
            bool btnDown = (Control.MouseButtons & MouseButtons.Left) != 0;
            if (!mouseDown || dragging || !btnDown || !reachable) {
                holdToggleId = ""; holdToggleRow = null; dirty = true;
            } else if ((nowSec - holdStartSec) >= ToggleHoldSec) {
                ToggleRow fireRow = holdToggleRow;
                holdToggleId = ""; holdToggleRow = null; holdFired = true; dirty = true;
                if (fireRow != null) TriggerToggle(fireRow, "toggle");
            }
        }
        int seq = Interlocked.CompareExchange(ref pollSeq, 0, 0);
        bool dataChanged = (seq != renderedSeq);
        if (dataChanged || !prevColorsReady) TrackTransitions(cur, nowSec);

        // Zen auto-dim: softly fade to 58% when all agents are calm & unhovered; snap 100% on red, done burst, or hover
        bool hasBurst = HasActiveDoneBurst(nowSec);
        bool hasRedNow = false;
        bool hasLowBatt = false;
        if (reachable && cur != null) {
            for (int ri = 0; ri < cur.Length; ri++) {
                if (cur[ri].Color == "red" && !IsClosing(cur[ri].Id)) { hasRedNow = true; break; }
            }
            if (!hasRedNow && HasToggleAlert()) hasRedNow = true;
            foreach (UsageRow u in CurrentUsage()) {
                if ((u.FivePct >= 0 && u.FivePct <= 15) || (u.WeekPct >= 0 && u.WeekPct <= 15)) { hasLowBatt = true; break; }
            }
        }
        bool zenAwake = !zenAutoDim || !reachable || mouseInside || dragging || hasRedNow || hasBurst || hasLowBatt;
        double zenTarget = zenAwake ? 1.0 : 0.58;
        bool zenMoving = false;
        if (Math.Abs(zenFactor - zenTarget) > 0.005) {
            if (zenTarget > zenFactor) zenFactor = Math.Min(zenTarget, zenFactor + 0.28);
            else zenFactor = Math.Max(zenTarget, zenFactor - 0.045);
            zenMoving = true;
        } else {
            zenFactor = zenTarget;
        }

        bool animating = (fromTimer && HasAnimated(cur)) || zenMoving;
        if (animating) animTick = (animTick + 1) % 3600;
        // adaptive frame rate: fast for flashing red / orbiting yellow / done burst / zen fade, calm for green-only aurora, slow when static
        int wantMs = 200;
        if (zenMoving || hasBurst || holdToggleId.Length > 0) {
            wantMs = 50;
        } else if (reachable) {
            bool hasFast = hasRedNow, hasCalm = false;
            if (!hasFast && cur != null) {
                for (int ai = 0; ai < cur.Length; ai++) {
                    string col = cur[ai].Color;
                    if (col == "red" || (raveMode && (col == "yellow" || col == "subagent"))) { hasFast = true; break; }
                    if (raveMode && col == "green") hasCalm = true;
                }
            }
            if (!hasFast && !hasCalm && raveMode && hasLowBatt) hasCalm = true;
            wantMs = hasFast ? 65 : (hasCalm ? 110 : 200);
        }
        if (uiTimer.Interval != wantMs) uiTimer.Interval = wantMs;

        int w = WidthFor(cur);
        int h = PillH;
        bool sizeChanged = (w != Width || h != Height);
        if (sizeChanged) {
            // grow toward the screen's middle so a pill parked on the right stays on screen
            Rectangle sb = Screen.FromControl(this).Bounds;
            int x = Left + Width / 2 > sb.Left + sb.Width / 2 ? Right - w : Left;
            if (x < sb.Left) x = sb.Left;
            if (x + w > sb.Right) x = sb.Right - w;
            int y = Top;
            if (y + h > sb.Bottom) y = sb.Bottom - h;
            SetBounds(x, y, w, h);
        }
        if (dataChanged || sizeChanged || dirty || animating) {
            renderedSeq = seq;
            dirty = false;
            RenderLayered(cur);
        }
        if (mouseInside && !dragging) {
            UpdateHud(cur);
        } else {
            HideHud();
        }
    }

    bool IsClosing(string id) {
        if (id.Length == 0) return false;
        lock (closeLock) return closingIds.Contains(id);
    }

    bool IsToggling(string id) {
        if (id.Length == 0) return false;
        lock (toggleLock) return togglingIds.Contains(id);
    }

    Color ToggleAccentColor(ToggleRow tg, bool lightBg) {
        if (!tg.On) return lightBg ? Color.FromArgb(255, 120, 126, 138) : Color.FromArgb(255, 118, 122, 138);
        if (ToggleAlertState(tg) > 0) return Color.FromArgb(255, 255, 34, 66);
        if (!raveMode) return Color.FromArgb(255, 60, 220, 95);
        if (tg.Step > 0 && tg.Level >= 0) {
            int top = Math.Max(10, tg.Max);
            if (tg.Level >= top) return Color.FromArgb(255, 192, 92, 255);  // Max Saver: blazing neon violet
            if (tg.Level >= 70) return Color.FromArgb(255, 24, 255, 198);   // Saver / Heavy Saver: electric mint-cyan
            if (tg.Level >= 50) return Color.FromArgb(255, 0, 238, 255);    // Balanced / Standard: signature neon cyan
            return Color.FromArgb(255, 76, 192, 255);                       // Minimal / Light: cool sky blue
        }
        return Color.FromArgb(255, 0, 238, 255);
    }

    void DrawToggleChip(Graphics g, int x, int h, int w, ToggleRow tg, bool lightBg, bool hovered, double redFlash) {
        bool busy = IsToggling(tg.Id);
        int alertSt = ToggleAlertState(tg);
        int chipH = Math.Max(Sc(18), h - Sc(raveMode ? 8 : 10));
        int chipY = (h - chipH) / 2;
        float radius = chipH / 2f;

        Color accent = alertSt > 0
            ? LerpColor(Color.FromArgb(140, 16, 32), Color.FromArgb(255, 32, 64), redFlash, 255)
            : ToggleAccentColor(tg, lightBg);

        int a = busy ? 110 : 255;
        Color chipFill;
        Color chipBorder;
        if (alertSt > 0) {
            int fillAlpha = busy ? 45 : Clamp((int)(46 + 112 * redFlash), 0, 220);
            int brdAlpha = busy ? 120 : Clamp((int)(135 + 120 * redFlash), 0, 255);
            chipFill = Color.FromArgb(fillAlpha, 255, 22, 54);
            chipBorder = hovered
                ? (lightBg ? Color.FromArgb(220, 24, 28, 36) : Color.FromArgb(245, 255, 255, 255))
                : Color.FromArgb(brdAlpha, 255, (int)(36 + 56 * redFlash), (int)(58 + 52 * redFlash));
        } else {
            chipFill = tg.On
                ? (lightBg ? Color.FromArgb(busy ? 45 : 75, accent.R, accent.G, accent.B)
                           : Color.FromArgb(busy ? 32 : 52, accent.R, accent.G, accent.B))
                : (lightBg ? Color.FromArgb(40, 24, 28, 36) : Color.FromArgb(115, 10, 10, 16));
            chipBorder = hovered
                ? (lightBg ? Color.FromArgb(220, 24, 28, 36) : Color.FromArgb(240, 255, 255, 255))
                : tg.On
                    ? Color.FromArgb(busy ? 110 : 210, accent.R, accent.G, accent.B)
                    : (lightBg ? Color.FromArgb(120, 90, 96, 110) : Color.FromArgb(115, 108, 112, 132));
        }

        if (raveMode && alertSt > 0 && !busy) {
            using (Pen glowPen = new Pen(Color.FromArgb(Clamp((int)(25 + 125 * redFlash), 0, 200), 255, 18, 52), 3.0f)) {
                DrawRoundedRect(g, glowPen, null, x, chipY, w, chipH, radius);
            }
        }
        using (SolidBrush fb = new SolidBrush(chipFill))
        using (Pen bp = new Pen(chipBorder, hovered ? 1.4f : (alertSt > 0 ? 1.5f : 1.1f))) {
            DrawRoundedRect(g, bp, fb, x, chipY, w, chipH, radius);
        }

        // Click-and-hold charge bar sweep inside chip
        if (holdToggleId == tg.Id && mouseDown && !dragging) {
            float holdProg = (float)Clamp01((animClock.Elapsed.TotalSeconds - holdStartSec) / ToggleHoldSec);
            if (holdProg > 0.01f) {
                Color sweepCol = tg.On
                    ? Color.FromArgb(145, 255, 62, 92)
                    : Color.FromArgb(145, 28, 240, 185);
                using (GraphicsPath cgp = Pill(new Rectangle(x, chipY, w, chipH))) {
                    GraphicsState hgs = g.Save();
                    g.SetClip(cgp);
                    using (SolidBrush hsb = new SolidBrush(sweepCol)) {
                        g.FillRectangle(hsb, x, chipY, w * holdProg, chipH);
                    }
                    g.Restore(hgs);
                    using (Pen hbp = new Pen(Color.FromArgb(235, 255, 255, 255), 1.4f)) {
                        g.DrawPath(hbp, cgp);
                    }
                }
            }
        }

        bool hasLevel = (tg.Step > 0 && tg.Level >= 0);
        int padL = Sc(6);
        int ctrlW = hasLevel ? Sc(20) : Sc(16);
        int ctrlX = x + w - ctrlW - Sc(6);
        int textW = Math.Max(8, ctrlX - x - padL);
        string mainTxt = ToggleChipText(tg);
        string subTxt = ToggleSubText(tg);

        Color lblCol;
        if (alertSt > 0) {
            lblCol = LerpColor(Color.FromArgb(255, 210, 215), Color.FromArgb(255, 255, 255), redFlash, a);
        } else {
            lblCol = tg.On
                ? (lightBg ? Color.FromArgb(a, 16, 24, 34) : Color.FromArgb(a, 232, 252, 255))
                : (lightBg ? Color.FromArgb(a, 78, 84, 96) : Color.FromArgb(a, 152, 156, 172));
        }
        using (StringFormat sf = new StringFormat()) {
            sf.Alignment = StringAlignment.Near;
            sf.LineAlignment = StringAlignment.Center;
            sf.FormatFlags = StringFormatFlags.NoWrap;
            sf.Trimming = StringTrimming.EllipsisCharacter;
            if (raveMode && subTxt.Length > 0) {
                float topH = chipH * 0.54f;
                float botH = chipH - topH;
                using (SolidBrush lb = new SolidBrush(lblCol)) {
                    g.DrawString(mainTxt, microFont, lb, new RectangleF(x + padL - 1f, chipY + 0.5f, textW, topH), sf);
                }
                Color subCol;
                if (alertSt > 0) {
                    subCol = LerpColor(Color.FromArgb(255, 130, 145), Color.FromArgb(255, 235, 238), redFlash, a);
                } else if (!tg.On && ((tg.Health ?? "") == "down" || (tg.Health ?? "") == "partial")) {
                    subCol = Color.FromArgb(a, 255, 118, 136);
                } else {
                    subCol = tg.On
                        ? (lightBg ? Color.FromArgb(a, 40, 72, 92) : Color.FromArgb(a, 154, 224, 245))
                        : (lightBg ? Color.FromArgb(a, 98, 104, 116) : Color.FromArgb(a, 128, 134, 150));
                }
                using (SolidBrush sb = new SolidBrush(subCol)) {
                    g.DrawString(subTxt, specFont, sb, new RectangleF(x + padL - 1f, chipY + topH - 1.0f, textW, botH + 1.0f), sf);
                }
            } else {
                string drawTxt = (!raveMode && subTxt.Length > 0)
                    ? (mainTxt + " \u00B7 " + (subTxt.Length > 16 ? subTxt.Substring(0, 16) : subTxt))
                    : mainTxt;
                using (SolidBrush lb = new SolidBrush(lblCol)) {
                    g.DrawString(drawTxt, microFont, lb, new RectangleF(x + padL - 1f, chipY, textW, chipH + 0.5f), sf);
                }
            }
        }

        if (hasLevel) {
            // Sleek rising 5-bar neon equalizer (supports half-lit bars for 10% steps without overflowing)
            int segs = Clamp((int)Math.Round(100.0 / Math.Max(20, tg.Step)), 2, 5);
            float units = tg.On ? Math.Max(0f, Math.Min((float)segs, (float)(tg.Level / (100.0 / segs)))) : 0f;
            float segGap = Math.Max(1.2f, Sc(1) * 1.3f);
            float segW = Math.Max(2f, (ctrlW - segGap * (segs - 1)) / segs);
            float maxBarH = Math.Max(6f, chipH - Sc(7));
            float baseY = chipY + (chipH + maxBarH) / 2f;
            if (raveMode && tg.On && units > 0.05f && !busy) {
                DrawNeonGlow(g, ctrlX + ctrlW * 0.5f - maxBarH * 0.5f, chipY + (chipH - maxBarH) / 2f, maxBarH, Sc(4), accent, 120);
            }
            Color dimCol = lightBg ? Color.FromArgb(75, 95, 102, 118) : Color.FromArgb(115, 58, 62, 82);
            for (int si = 0; si < segs; si++) {
                float frac = 0.42f + 0.58f * ((si + 1f) / segs);
                float sh = Math.Max(3f, maxBarH * frac);
                float sx = ctrlX + si * (segW + segGap);
                float sy = baseY - sh;
                float barFill = Math.Max(0f, Math.Min(1f, units - si));
                if (barFill >= 0.99f) {
                    using (SolidBrush sb = new SolidBrush(Color.FromArgb(a, accent.R, accent.G, accent.B))) {
                        DrawRoundedRect(g, null, sb, sx, sy, segW, sh, Math.Max(0.8f, segW * 0.4f));
                    }
                } else {
                    using (SolidBrush db = new SolidBrush(dimCol)) {
                        DrawRoundedRect(g, null, db, sx, sy, segW, sh, Math.Max(0.8f, segW * 0.4f));
                    }
                    if (barFill > 0.05f) {
                        float fh = Math.Max(2.5f, sh * barFill);
                        float fy = baseY - fh;
                        using (SolidBrush sb = new SolidBrush(Color.FromArgb(a, accent.R, accent.G, accent.B))) {
                            DrawRoundedRect(g, null, sb, sx, fy, segW, fh, Math.Max(0.8f, segW * 0.4f));
                        }
                    }
                }
            }
            return;
        }

        // Binary toggle: mini horizontal switch track + sliding knob
        int swW = ctrlW;
        int swH = Sc(9);
        int swX = ctrlX;
        int swY = chipY + (chipH - swH) / 2;
        Color trackFill = tg.On
            ? Color.FromArgb(busy ? 75 : 155, accent.R, accent.G, accent.B)
            : (lightBg ? Color.FromArgb(80, 95, 102, 118) : Color.FromArgb(150, 38, 40, 52));
        using (SolidBrush trb = new SolidBrush(trackFill)) {
            DrawRoundedRect(g, null, trb, swX, swY, swW, swH, swH / 2f);
        }

        int knobD = Math.Max(5, swH - 2);
        int knobX = tg.On ? (swX + swW - knobD - 1) : (swX + 1);
        int knobY = swY + (swH - knobD) / 2;
        if (raveMode && tg.On && !busy) {
            DrawNeonGlow(g, knobX, knobY, knobD, Sc(4), accent, 150);
        }
        Color knobCol = tg.On
            ? Color.FromArgb(a, 246, 255, 255)
            : (lightBg ? Color.FromArgb(a, 215, 220, 230) : Color.FromArgb(a, 158, 162, 178));
        using (SolidBrush kb = new SolidBrush(knobCol)) {
            g.FillEllipse(kb, knobX, knobY, knobD, knobD);
        }
    }

    static Color LerpColor(Color a, Color b, double t, int alpha) {
        int r = Clamp((int)Math.Round(a.R + (b.R - a.R) * t), 0, 255);
        int g = Clamp((int)Math.Round(a.G + (b.G - a.G) * t), 0, 255);
        int bl = Clamp((int)Math.Round(a.B + (b.B - a.B) * t), 0, 255);
        return Color.FromArgb(Clamp(alpha, 0, 255), r, g, bl);
    }

    Bitmap EnsureGlowSprite() {
        if (glowSprite != null) return glowSprite;
        const int sz = 64;
        Bitmap bmp = new Bitmap(sz, sz, PixelFormat.Format32bppArgb);
        using (Graphics gg = Graphics.FromImage(bmp)) {
            gg.Clear(Color.Transparent);
            gg.SmoothingMode = SmoothingMode.AntiAlias;
            using (GraphicsPath gp = new GraphicsPath()) {
                gp.AddEllipse(1f, 1f, sz - 2f, sz - 2f);
                using (PathGradientBrush pgb = new PathGradientBrush(gp)) {
                    ColorBlend cb = new ColorBlend(3);
                    cb.Positions = new float[] { 0f, 0.52f, 1f };
                    cb.Colors = new Color[] {
                        Color.FromArgb(0, 255, 255, 255),
                        Color.FromArgb(133, 255, 255, 255),
                        Color.FromArgb(255, 255, 255, 255)
                    };
                    pgb.InterpolationColors = cb;
                    gg.FillPath(pgb, gp);
                }
            }
        }
        glowSprite = bmp;
        return glowSprite;
    }

    void DrawNeonGlow(Graphics g, float x, float y, float d, float pad, Color glowColor, int centerAlpha) {
        if (centerAlpha <= 0) return;
        Bitmap sp = EnsureGlowSprite();
        float rx = x - pad;
        float ry = y - pad;
        float rd = d + pad * 2f;
        if (rd <= 1f) return;
        ColorMatrix cm = new ColorMatrix(new float[][] {
            new float[] { glowColor.R / 255f, 0f, 0f, 0f, 0f },
            new float[] { 0f, glowColor.G / 255f, 0f, 0f, 0f },
            new float[] { 0f, 0f, glowColor.B / 255f, 0f, 0f },
            new float[] { 0f, 0f, 0f, Clamp(centerAlpha, 0, 255) / 255f, 0f },
            new float[] { 0f, 0f, 0f, 0f, 1f }
        });
        using (ImageAttributes ia = new ImageAttributes()) {
            ia.SetColorMatrix(cm, ColorMatrixFlag.Default, ColorAdjustType.Bitmap);
            InterpolationMode prevMode = g.InterpolationMode;
            g.InterpolationMode = InterpolationMode.HighQualityBilinear;
            g.DrawImage(sp,
                new PointF[] { new PointF(rx, ry), new PointF(rx + rd, ry), new PointF(rx, ry + rd) },
                new RectangleF(0f, 0f, sp.Width, sp.Height),
                GraphicsUnit.Pixel, ia);
            g.InterpolationMode = prevMode;
        }
    }

    void DrawNeonBloom(Graphics g, float x, float y, float d, float outerPad, Color outerCol, int outerA, float innerPad, Color innerCol, int innerA) {
        if (outerA > 0) DrawNeonGlow(g, x, y, d, outerPad, outerCol, outerA);
        if (innerA > 0) DrawNeonGlow(g, x, y, d, innerPad, innerCol, innerA);
    }

    static void DrawRoundedRect(Graphics g, Pen pen, Brush brush, float x, float y, float w, float h, float r) {
        float d = Math.Min(r * 2f, Math.Min(w, h));
        using (GraphicsPath gp = new GraphicsPath()) {
            if (d <= 0.5f) {
                gp.AddRectangle(new RectangleF(x, y, w, h));
            } else {
                gp.AddArc(x, y, d, d, 180, 90);
                gp.AddArc(x + w - d, y, d, d, 270, 90);
                gp.AddArc(x + w - d, y + h - d, d, d, 0, 90);
                gp.AddArc(x, y + h - d, d, d, 90, 90);
                gp.CloseFigure();
            }
            if (brush != null) g.FillPath(brush, gp);
            if (pen != null) g.DrawPath(pen, gp);
        }
    }

    void DrawBatteryGauge(Graphics g, int x, int h, string prefix, int pct, bool lightBg, int shadowA, double redWave) {
        int bw = BattW;
        int bh = BattH;
        int nubW = Math.Max(2, Sc(3));
        int bodyW = Math.Max(14, bw - nubW - 1);
        string cap = prefix + " " + pct + "%";

        Color fillCol;
        if (pct > 50) {
            fillCol = raveMode ? Color.FromArgb(255, 16, 255, 132) : Color.FromArgb(255, 60, 220, 95);
        } else if (pct > 20) {
            fillCol = raveMode ? Color.FromArgb(255, 255, 210, 24) : Color.FromArgb(255, 250, 200, 40);
        } else {
            fillCol = raveMode
                ? LerpColor(Color.FromArgb(195, 12, 54), Color.FromArgb(255, 28, 92), pct <= 15 ? redWave : 0.85, 255)
                : Color.FromArgb(255, 245, 62, 52);
        }

        float capH = microFont.GetHeight(g);
        float totalH = capH + Sc(1) + bh;
        float topY = Math.Max(Sc(2), (h - totalH) / 2f - 0.5f);
        float battY = topY + capH + Sc(1);

        // Top caption (e.g. "5h 97%" or "W 93%")
        using (StringFormat sf = new StringFormat()) {
            sf.Alignment = StringAlignment.Center;
            sf.LineAlignment = StringAlignment.Near;
            sf.FormatFlags = StringFormatFlags.NoWrap;
            sf.Trimming = StringTrimming.None;
            RectangleF capRect = new RectangleF(x - 3f, topY, bw + 6f, capH + 2f);
            if (shadowA > 0) {
                using (SolidBrush sb = new SolidBrush(Color.FromArgb(shadowA, 0, 0, 0)))
                    g.DrawString(cap, microFont, sb, new RectangleF(capRect.X, capRect.Y + 1f, capRect.Width, capRect.Height), sf);
            }
            Color capCol = pct <= 20
                ? fillCol
                : (lightBg ? Color.FromArgb(235, 24, 28, 36)
                   : raveMode ? Color.FromArgb(245, 220, 248, 255) : Color.FromArgb(235, 225, 228, 236));
            using (SolidBrush cb = new SolidBrush(capCol))
                g.DrawString(cap, microFont, cb, capRect, sf);
        }

        // Battery shell + positive terminal nub
        Color troughCol = lightBg ? Color.FromArgb(55, 20, 24, 34) : Color.FromArgb(140, 8, 8, 14);
        Color shellCol = lightBg
            ? Color.FromArgb(185, 52, 58, 72)
            : raveMode ? Color.FromArgb(185, 138, 175, 212) : Color.FromArgb(175, 158, 164, 176);

        if (raveMode && pct <= 20) {
            int ga = pct <= 15 ? (int)(65 + 75 * redWave) : 70;
            float gpad = Sc(3);
            using (GraphicsPath ggp = new GraphicsPath()) {
                ggp.AddEllipse(x - gpad, battY - gpad, bodyW + gpad * 2f, bh + gpad * 2f);
                using (PathGradientBrush pgb = new PathGradientBrush(ggp)) {
                    pgb.CenterColor = Color.FromArgb(Clamp(ga, 0, 255), fillCol.R, fillCol.G, fillCol.B);
                    pgb.SurroundColors = new Color[] { Color.FromArgb(0, fillCol.R, fillCol.G, fillCol.B) };
                    g.FillPath(pgb, ggp);
                }
            }
        }
        using (SolidBrush tb = new SolidBrush(troughCol))
        using (Pen sp = new Pen(shellCol, 1.1f)) {
            DrawRoundedRect(g, sp, tb, x, battY, bodyW, bh, Math.Max(1.5f, Sc(2)));
        }
        float nubH = Math.Max(3f, bh * 0.52f);
        using (SolidBrush nb = new SolidBrush(shellCol)) {
            g.FillRectangle(nb, x + bodyW + 1f, battY + (bh - nubH) / 2f, nubW - 1f, nubH);
        }

        // Battery fill bar proportional to pct
        if (pct > 0) {
            float innerPad = 1.6f;
            float maxFillW = Math.Max(1f, bodyW - innerPad * 2f);
            float fillW = Math.Max(2f, (float)Math.Round(maxFillW * (pct / 100.0)));
            if (fillW > maxFillW) fillW = maxFillW;
            float innerH = Math.Max(2f, bh - innerPad * 2f);
            using (SolidBrush fb = new SolidBrush(fillCol)) {
                DrawRoundedRect(g, null, fb, x + innerPad, battY + innerPad, fillW, innerH, Math.Max(1f, Sc(1)));
            }
            if (raveMode && innerH >= 3f) {
                using (SolidBrush gloss = new SolidBrush(Color.FromArgb(85, 255, 255, 255))) {
                    g.FillRectangle(gloss, x + innerPad + 0.5f, battY + innerPad, Math.Max(1f, fillW - 1f), Math.Max(1f, innerH * 0.35f));
                }
            }
        }
    }

    void RenderLayered(DotRow[] cur) {
        if (IsDisposed || !IsHandleCreated || Width <= 0 || Height <= 0) return;
        SyncFont();
        int dot = DotPx, gap = DotGapPx, ggap = GroupGapPx, pad = PadPx;
        double t = animClock.Elapsed.TotalSeconds % 36000.0;
        double redFlash = Clamp01(0.5 + 1.8 * Math.Sin(t * Math.PI * 3.6)); // ~1.8 Hz high-contrast constant neon flash
        double redRingT = (t * 1.8) - Math.Floor(t * 1.8);                  // expanding sonar ring synced to flash
        double redWave = 0.5 + 0.5 * Math.Sin(t * Math.PI * 2.6);           // smooth pulse for critical battery gauge
        bool hasRed = false;
        if (reachable && cur != null) {
            for (int ri = 0; ri < cur.Length; ri++) {
                if (cur[ri].Color == "red" && !IsClosing(cur[ri].Id)) { hasRed = true; break; }
            }
            if (!hasRed && HasToggleAlert()) hasRed = true;
        }

        using (Bitmap bmp = new Bitmap(Width, Height, PixelFormat.Format32bppPArgb)) {
            using (Graphics g = Graphics.FromImage(bmp)) {
                g.Clear(Color.Transparent);
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;

                // background capsule (alpha >= 1 inside the pill so even 0% transparent stays clickable/draggable)
                int fillA = Math.Max(1, (int)Math.Round(bgAlpha * 2.55));
                double lum = (0.299 * tintColor.R + 0.587 * tintColor.G + 0.114 * tintColor.B) / 255.0;
                bool lightBg = (bgAlpha >= 45 && lum > 0.62);
                int shadowA = bgAlpha < 65 ? (int)Math.Round((65 - bgAlpha) * 2.6) : 0;

                int inset = raveMode ? 4 : 1;
                Rectangle pillRect = new Rectangle(inset, inset, Math.Max(8, Width - inset * 2 - 1), Math.Max(8, Height - inset * 2 - 1));
                using (GraphicsPath gp = Pill(pillRect)) {
                    using (SolidBrush bg = new SolidBrush(Color.FromArgb(fillA, tintColor.R, tintColor.G, tintColor.B)))
                        g.FillPath(bg, gp);

                    // subtle acrylic top-edge glass sheen in Rave Neon
                    if (raveMode && bgAlpha >= 15 && pillRect.Height >= 14) {
                        GraphicsState gs = g.Save();
                        g.SetClip(gp);
                        int sheenH = Math.Max(4, (int)Math.Round(pillRect.Height * 0.44));
                        Rectangle sheenRect = new Rectangle(pillRect.X, pillRect.Y, pillRect.Width, sheenH);
                        using (LinearGradientBrush sg = new LinearGradientBrush(sheenRect,
                            Color.FromArgb(lightBg ? 48 : 30, 255, 255, 255),
                            Color.FromArgb(0, 255, 255, 255), LinearGradientMode.Vertical)) {
                            g.FillRectangle(sg, sheenRect);
                        }
                        using (Pen topSpec = new Pen(Color.FromArgb(lightBg ? 75 : 44, 255, 255, 255), 1f)) {
                            g.DrawLine(topSpec, pillRect.X + pillRect.Height / 2f, pillRect.Y + 1f,
                                pillRect.Right - pillRect.Height / 2f, pillRect.Y + 1f);
                        }
                        g.Restore(gs);
                    }

                    if (!reachable) {
                        if (raveMode) {
                            using (Pen outer = new Pen(Color.FromArgb(95, 255, 20, 75), 3.2f)) g.DrawPath(outer, gp);
                        }
                        using (Pen edge = new Pen(Color.FromArgb(235, 255, 45, 75), 1.3f))
                            g.DrawPath(edge, gp);
                    } else if (showBorder && bgAlpha > 0) {
                        int edgeA = Math.Min(215, 55 + (int)Math.Round(bgAlpha * 1.55));
                        if (raveMode && hasRed) {
                            // flashing neon crimson-scarlet alert rim synced to redFlash (works on dark and light tints)
                            float rimSf = Math.Max(0.8f, pillScale / 100f);
                            using (Pen outerPen = new Pen(Color.FromArgb(Clamp((int)(45 + 165 * redFlash), 0, 255), 255, 16, 48), 4.2f * rimSf))
                                g.DrawPath(outerPen, gp);
                            using (Pen innerPen = new Pen(LerpColor(Color.FromArgb(135, 14, 38), Color.FromArgb(255, 68, 98), redFlash, Clamp((int)(120 + 135 * redFlash), 0, 255)), 1.8f * rimSf))
                                g.DrawPath(innerPen, gp);
                        } else if (raveMode && !lightBg) {
                            // synthwave cyan -> violet -> hot magenta neon rim
                            using (LinearGradientBrush outerBr = new LinearGradientBrush(pillRect,
                                Color.FromArgb(edgeA / 3, 0, 235, 255), Color.FromArgb(edgeA / 3, 255, 42, 138), LinearGradientMode.Horizontal)) {
                                ColorBlend cbO = new ColorBlend(3);
                                cbO.Positions = new float[] { 0f, 0.5f, 1f };
                                cbO.Colors = new Color[] {
                                    Color.FromArgb(edgeA / 3, 0, 235, 255),
                                    Color.FromArgb(edgeA / 3, 176, 72, 255),
                                    Color.FromArgb(edgeA / 3, 255, 36, 140)
                                };
                                outerBr.InterpolationColors = cbO;
                                using (Pen outerPen = new Pen(outerBr, 3.0f)) g.DrawPath(outerPen, gp);
                            }
                            using (LinearGradientBrush rimBr = new LinearGradientBrush(pillRect,
                                Color.FromArgb(edgeA, 0, 235, 255), Color.FromArgb(edgeA, 255, 42, 138), LinearGradientMode.Horizontal)) {
                                ColorBlend cb = new ColorBlend(3);
                                cb.Positions = new float[] { 0f, 0.5f, 1f };
                                cb.Colors = new Color[] {
                                    Color.FromArgb(edgeA, 0, 240, 255),
                                    Color.FromArgb(edgeA, 188, 92, 255),
                                    Color.FromArgb(edgeA, 255, 48, 154)
                                };
                                rimBr.InterpolationColors = cb;
                                using (Pen edge = new Pen(rimBr, 1.25f)) g.DrawPath(edge, gp);
                            }
                        } else {
                            Color edgeCol = lightBg
                                ? Color.FromArgb(edgeA, 80, 88, 102)
                                : Color.FromArgb(edgeA, Math.Min(255, tintColor.R + 72), Math.Min(255, tintColor.G + 72), Math.Min(255, tintColor.B + 82));
                            using (Pen edge = new Pen(edgeCol, 1f))
                                g.DrawPath(edge, gp);
                        }
                    }
                }

                List<List<DotRow>> groups = Groups(cur);
                List<DotHit> hits = new List<DotHit>();
                int x = pad, y = (Height - dot) / 2;
                int idx = 0;
                for (int gi = 0; gi < groups.Count; gi++) {
                    if (gi > 0) x += ggap;
                    string tag = groups[gi][0].Letter;
                    string hint = groups[gi][0].Text;
                    string brand = BrandKey(tag, hint);
                    int tw = TagW(tag, hint);
                    Color textCol = lightBg
                        ? Color.FromArgb(reachable ? 235 : 110, 22, 24, 30)
                        : raveMode
                            ? Color.FromArgb(reachable ? 245 : 110, 224, 248, 255)
                            : Color.FromArgb(reachable ? 235 : 110, 225, 227, 234);
                    if (brand != null) {
                        DrawBrandLogo(g, brand, x + tw * 0.44f, Height / 2f, Sc(12), textCol, raveMode, lightBg, reachable, shadowA);
                    } else {
                        float ty = (Height - labelFont.Height) / 2f + 0.5f;
                        if (shadowA > 0) {
                            using (SolidBrush sb = new SolidBrush(Color.FromArgb(shadowA, 0, 0, 0))) {
                                g.DrawString(tag, labelFont, sb, x, ty + 1f);
                                g.DrawString(tag, labelFont, sb, x - 1f, ty + 1f);
                            }
                        } else if (raveMode && reachable && !lightBg) {
                            // subtle neon-cyan halo under tag letters
                            using (SolidBrush glowT = new SolidBrush(Color.FromArgb(60, 0, 225, 255)))
                                g.DrawString(tag, labelFont, glowT, x - 0.5f, ty + 0.5f);
                        }
                        using (SolidBrush lb = new SolidBrush(textCol))
                            g.DrawString(tag, labelFont, lb, x - 1f, ty);
                    }
                    x += tw;

                    for (int i = 0; i < groups[gi].Count; i++) {
                        DotRow row = groups[gi][i];
                        DotHit dh = new DotHit();
                        dh.Rect = new Rectangle(x, y, dot, dot);
                        dh.Row = row;
                        dh.Index = idx;
                        hits.Add(dh);

                        bool closing = IsClosing(row.Id);
                        int alpha = closing ? 85 : 255;
                        string l = row.Color;
                        float sf = Math.Max(0.8f, pillScale / 100f);
                        double yPhase = t * Math.PI * 1.8 + idx * 0.95;
                        double yWave = 0.5 + 0.5 * Math.Sin(yPhase);
                        double gPhase = t * Math.PI * 0.95 + idx * 1.15;
                        double gWave = 0.5 + 0.5 * Math.Sin(gPhase);
                        Color c = Color.Empty, glow = Color.Empty, hot = Color.Empty;
                        int glowA = 0;

                        if (raveMode) {
                            // Vivid rave/neon LEDs that preserve unmistakable green/yellow/red notification meanings
                            if (l == "red") {
                                c = LerpColor(Color.FromArgb(84, 6, 20), Color.FromArgb(255, 22, 54), redFlash, alpha);
                                glow = Color.FromArgb(255, 14, 48);
                                glowA = closing ? 35 : (int)(20 + 225 * redFlash);
                                hot = Color.FromArgb(255, 92, 115);
                            } else if (l == "yellow") {
                                c = LerpColor(Color.FromArgb(255, 154, 0), Color.FromArgb(255, 248, 72), yWave, alpha);
                                glow = Color.FromArgb(255, 178, 0);
                                glowA = closing ? 35 : (int)(110 + 95 * yWave);
                                hot = Color.FromArgb(255, 242, 95);
                            } else if (l == "green") {
                                c = LerpColor(Color.FromArgb(0, 224, 112), Color.FromArgb(56, 255, 204), gWave, alpha);
                                glow = LerpColor(Color.FromArgb(0, 242, 124), Color.FromArgb(0, 255, 218), gWave, 255);
                                glowA = closing ? 35 : (int)(85 + 130 * gWave);
                                hot = Color.FromArgb(120, 255, 222);
                            } else if (l == "subagent") {
                                c = LerpColor(Color.FromArgb(0, 224, 112), Color.FromArgb(56, 255, 204), gWave, alpha);
                                glow = LerpColor(Color.FromArgb(0, 242, 124), Color.FromArgb(0, 255, 218), gWave, 255);
                                glowA = closing ? 35 : (int)(90 + 125 * gWave);
                                hot = Color.FromArgb(255, 232, 85);
                            }
                        } else {
                            if (l == "green") c = Color.FromArgb(alpha, 56, 224, 98);
                            else if (l == "subagent") c = Color.FromArgb(alpha, 56, 224, 98);
                            else if (l == "yellow") c = Color.FromArgb(alpha, 250, 202, 42);
                            else if (l == "red") c = redFlash > 0.5 ? Color.FromArgb(alpha, 255, 42, 42) : Color.FromArgb(alpha, 88, 16, 18);
                        }

                        if (raveMode && !c.IsEmpty && glowA > 0) {
                            if (l == "red") {
                                DrawNeonBloom(g, x, y, dot, Sc(10), glow, glowA, Sc(4), hot, closing ? 25 : (int)(18 + 235 * redFlash));
                            } else if (l == "yellow") {
                                DrawNeonBloom(g, x, y, dot, Sc(8), glow, glowA, Sc(4), hot, closing ? 25 : (int)(135 + 95 * yWave));
                            } else if (l == "green") {
                                DrawNeonBloom(g, x, y, dot, Sc(9), glow, glowA, Sc(4), hot, closing ? 25 : (int)(95 + 140 * gWave));
                            } else if (l == "subagent") {
                                DrawNeonBloom(g, x, y, dot, Sc(9), glow, glowA, Sc(4), hot, closing ? 25 : (int)(105 + 110 * yWave));
                            } else {
                                DrawNeonGlow(g, x, y, dot, Sc(5), glow, glowA);
                            }
                        }
                        if (shadowA > 0 && !raveMode) {
                            using (Pen sh = new Pen(Color.FromArgb(shadowA, 0, 0, 0), 2.2f))
                                g.DrawEllipse(sh, x, y, dot, dot);
                        }
                        if (raveMode && l == "red" && !closing) {
                            int minEdge = Math.Min(Math.Min(x, y), Math.Min(Width - (x + dot), Height - (y + dot)));
                            float maxExp = Math.Max(0f, Math.Min((float)Sc(13), (float)(minEdge * 2 - 2)));
                            float exp = (float)(redRingT * maxExp);
                            int ra = Clamp((int)(220 * (1.0 - redRingT) * (1.0 - redRingT)), 0, 255);
                            if (ra > 0 && maxExp > 0f) {
                                using (Pen rp = new Pen(Color.FromArgb(ra, 255, 72, 104), 1.6f * sf))
                                    g.DrawEllipse(rp, x - exp * 0.5f, y - exp * 0.5f, dot + exp, dot + exp);
                            }
                        }
                        // Yellow -> Green completion celebration burst (1.35s emerald-mint ring + 4 radial sparkles)
                        double bStart;
                        if (raveMode && l == "green" && !closing && row.Id.Length > 0 && doneBurstStart.TryGetValue(row.Id, out bStart)) {
                            double bElapsed = animClock.Elapsed.TotalSeconds - bStart;
                            if (bElapsed >= 0.0 && bElapsed < 1.35) {
                                double bt = bElapsed / 1.35;
                                double fade = (1.0 - bt) * (1.0 - bt);
                                int minEdgeB = Math.Min(Math.Min(x, y), Math.Min(Width - (x + dot), Height - (y + dot)));
                                float maxExpB = Math.Max(0f, Math.Min((float)Sc(15), (float)(minEdgeB * 2 - 2)));
                                float expB = (float)(bt * maxExpB);
                                int ba = Clamp((int)(235 * fade), 0, 255);
                                if (ba > 0 && maxExpB > 0f) {
                                    using (Pen bp = new Pen(Color.FromArgb(ba, 96, 255, 218), 1.8f * sf))
                                        g.DrawEllipse(bp, x - expB * 0.5f, y - expB * 0.5f, dot + expB, dot + expB);
                                    float cx = x + dot * 0.5f, cy = y + dot * 0.5f;
                                    float rad = dot * 0.5f + expB * 0.55f;
                                    float spSz = Math.Max(1.8f, 2.4f * sf * (float)(1.0 - bt * 0.45));
                                    using (SolidBrush spBr = new SolidBrush(Color.FromArgb(ba, 225, 255, 245))) {
                                        for (int si = 0; si < 4; si++) {
                                            double ang = (Math.PI * 0.25) + si * (Math.PI * 0.5) + bt * 0.4;
                                            float sx = cx + (float)(Math.Cos(ang) * rad);
                                            float sy = cy + (float)(Math.Sin(ang) * rad);
                                            g.FillEllipse(spBr, sx - spSz * 0.5f, sy - spSz * 0.5f, spSz, spSz);
                                        }
                                    }
                                }
                            }
                        }
                        if (c.IsEmpty) {
                            Color ringCol = lightBg
                                ? Color.FromArgb(145, 80, 86, 98)
                                : raveMode ? Color.FromArgb(145, 114, 108, 162) : Color.FromArgb(135, 125, 128, 138);
                            using (Pen ring = new Pen(ringCol, 1.5f)) g.DrawEllipse(ring, x, y, dot, dot);
                        } else if (!row.Window) {
                            // running, but no window shows it (tmux with nobody attached): glowing hollow ring
                            using (Pen ring = new Pen(c, Math.Max(2.2f, dot * 0.2f)))
                                g.DrawEllipse(ring, x + 1, y + 1, dot - 2, dot - 2);
                            if (l == "subagent") {
                                float innerD = Math.Max(3.5f, dot * 0.42f);
                                float ix = x + (dot - innerD) * 0.5f;
                                float iy = y + (dot - innerD) * 0.5f;
                                Color yc = raveMode ? LerpColor(Color.FromArgb(255, 178, 0), Color.FromArgb(255, 248, 72), yWave, alpha) : Color.FromArgb(alpha, 252, 208, 36);
                                using (SolidBrush yb = new SolidBrush(yc)) g.FillEllipse(yb, ix, iy, innerD, innerD);
                            }
                        } else {
                            using (SolidBrush b = new SolidBrush(c)) g.FillEllipse(b, x, y, dot, dot);
                            if (raveMode && l == "red") {
                                int hotA = closing ? 0 : Clamp((int)(245 * redFlash), 0, 255);
                                int rimA = closing ? 0 : Clamp((int)(225 * redFlash), 0, 255);
                                if (hotA > 4) {
                                    float hd = dot * 0.56f;
                                    using (SolidBrush hb = new SolidBrush(Color.FromArgb(hotA, 255, 240, 244)))
                                        g.FillEllipse(hb, x + dot * 0.22f, y + dot * 0.20f, hd, hd);
                                }
                                if (rimA > 4) {
                                    using (Pen rim = new Pen(Color.FromArgb(rimA, 255, 170, 185), 1.25f * sf))
                                        g.DrawEllipse(rim, x, y, dot, dot);
                                }
                            } else if (raveMode && l == "yellow") {
                                float hd = dot * 0.46f;
                                using (SolidBrush hb = new SolidBrush(Color.FromArgb(closing ? 55 : (int)(170 + 75 * yWave), 255, 255, 224)))
                                    g.FillEllipse(hb, x + dot * 0.20f, y + dot * 0.16f, hd, hd);
                                if (!closing) {
                                    float opad = 2.2f * sf;
                                    float ox = x - opad, oy = y - opad, od = dot + opad * 2f;
                                    float startAng = (float)((t * 250.0 + idx * 85.0) % 360.0);
                                    float sweepAng = 115f;
                                    using (Pen goldArc = new Pen(Color.FromArgb(125, 255, 212, 24), 2.8f * sf)) {
                                        goldArc.StartCap = LineCap.Round;
                                        goldArc.EndCap = LineCap.Round;
                                        g.DrawArc(goldArc, ox, oy, od, od, startAng, sweepAng);
                                    }
                                    using (Pen whiteArc = new Pen(Color.FromArgb(242, 255, 252, 205), 1.4f * sf)) {
                                        whiteArc.StartCap = LineCap.Round;
                                        whiteArc.EndCap = LineCap.Round;
                                        g.DrawArc(whiteArc, ox, oy, od, od, startAng, sweepAng);
                                    }
                                    double headRad = (startAng + sweepAng) * Math.PI / 180.0;
                                    float hx = (x + dot * 0.5f) + (float)(Math.Cos(headRad) * (od * 0.5f));
                                    float hy = (y + dot * 0.5f) + (float)(Math.Sin(headRad) * (od * 0.5f));
                                    float spD = 2.6f * sf;
                                    using (SolidBrush spark = new SolidBrush(Color.FromArgb(255, 255, 255, 240)))
                                        g.FillEllipse(spark, hx - spD * 0.5f, hy - spD * 0.5f, spD, spD);
                                }
                            } else if (raveMode && l == "green") {
                                if (!closing) {
                                    using (Pen rim = new Pen(Color.FromArgb(Clamp((int)(110 + 130 * gWave), 0, 255), 195, 255, 240), 1.2f * sf))
                                        g.DrawEllipse(rim, x + 0.4f, y + 0.4f, dot - 0.8f, dot - 0.8f);
                                }
                                float hd = dot * 0.46f;
                                float shift = (float)(0.65 * sf * Math.Sin(gPhase));
                                using (SolidBrush hb = new SolidBrush(Color.FromArgb(closing ? 55 : Clamp((int)(155 + 95 * gWave), 0, 255), 225, 255, 244)))
                                    g.FillEllipse(hb, x + dot * 0.20f + shift, y + dot * 0.15f, hd, hd);
                            } else if (l == "subagent") {
                                if (raveMode) {
                                    using (Pen rim = new Pen(Color.FromArgb(closing ? 55 : (int)(135 + 80 * gWave), 165, 255, 230), 1.0f * sf))
                                        g.DrawEllipse(rim, x, y, dot, dot);
                                    float innerD = dot * (closing ? 0.44f : (0.44f + 0.08f * (float)yWave));
                                    float ix = x + (dot - innerD) * 0.5f;
                                    float iy = y + (dot - innerD) * 0.5f;
                                    using (Pen sep = new Pen(Color.FromArgb(closing ? 60 : 155, 6, 36, 20), Math.Max(1.0f, 1.15f * sf)))
                                        g.DrawEllipse(sep, ix - 0.5f, iy - 0.5f, innerD + 1.0f, innerD + 1.0f);
                                    Color yc = LerpColor(Color.FromArgb(255, 178, 0), Color.FromArgb(255, 248, 72), yWave, alpha);
                                    using (SolidBrush yb = new SolidBrush(yc))
                                        g.FillEllipse(yb, ix, iy, innerD, innerD);
                                    float hd = innerD * 0.45f;
                                    using (SolidBrush hb = new SolidBrush(Color.FromArgb(closing ? 45 : (int)(175 + 70 * yWave), 255, 255, 224)))
                                        g.FillEllipse(hb, ix + innerD * 0.22f, iy + innerD * 0.18f, hd, hd);
                                } else {
                                    float innerD = dot * 0.48f;
                                    float ix = x + (dot - innerD) * 0.5f;
                                    float iy = y + (dot - innerD) * 0.5f;
                                    using (Pen sep = new Pen(Color.FromArgb(135, 12, 48, 22), 1.0f))
                                        g.DrawEllipse(sep, ix - 0.4f, iy - 0.4f, innerD + 0.8f, innerD + 0.8f);
                                    using (SolidBrush yb = new SolidBrush(Color.FromArgb(alpha, 252, 208, 36)))
                                        g.FillEllipse(yb, ix, iy, innerD, innerD);
                                }
                            } else if (raveMode && !hot.IsEmpty) {
                                float hd = dot * 0.42f;
                                using (SolidBrush hb = new SolidBrush(hot))
                                    g.FillEllipse(hb, x + dot * 0.22f, y + dot * 0.16f, hd, hd);
                            }
                        }
                        if (!raveMode && l == "red" && !closing && row.Window && redFlash > 0.5) {
                            using (Pen rim = new Pen(Color.FromArgb(220, 255, 188, 188), 1.2f))
                                g.DrawEllipse(rim, x, y, dot, dot);
                        }
                        if (idx == hoverIdx && row.Id.Length > 0) {
                            Color hi = lightBg ? Color.FromArgb(200, 30, 35, 45) : Color.FromArgb(230, 255, 255, 255);
                            using (Pen hp = new Pen(hi, 1.4f)) g.DrawEllipse(hp, x - 1.5f, y - 1.5f, dot + 3f, dot + 3f);
                        }
                        x += dot + (i < groups[gi].Count - 1 ? gap : 0);
                        idx++;
                    }
                }
                List<UsageHit> uHits = new List<UsageHit>();
                UsageRow[] ulist = CurrentUsage();
                if (ulist.Length > 0) {
                    bool multiU = ulist.Length > 1;
                    bool drewDiv = false;
                    for (int ui = 0; ui < ulist.Length; ui++) {
                        UsageRow u = ulist[ui];
                        int sw = UsageSlotW(u, multiU);
                        if (sw <= 0) continue;
                        if (!drewDiv) {
                            int divX = x + Sc(7);
                            Color divCol = lightBg
                                ? Color.FromArgb(110, 60, 68, 82)
                                : raveMode ? Color.FromArgb(115, 110, 175, 220) : Color.FromArgb(100, 130, 136, 148);
                            using (Pen dp = new Pen(divCol, 1f))
                                g.DrawLine(dp, divX, Sc(6), divX, Height - Sc(6));
                            x += Sc(14);
                            drewDiv = true;
                        } else {
                            x += Sc(10);
                        }
                        int startX = x;
                        if (multiU) {
                            string uBrand = BrandKey(u.Tag, u.Agent);
                            int utw = TagW(u.Tag, u.Agent);
                            Color utCol = lightBg
                                ? Color.FromArgb(235, 22, 24, 30)
                                : raveMode ? Color.FromArgb(245, 224, 248, 255) : Color.FromArgb(235, 225, 227, 234);
                            if (uBrand != null) {
                                DrawBrandLogo(g, uBrand, x + utw * 0.44f, Height / 2f, Sc(12), utCol, raveMode, lightBg, true, shadowA);
                            } else {
                                float uty = (Height - labelFont.Height) / 2f + 0.5f;
                                using (SolidBrush ulb = new SolidBrush(utCol))
                                    g.DrawString(u.Tag, labelFont, ulb, x - 1f, uty);
                            }
                            x += utw + Sc(3);
                        }
                        bool drewFirst = false;
                        if (u.FivePct >= 0) {
                            DrawBatteryGauge(g, x, Height, "5h", u.FivePct, lightBg, shadowA, redWave);
                            x += BattW;
                            drewFirst = true;
                        }
                        if (u.WeekPct >= 0) {
                            if (drewFirst) x += BattGapPx;
                            DrawBatteryGauge(g, x, Height, "W", u.WeekPct, lightBg, shadowA, redWave);
                            x += BattW;
                        }
                        UsageHit uh = new UsageHit();
                        uh.Rect = new Rectangle(startX, Sc(3), Math.Max(1, x - startX), Math.Max(1, Height - Sc(6)));
                        uh.Row = u;
                        uHits.Add(uh);
                        if (u.Agent == hoverUsageAgent) {
                            Color hi = lightBg ? Color.FromArgb(165, 30, 35, 45) : Color.FromArgb(175, 255, 255, 255);
                            using (Pen hp = new Pen(hi, 1.1f))
                                DrawRoundedRect(g, hp, null, uh.Rect.X - 2f, uh.Rect.Y, uh.Rect.Width + 4f, uh.Rect.Height, Sc(4));
                        }
                    }
                }
                List<ToggleHit> tHits = new List<ToggleHit>();
                ToggleRow[] tlist = CurrentToggles();
                if (tlist.Length > 0) {
                    int divX = x + Sc(7);
                    Color divCol = lightBg
                        ? Color.FromArgb(110, 60, 68, 82)
                        : raveMode ? Color.FromArgb(115, 110, 175, 220) : Color.FromArgb(100, 130, 136, 148);
                    using (Pen dp = new Pen(divCol, 1f))
                        g.DrawLine(dp, divX, Sc(6), divX, Height - Sc(6));
                    x += Sc(14);
                    for (int ti = 0; ti < tlist.Length; ti++) {
                        if (ti > 0) x += Sc(6);
                        ToggleRow tg = tlist[ti];
                        int tw = ToggleSlotW(tg);
                        DrawToggleChip(g, x, Height, tw, tg, lightBg, tg.Id == hoverToggleId, redFlash);
                        ToggleHit th = new ToggleHit();
                        th.Rect = new Rectangle(x, Sc(3), tw, Math.Max(1, Height - Sc(6)));
                        th.Row = tg;
                        tHits.Add(th);
                        x += tw;
                    }
                }
                hitBoxes = hits;
                usageHits = uHits;
                toggleHits = tHits;
            }
            ApplyLayeredBitmap(bmp);
        }
    }

    void ApplyLayeredBitmap(Bitmap bmp) {
        IntPtr screenDc = GetDC(IntPtr.Zero);
        IntPtr memDc = CreateCompatibleDC(screenDc);
        IntPtr hBitmap = IntPtr.Zero;
        IntPtr oldBitmap = IntPtr.Zero;
        try {
            hBitmap = bmp.GetHbitmap(Color.FromArgb(0));
            oldBitmap = SelectObject(memDc, hBitmap);
            SIZE size = new SIZE(bmp.Width, bmp.Height);
            POINT pointSource = new POINT(0, 0);
            POINT topPos = new POINT(Left, Top);
            BLENDFUNCTION blend = new BLENDFUNCTION();
            blend.BlendOp = 0;       // AC_SRC_OVER
            blend.BlendFlags = 0;
            blend.SourceConstantAlpha = (byte)Clamp((int)Math.Round(overallAlpha * zenFactor * 2.55), 1, 255);
            blend.AlphaFormat = 1;   // AC_SRC_ALPHA
            UpdateLayeredWindow(Handle, screenDc, ref topPos, ref size, memDc, ref pointSource, 0, ref blend, ULW_ALPHA);
        } finally {
            if (hBitmap != IntPtr.Zero) {
                SelectObject(memDc, oldBitmap);
                DeleteObject(hBitmap);
            }
            DeleteDC(memDc);
            ReleaseDC(IntPtr.Zero, screenDc);
        }
    }

    static GraphicsPath Pill(Rectangle r) {
        GraphicsPath p = new GraphicsPath();
        int dd = r.Height;
        p.AddArc(r.X, r.Y, dd, dd, 90, 180);
        p.AddArc(r.Right - dd, r.Y, dd, dd, 270, 180);
        p.CloseFigure();
        return p;
    }

    // ---------- mouse ----------
    protected override void OnMouseEnter(EventArgs e) {
        base.OnMouseEnter(e);
        if (!mouseInside) {
            mouseInside = true;
            dirty = true;
            UpdateVisuals(false);
        }
    }
    protected override void OnMouseDown(MouseEventArgs e) {
        HideHud();
        if (e.Button == MouseButtons.Middle) {
            DotHit mh = HitAt(e.Location);
            if (reachable && mh != null && mh.Row.Id.Length > 0 && !IsClosing(mh.Row.Id)) {
                CloseSessions(new DotRow[] { mh.Row });
            }
            return;
        }
        if (e.Button != MouseButtons.Left) return;
        mouseDown = true; dragging = false; downAt = Cursor.Position; formAt = Location;
        holdToggleId = ""; holdToggleRow = null; holdFired = false;
        if (reachable) {
            ToggleHit th = ToggleHitAt(e.Location);
            if (th != null && !IsToggling(th.Row.Id)) {
                holdToggleId = th.Row.Id;
                holdToggleRow = th.Row;
                holdStartSec = animClock.Elapsed.TotalSeconds;
                dirty = true;
                UpdateVisuals(false);
            }
        }
    }
    protected override void OnMouseMove(MouseEventArgs e) {
        if (!mouseInside) { mouseInside = true; dirty = true; }
        if (mouseDown) {
            Point c = Cursor.Position;
            if (!dragging && (Math.Abs(c.X - downAt.X) > 4 || Math.Abs(c.Y - downAt.Y) > 4)) {
                dragging = true;
                if (holdToggleId.Length > 0) { holdToggleId = ""; holdToggleRow = null; dirty = true; }
                HideHud();
            }
            if (dragging) Location = new Point(formAt.X + c.X - downAt.X, formAt.Y + c.Y - downAt.Y);
            return;
        }
        DotHit h = HitAt(e.Location);
        int newIdx = (h != null && h.Row.Id.Length > 0) ? h.Index : -1;
        UsageHit uh = newIdx == -1 ? UsageHitAt(e.Location) : null;
        string newUsageAgent = uh != null ? uh.Row.Agent : "";
        ToggleHit th = (newIdx == -1 && newUsageAgent.Length == 0) ? ToggleHitAt(e.Location) : null;
        string newToggleId = th != null ? th.Row.Id : "";
        Cursor = (newToggleId.Length > 0 || newIdx >= 0) ? Cursors.Hand : Cursors.Default;
        if (newIdx != hoverIdx || newUsageAgent != hoverUsageAgent || newToggleId != hoverToggleId || dirty) {
            hoverIdx = newIdx;
            hoverUsageAgent = newUsageAgent;
            hoverToggleId = newToggleId;
            dirty = true;
            UpdateVisuals(false);
        }
    }
    protected override void OnMouseLeave(EventArgs e) {
        base.OnMouseLeave(e);
        Cursor = Cursors.Default;
        mouseInside = false;
        HideHud();
        if (hoverIdx != -1 || hoverUsageAgent.Length > 0 || hoverToggleId.Length > 0 || zenAutoDim) {
            hoverIdx = -1;
            hoverUsageAgent = "";
            hoverToggleId = "";
            dirty = true;
            UpdateVisuals(false);
        }
    }
    protected override void OnMouseUp(MouseEventArgs e) {
        if (e.Button != MouseButtons.Left || !mouseDown) return;
        mouseDown = false;
        bool wasHold = (holdToggleId.Length > 0 || holdFired);
        holdToggleId = ""; holdToggleRow = null; holdFired = false;
        if (dragging) {
            SavePos();
        } else {
            ToggleHit th = ToggleHitAt(e.Location);
            if (wasHold || (reachable && th != null)) {
                // Short tap on a toggle chip is ignored on purpose (requires 0.75s hold to prevent accidental flips)
                dirty = true;
                UpdateVisuals(false);
                return;
            }
            if ((Control.ModifierKeys & Keys.Shift) != 0) {
                DotHit dh = HitAt(e.Location);
                if (reachable && dh != null && dh.Row.Id.Length > 0) {
                    OpenSession(dh.Row.Id, dh.Row.Label + " " + Short(dh.Row.Text));
                    return;
                }
            }
            Toggle();
        }
    }
    protected override void OnMouseWheel(MouseEventArgs e) {
        base.OnMouseWheel(e);
        int dir = e.Delta > 0 ? 1 : -1;
        if ((Control.ModifierKeys & Keys.Control) != 0) {
            // Ctrl + Wheel = live terminal window transparency
            SetTerminalStyle(termOpacity + dir * 5, termScale, false, true);
        } else if ((Control.ModifierKeys & Keys.Shift) != 0) {
            // Shift + Wheel = live terminal window scale
            int curScale = termScale > 0 ? termScale : 70;
            SetTerminalStyle(termOpacity, curScale + dir * 5, true, true);
        } else if ((Control.ModifierKeys & Keys.Alt) != 0) {
            // Alt + Wheel = live pill background tint
            SetPillAppearance(raveMode, pillScale, bgAlpha + dir * 10, overallAlpha, tintColor, showBorder, showUsage, showToggles, true);
        } else {
            // Plain wheel directly over an adjustable toggle chip (e.g. Cloud Orch) steps its % live
            ToggleHit th = ToggleHitAt(e.Location);
            if (reachable && th != null && th.Row.Step > 0 && th.Row.Level >= 0) {
                bool atMin = !th.Row.On || th.Row.Level <= th.Row.Min;
                bool atMax = th.Row.On && th.Row.Level >= th.Row.Max;
                if ((dir < 0 && atMin) || (dir > 0 && atMax)) return;
                TriggerToggle(th.Row, dir > 0 ? "up" : "down");
            }
        }
    }

    // ---------- right-click menu ----------
    static string Amp(string s) { return s.Replace("&", "&&"); }

    void BuildMenu(ContextMenu cm) {
        cm.MenuItems.Clear();
        DotRow[] all = reachable ? rows : null;
        DotHit clicked = HitAt(PointToClient(Cursor.Position));
        DotRow target = (reachable && clicked != null && clicked.Row.Id.Length > 0) ? clicked.Row : null;

        List<DotRow> live = new List<DotRow>();
        List<DotRow> ghosts = new List<DotRow>();
        if (!reachable) {
            MenuItem m = new MenuItem("Can't reach your agent machine"); m.Enabled = false; cm.MenuItems.Add(m);
        } else if (all == null) {
            MenuItem m = new MenuItem("Update the agent machine for open / close"); m.Enabled = false; cm.MenuItems.Add(m);
        } else {
            foreach (DotRow row in all) {
                if (row.Id.Length == 0) continue;
                live.Add(row);
                if (!row.Window) ghosts.Add(row);
            }
            // if right-clicked directly on a dot, put 1-click Open and Close right at the top!
            if (target != null) {
                DotRow tr = target;
                MenuItem hdr = new MenuItem(Amp(tr.Label + "   " + tr.Text));
                hdr.Enabled = false;
                cm.MenuItems.Add(hdr);
                string openText = tr.Target.Length == 0 ? "Move " + tr.Label + " here (stops plain tab, resumes here)"
                                : tr.Window ? "Open " + tr.Label + " here too (new tab)" : "Open " + tr.Label + " in a new tab";
                cm.MenuItems.Add(new MenuItem(Amp(openText), delegate { OpenSession(tr.Id, tr.Label + " " + Short(tr.Text)); }));
                string closeLabel = tr.Color == "yellow"
                    ? "Close " + tr.Label + " (WORKING - chat saved; Reopen restores)"
                    : "Close " + tr.Label + " (chat saved; Reopen restores)";
                cm.MenuItems.Add(new MenuItem(Amp(closeLabel), delegate { CloseSessions(new DotRow[] { tr }); }));
                if (live.Count > 1) cm.MenuItems.Add(new MenuItem("-"));
            }

            if (live.Count == 0) {
                MenuItem m = new MenuItem("No agent sessions"); m.Enabled = false; cm.MenuItems.Add(m);
            } else if (live.Count > 1 || target == null) {
                foreach (DotRow row in live) {
                    DotRow r = row;
                    MenuItem m = new MenuItem(Amp(r.Label + "   " + r.Text));
                    string openText = r.Target.Length == 0 ? "Move it here (stops plain tab, resumes in a new one)"
                                    : r.Window ? "Open here too (new tab)" : "Open in a new tab";
                    m.MenuItems.Add(new MenuItem(openText, delegate { OpenSession(r.Id, r.Label + " " + Short(r.Text)); }));
                    string closeText = r.Color == "yellow"
                        ? "Close session (WORKING - chat saved; Reopen restores)"
                        : "Close session (chat saved; Reopen restores)";
                    m.MenuItems.Add(new MenuItem(closeText, delegate { CloseSessions(new DotRow[] { r }); }));
                    cm.MenuItems.Add(m);
                }
            }
            if (live.Count >= 2) {
                MenuItem qc = new MenuItem("Quick close (1-click)");
                foreach (DotRow row in live) {
                    DotRow r = row;
                    string lbl = r.Label + "  " + Short(r.Text) + (r.Color == "yellow" ? " [WORKING]" : "");
                    qc.MenuItems.Add(new MenuItem(Amp(lbl), delegate { CloseSessions(new DotRow[] { r }); }));
                }
                cm.MenuItems.Add(new MenuItem("-"));
                cm.MenuItems.Add(qc);
            }
            if (ghosts.Count > 0) {
                DotRow[] g = ghosts.ToArray();
                if (live.Count < 2) cm.MenuItems.Add(new MenuItem("-"));
                cm.MenuItems.Add(new MenuItem("Close all with no window (" + g.Length + ")",
                    delegate { CloseSessions(g); }));
            }
            string[][] closed = closedRows;
            if (closed.Length > 0) {
                MenuItem re = new MenuItem("Reopen a closed session");
                foreach (string[] c in closed) {
                    string[] cc = c;
                    re.MenuItems.Add(new MenuItem(Amp(cc[2]), delegate { OpenSession(cc[1], cc[0] + " " + Short(cc[2])); }));
                }
                cm.MenuItems.Add(new MenuItem("-"));
                cm.MenuItems.Add(re);
            }
        }

        ToggleRow[] allToggles = reachable ? toggleRows : new ToggleRow[0];
        if (allToggles != null && allToggles.Length > 0) {
            cm.MenuItems.Add(new MenuItem("-"));
            foreach (ToggleRow tgRow in allToggles) {
                ToggleRow tg = tgRow;
                if (tg.Step > 0 && tg.Level >= 0) {
                    string curTxt = tg.On ? (tg.Level + "%") : "OFF";
                    MenuItem sub = new MenuItem(Amp(tg.Name + " (" + curTxt + ")"));
                    int maxLv = Math.Max(tg.Step, tg.Max);
                    int minLv = Math.Max(0, Math.Min(tg.Min, maxLv));
                    for (int lv = maxLv; lv >= minLv; lv -= tg.Step) {
                        int targetLv = lv;
                        string note = targetLv == 0 ? " - OFF (Cloud direct)"
                            : (targetLv == tg.Standard ? " - Standard (default)"
                            : (targetLv >= maxLv ? " - Max Saver"
                            : (targetLv >= 80 ? " - Heavy Saver"
                            : (targetLv >= 70 ? " - Saver"
                            : (targetLv >= 50 ? " - Balanced"
                            : (targetLv >= 40 ? " - Balanced-Light"
                            : (targetLv >= 30 ? " - Light-Mid"
                            : (targetLv >= 20 ? " - Light" : " - Minimal"))))))));
                        MenuItem lvItem = new MenuItem(targetLv + "%" + note, delegate {
                            TriggerToggle(tg, "set:" + targetLv);
                        });
                        lvItem.Checked = (tg.On && tg.Level == targetLv);
                        sub.MenuItems.Add(lvItem);
                    }
                    sub.MenuItems.Add(new MenuItem("-"));
                    sub.MenuItems.Add(new MenuItem(tg.On ? "Turn OFF" : "Turn ON (restore last level)", delegate {
                        TriggerToggle(tg, "toggle");
                    }));
                    cm.MenuItems.Add(sub);
                } else {
                    string lbl = tg.Name + ": " + (tg.On ? "ON (click to turn OFF)" : "OFF (click to turn ON)");
                    MenuItem ti = new MenuItem(Amp(lbl), delegate { TriggerToggle(tg, "toggle"); });
                    ti.Checked = tg.On;
                    cm.MenuItems.Add(ti);
                }
            }
        }

        cm.MenuItems.Add(new MenuItem("-"));
        cm.MenuItems.Add(new MenuItem("Show / hide terminal", delegate { Toggle(); }));
        cm.MenuItems.Add(new MenuItem("New terminal tab", delegate { NewTab(); }));
        if (EnsureTerminal() != IntPtr.Zero) {
            cm.MenuItems.Add(new MenuItem("Close terminal window", delegate { CloseTerminalWindow(); }));
        }

        cm.MenuItems.Add(new MenuItem("-"));
        cm.MenuItems.Add(BuildTerminalStyleMenu());
        cm.MenuItems.Add(BuildPillStyleMenu());
        cm.MenuItems.Add(new MenuItem("Adjust sliders (terminal & pill)...", delegate { OpenSettingsDialog(); }));
        cm.MenuItems.Add(new MenuItem("Reset position", delegate { Location = DefaultPos(); SavePos(); }));
        cm.MenuItems.Add(new MenuItem("-"));
        cm.MenuItems.Add(new MenuItem("Exit overlay", delegate { Application.Exit(); }));
    }

    MenuItem BuildTerminalStyleMenu() {
        MenuItem root = new MenuItem("Terminal transparency & scale");

        MenuItem opMenu = new MenuItem("Transparency (" + (termOpacity == 100 ? "solid" : termOpacity + "%") + ")");
        int[] opSteps = new int[] { 25, 45, 65, 80, 88, 95, 100 };
        string[] opNames = new string[] {
            "Ghost see-through (25%)", "Ultra transparent (45%)", "Medium transparent (65%)",
            "Translucent (80%)", "Subtle tint (88%)", "Nearly solid (95%)", "Solid (100%)"
        };
        for (int i = 0; i < opSteps.Length; i++) {
            int val = opSteps[i];
            MenuItem mi = new MenuItem(opNames[i], delegate { SetTerminalStyle(val, termScale, false, true); });
            mi.Checked = (termOpacity == val);
            opMenu.MenuItems.Add(mi);
        }
        root.MenuItems.Add(opMenu);

        MenuItem scMenu = new MenuItem("Window scale (" + (termScale > 0 ? termScale + "%" : "manual") + ")");
        int[] scSteps = new int[] { 45, 60, 75, 88, 100, 0 };
        string[] scNames = new string[] { "Compact (45%)", "Medium (60%)", "Large (75%)", "Wide (88%)", "Full screen (100%)", "Keep manual size" };
        for (int i = 0; i < scSteps.Length; i++) {
            int val = scSteps[i];
            MenuItem mi = new MenuItem(scNames[i], delegate { SetTerminalStyle(termOpacity, val, val > 0, true); });
            mi.Checked = (termScale == val);
            scMenu.MenuItems.Add(mi);
        }
        root.MenuItems.Add(scMenu);

        root.MenuItems.Add(new MenuItem("-"));
        root.MenuItems.Add(new MenuItem("Open live sliders...", delegate { OpenSettingsDialog(); }));
        return root;
    }

    MenuItem BuildPillStyleMenu() {
        MenuItem root = new MenuItem("Pill colors & style");

        MenuItem raveItem = new MenuItem("Rave Neon theme", delegate {
            SetPillAppearance(true, pillScale, bgAlpha, overallAlpha, tintColor, showBorder, showUsage, showToggles, true);
        });
        raveItem.Checked = raveMode;
        root.MenuItems.Add(raveItem);

        MenuItem classicItem = new MenuItem("Classic theme", delegate {
            SetPillAppearance(false, pillScale, bgAlpha, overallAlpha, tintColor, showBorder, showUsage, showToggles, true);
        });
        classicItem.Checked = !raveMode;
        root.MenuItems.Add(classicItem);
        root.MenuItems.Add(new MenuItem("-"));

        MenuItem scMenu = new MenuItem("Pill scale (" + pillScale + "%)");
        int[] psSteps = new int[] { 85, 100, 120, 140, 165 };
        for (int i = 0; i < psSteps.Length; i++) {
            int val = psSteps[i];
            MenuItem mi = new MenuItem(val + "%", delegate {
                SetPillAppearance(raveMode, val, bgAlpha, overallAlpha, tintColor, showBorder, showUsage, showToggles, true);
            });
            mi.Checked = (pillScale == val);
            scMenu.MenuItems.Add(mi);
        }
        root.MenuItems.Add(scMenu);

        MenuItem bgMenu = new MenuItem("Background tint (" + (bgAlpha == 0 ? "clear" : bgAlpha + "%") + ")");
        int[] bgSteps = new int[] { 0, 20, 45, 70, 80, 100 };
        string[] bgNames = new string[] { "Transparent / clear (0%)", "Subtle glass (20%)", "Light tint (45%)", "Medium tint (70%)", "Dark tint (80%)", "Solid (100%)" };
        for (int i = 0; i < bgSteps.Length; i++) {
            int val = bgSteps[i];
            MenuItem mi = new MenuItem(bgNames[i], delegate {
                SetPillAppearance(raveMode, pillScale, val, overallAlpha, tintColor, showBorder, showUsage, showToggles, true);
            });
            mi.Checked = (bgAlpha == val);
            bgMenu.MenuItems.Add(mi);
        }
        root.MenuItems.Add(bgMenu);

        MenuItem colMenu = new MenuItem("Tint color (" + HexColor(tintColor) + ")");
        for (int i = 0; i < Presets.Length; i++) {
            TintPreset p = Presets[i];
            MenuItem mi = new MenuItem(p.Name, delegate {
                int newBg = bgAlpha == 0 ? 45 : bgAlpha;
                SetPillAppearance(raveMode, pillScale, newBg, overallAlpha, p.Color, showBorder, showUsage, showToggles, true);
            });
            mi.Checked = (tintColor.R == p.Color.R && tintColor.G == p.Color.G && tintColor.B == p.Color.B);
            colMenu.MenuItems.Add(mi);
        }
        colMenu.MenuItems.Add(new MenuItem("-"));
        colMenu.MenuItems.Add(new MenuItem("Custom color...", delegate {
            IntPtr prevFg = GetForegroundWindow();
            using (ColorDialog cd = new ColorDialog()) {
                cd.Color = tintColor;
                cd.FullOpen = true;
                if (cd.ShowDialog(this) == DialogResult.OK) {
                    int newBg = bgAlpha == 0 ? 45 : bgAlpha;
                    SetPillAppearance(raveMode, pillScale, newBg, overallAlpha, cd.Color, showBorder, showUsage, showToggles, true);
                }
            }
            GiveBack(prevFg);
        }));
        root.MenuItems.Add(colMenu);

        MenuItem opMenu = new MenuItem("Pill opacity (" + overallAlpha + "%)");
        int[] opSteps = new int[] { 100, 85, 70, 50, 35 };
        for (int i = 0; i < opSteps.Length; i++) {
            int val = opSteps[i];
            MenuItem mi = new MenuItem(val + "%", delegate {
                SetPillAppearance(raveMode, pillScale, bgAlpha, val, tintColor, showBorder, showUsage, showToggles, true);
            });
            mi.Checked = (overallAlpha == val);
            opMenu.MenuItems.Add(mi);
        }
        root.MenuItems.Add(opMenu);

        MenuItem bdr = new MenuItem("Show border", delegate {
            SetPillAppearance(raveMode, pillScale, bgAlpha, overallAlpha, tintColor, !showBorder, showUsage, showToggles, true);
        });
        bdr.Checked = showBorder;
        root.MenuItems.Add(bdr);

        MenuItem usg = new MenuItem("Show usage battery (active services)", delegate {
            SetPillAppearance(raveMode, pillScale, bgAlpha, overallAlpha, tintColor, showBorder, !showUsage, showToggles, true);
        });
        usg.Checked = showUsage;
        root.MenuItems.Add(usg);

        MenuItem tgl = new MenuItem("Show on/off buttons", delegate {
            SetPillAppearance(raveMode, pillScale, bgAlpha, overallAlpha, tintColor, showBorder, showUsage, !showToggles, true);
        });
        tgl.Checked = showToggles;
        root.MenuItems.Add(tgl);

        MenuItem zen = new MenuItem("Zen auto-dim when calm", delegate {
            zenAutoDim = !zenAutoDim;
            if (!zenAutoDim) zenFactor = 1.0;
            SaveAppearance();
            dirty = true;
            UpdateVisuals(false);
        });
        zen.Checked = zenAutoDim;
        root.MenuItems.Add(zen);

        root.MenuItems.Add(new MenuItem("-"));
        root.MenuItems.Add(new MenuItem("Reset all appearance", delegate { ResetAllAppearance(); }));
        return root;
    }

    static string Short(string text) { return text.Split(new string[] { " - " }, StringSplitOptions.None)[0]; }

    void OpenSession(string id, string title) {
        // you open a session to type in it, so this one does take the keyboard; tucking the terminal gives it back
        Remember(GetForegroundWindow());
        if (sshHost.Length == 0) {
            Say("Set -SshHost first (what you type after ssh to reach the agent machine):\n" +
                "run windows\\install.ps1 again with -SshHost you@host.");
            return;
        }
        if (!Regex.IsMatch(id, "^[A-Za-z0-9_.-]+$") || !Regex.IsMatch(sshHost, "^[A-Za-z0-9_.@-]+$")
            || !Regex.IsMatch(openCmd, "^[A-Za-z0-9_./~-]+$")) {
            Say("Can't open " + title + ": unexpected session id, ssh host or OpenCmd.");
            return;
        }
        try {
            string file = Path.Combine(appDir, "open-" + id + ".cmd");
            File.WriteAllText(file,
                "@echo off\r\nssh -t " + sshHost + " " + openCmd + " " + id + "\r\nif errorlevel 1 pause\r\n",
                Encoding.ASCII);
            title = Regex.Replace(title, "[^A-Za-z0-9 _.()-]", "");
            string args = " --title \"" + title + "\" --suppressApplicationTitle cmd.exe /c \"" + file + "\"";
            if (term != IntPtr.Zero && IsWindow(term)) {
                Process.Start("wt.exe", "-w " + WinName + " new-tab" + ProfileArg() + args);
                System.Windows.Forms.Timer later = new System.Windows.Forms.Timer();
                later.Interval = 400;
                later.Tick += delegate {
                    later.Stop(); later.Dispose();
                    if (IsWindow(term)) { ApplyTerminalOpacity(); Bring(term); }
                };
                later.Start();
            } else {
                Launch(args);
            }
        } catch (Exception e) {
            Say("Could not open " + title + ": " + e.Message);
        }
    }

    void CloseSessions(DotRow[] list) {
        if (list == null || list.Length == 0) return;
        lock (closeLock) {
            foreach (DotRow r in list) closingIds.Add(r.Id);
        }
        dirty = true;
        UpdateVisuals(false);

        int pending = list.Length;
        StringBuilder errs = new StringBuilder();
        object errLock = new object();
        foreach (DotRow row in list) {
            DotRow r = row;
            ThreadPool.QueueUserWorkItem(delegate {
                try {
                    string err = PostClose(r.Id);
                    Log("close " + r.Label + " " + r.Id + ": " + (err == null ? "done" : err));
                    if (err != null) {
                        lock (errLock) errs.Append(r.Label + ": " + err + "\n");
                    }
                } catch (Exception e) {
                    Log("close error: " + e);
                    lock (errLock) errs.Append(r.Label + ": " + e.Message + "\n");
                } finally {
                    lock (closeLock) closingIds.Remove(r.Id);
                    if (Interlocked.Decrement(ref pending) == 0) {
                        pollWake.Set();
                        try {
                            BeginInvoke((MethodInvoker)delegate {
                                dirty = true;
                                UpdateVisuals(false);
                                string text;
                                lock (errLock) text = errs.ToString();
                                if (text.Length > 0) Say("Could not close:\n" + text);
                            });
                        } catch { }
                    }
                }
            });
        }
    }

    string PostClose(string id) {
        if (stopping) return "closing";
        string last = "no address set up";
        foreach (string u in OrderedUrls()) {
            string cu = u.EndsWith("/status") ? u.Substring(0, u.Length - 7) + "/close" : u.TrimEnd('/') + "/close";
            try {
                HttpWebRequest req = (HttpWebRequest)WebRequest.Create(cu);
                req.Method = "POST"; req.Timeout = 8000; req.ReadWriteTimeout = 8000; req.Proxy = null;
                req.ContentType = "application/x-www-form-urlencoded";
                req.Headers["X-Agent-Lights-Token"] = token;
                byte[] data = Encoding.ASCII.GetBytes("id=" + Uri.EscapeDataString(id));
                req.ContentLength = data.Length;
                using (Stream s = GetRequestStreamBounded(req, 2500)) s.Write(data, 0, data.Length);
                using (WebResponse r = GetResponseBounded(req, 8000)) { }
                MarkUrlGood(u);
                return null;
            } catch (WebException e) {
                HttpWebResponse hr = e.Response as HttpWebResponse;
                if (hr != null) {
                    string body = "";
                    try { using (StreamReader sr = new StreamReader(hr.GetResponseStream())) body = sr.ReadToEnd(); } catch { }
                    Match m = Regex.Match(body, "\"error\"\\s*:\\s*\"([^\"]*)\"");
                    return m.Success ? m.Groups[1].Value : "HTTP " + (int)hr.StatusCode;
                }
                MarkUrlDead(u);
                last = e.Message;
            } catch (Exception e) { MarkUrlDead(u); last = e.Message; }
        }
        return last;
    }

    void TriggerToggle(ToggleRow tg, string action) {
        if (tg == null || tg.Id.Length == 0) return;
        lock (toggleLock) {
            if (togglingIds.Contains(tg.Id)) return;
            togglingIds.Add(tg.Id);
        }
        dirty = true;
        UpdateVisuals(false);

        ThreadPool.QueueUserWorkItem(delegate {
            string err = null;
            try {
                err = PostToggle(tg.Id, action);
                Log("toggle " + tg.Id + " (" + action + "): " + (err == null ? "ok" : err));
            } catch (Exception e) {
                err = e.Message;
                Log("toggle error: " + e);
            } finally {
                lock (toggleLock) togglingIds.Remove(tg.Id);
                pollWake.Set();
                try {
                    BeginInvoke((MethodInvoker)delegate {
                        dirty = true;
                        UpdateVisuals(false);
                        if (err != null) Say("Could not toggle " + tg.Name + ":\n" + err);
                    });
                } catch { }
            }
        });
    }

    string PostToggle(string id, string action) {
        if (stopping) return "closing";
        string last = "no address set up";
        foreach (string u in OrderedUrls()) {
            string tu = u.EndsWith("/status") ? u.Substring(0, u.Length - 7) + "/toggle" : u.TrimEnd('/') + "/toggle";
            try {
                HttpWebRequest req = (HttpWebRequest)WebRequest.Create(tu);
                req.Method = "POST"; req.Timeout = 12000; req.ReadWriteTimeout = 12000; req.Proxy = null;
                req.ContentType = "application/x-www-form-urlencoded";
                req.Headers["X-Agent-Lights-Token"] = token;
                byte[] data = Encoding.ASCII.GetBytes("id=" + Uri.EscapeDataString(id) + "&action=" + Uri.EscapeDataString(action));
                req.ContentLength = data.Length;
                using (Stream s = GetRequestStreamBounded(req, 2500)) s.Write(data, 0, data.Length);
                using (WebResponse r = GetResponseBounded(req, 12000)) { }
                MarkUrlGood(u);
                return null;
            } catch (WebException e) {
                HttpWebResponse hr = e.Response as HttpWebResponse;
                if (hr != null) {
                    string body = "";
                    try { using (StreamReader sr = new StreamReader(hr.GetResponseStream())) body = sr.ReadToEnd(); } catch { }
                    Match m = Regex.Match(body, "\"error\"\\s*:\\s*\"([^\"]*)\"");
                    return m.Success ? m.Groups[1].Value : "HTTP " + (int)hr.StatusCode;
                }
                MarkUrlDead(u);
                last = e.Message;
            } catch (Exception e) { MarkUrlDead(u); last = e.Message; }
        }
        return last;
    }

    // ---------- terminal window (show/hide, transparency, scale) ----------
    static HashSet<IntPtr> TerminalWindows() {
        HashSet<IntPtr> set = new HashSet<IntPtr>();
        EnumWindows(delegate (IntPtr h, IntPtr p) {
            StringBuilder cls = new StringBuilder(64);
            GetClassName(h, cls, 64);
            if (cls.ToString() == WtClass && (IsWindowVisible(h) || IsIconic(h))) set.Add(h);
            return true;
        }, IntPtr.Zero);
        return set;
    }

    IntPtr EnsureTerminal() {
        if (term != IntPtr.Zero && IsWindow(term)) return term;
        IntPtr foundWt = IntPtr.Zero;
        IntPtr foundCon = IntPtr.Zero;
        EnumWindows(delegate (IntPtr h, IntPtr p) {
            if (h == Handle) return true;
            StringBuilder cls = new StringBuilder(64);
            GetClassName(h, cls, 64);
            string c = cls.ToString();
            if (c == WtClass && (IsWindowVisible(h) || IsIconic(h))) {
                foundWt = h;
                return false;   // topmost Windows Terminal window in z-order
            }
            if (foundCon == IntPtr.Zero && c == "ConsoleWindowClass" && IsWindowVisible(h)) {
                foundCon = h;   // fallback: visible PowerShell / Console window
            }
            return true;
        }, IntPtr.Zero);
        if (foundWt != IntPtr.Zero) term = foundWt;
        else if (foundCon != IntPtr.Zero) term = foundCon;
        return term;
    }

    void ApplyTerminalOpacity() {
        if (term == IntPtr.Zero || !IsWindow(term)) return;
        try {
            int ex = GetWindowLong(term, GWL_EXSTYLE);
            if (termOpacity < 100) {
                if ((ex & WS_EX_LAYERED) == 0) SetWindowLong(term, GWL_EXSTYLE, ex | WS_EX_LAYERED);
                byte a = (byte)Clamp((int)Math.Round(termOpacity * 2.55), 35, 255);
                SetLayeredWindowAttributes(term, 0, a, LWA_ALPHA);
            } else if ((ex & WS_EX_LAYERED) != 0) {
                SetLayeredWindowAttributes(term, 0, 255, LWA_ALPHA);
                SetWindowLong(term, GWL_EXSTYLE, ex & ~WS_EX_LAYERED);
            }
        } catch (Exception e) { Log("terminal opacity: " + e.Message); }
    }

    void ApplyTerminalScale() {
        if (term == IntPtr.Zero || !IsWindow(term) || termScale <= 0) return;
        try {
            if (IsIconic(term)) ShowWindow(term, 4);   // SW_SHOWNOACTIVATE
            if (IsZoomed(term)) ShowWindow(term, 9);   // SW_RESTORE so we can scale it
            Rectangle wa = Screen.FromHandle(term).WorkingArea;
            int newW = Math.Max(360, (int)Math.Round(wa.Width * (termScale / 100.0)));
            int newH = Math.Max(220, (int)Math.Round(wa.Height * (termScale / 100.0)));
            RECT tr;
            int x = wa.Left + (wa.Width - newW) / 2;
            int y = wa.Top + (wa.Height - newH) / 2;
            if (GetWindowRect(term, out tr)) {
                int cx = (tr.Left + tr.Right) / 2;
                int cy = (tr.Top + tr.Bottom) / 2;
                x = Clamp(cx - newW / 2, wa.Left, wa.Right - newW);
                y = Clamp(cy - newH / 2, wa.Top, wa.Bottom - newH);
            }
            SetWindowPos(term, IntPtr.Zero, x, y, newW, newH, SWP_NOZORDER | SWP_NOACTIVATE | SWP_SHOWWINDOW);
        } catch (Exception e) { Log("terminal scale: " + e.Message); }
    }

    // Click = show the terminal on top WITHOUT taking the keyboard. Many games (and some players) mute or pause
    // themselves the moment another window gets focus, so the window you were in keeps it, and keeps its sound.
    // Click into the terminal to type. Click the pill again = tuck it away, and the keyboard goes back.
    void Toggle() {
        try {
            IntPtr fg = GetForegroundWindow();
            if (EnsureTerminal() != IntPtr.Zero) {
                if (Showing(fg)) Tuck(fg); else Peek(fg);
            } else {
                Remember(fg);
                Launch("");
            }
        } catch (Exception e) {
            Say("Could not open Windows Terminal: " + e.Message);
        }
    }

    void CloseTerminalWindow() {
        if (EnsureTerminal() == IntPtr.Zero) return;
        bool wasFg = GetForegroundWindow() == term;
        PostMessage(term, WM_CLOSE, IntPtr.Zero, IntPtr.Zero);
        if (wasFg) GiveBack();
    }

    void Remember(IntPtr fg) { if (fg != IntPtr.Zero && fg != term && fg != Handle) app = fg; }

    bool Showing(IntPtr fg) {
        if (IsIconic(term) || !IsWindowVisible(term)) return false;
        return fg == IntPtr.Zero || fg == term || Above(term, fg);
    }

    static bool Above(IntPtr a, IntPtr b) {
        IntPtr h = b;
        for (int i = 0; i < 5000; i++) {
            h = GetWindow(h, 3);   // GW_HWNDPREV: the window just above
            if (h == IntPtr.Zero) return false;
            if (h == a) return true;
        }
        return false;
    }

    void Peek(IntPtr fg) {
        Remember(fg);
        ApplyTerminalOpacity();
        if (IsIconic(term)) ShowWindow(term, 4);   // SW_SHOWNOACTIVATE
        SetWindowPos(term, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
        SetWindowPos(term, HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
    }

    void Tuck(IntPtr fg) {
        bool typing = fg == term;
        if (IsZoomed(term)) {
            if (typing) GiveBack();
            SetWindowPos(term, HWND_BOTTOM, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
            if (typing && GetForegroundWindow() == term) ShowWindow(term, 6);
        } else if (typing) {
            ShowWindow(term, 6);   // SW_MINIMIZE
            GiveBack();
        } else {
            ShowWindow(term, 7);   // SW_SHOWMINNOACTIVE: your game keeps the keyboard
        }
    }

    void GiveBack() { GiveBack(app); }
    void GiveBack(IntPtr w) {
        if (w == IntPtr.Zero || w == Handle || !IsWindow(w) || GetForegroundWindow() == w) return;
        if (IsIconic(w)) ShowWindow(w, 9);
        SetForegroundWindow(w);
        if (GetForegroundWindow() != w) SwitchToThisWindow(w, true);
    }

    void Say(string text) {
        IntPtr fg = GetForegroundWindow();
        Log("message: " + text.Replace("\n", " "));
        MessageBox.Show(this, text, "Agent Lights");
        GiveBack(fg);
    }

    void NewTab() {
        Remember(GetForegroundWindow());
        try {
            if (term != IntPtr.Zero && IsWindow(term)) {
                Process.Start("wt.exe", "-w " + WinName + " new-tab" + ProfileArg());
            } else {
                Launch("");
            }
        } catch (Exception e) {
            Say("Could not open Windows Terminal: " + e.Message);
        }
    }

    string ProfileArg() { return profile.Length > 0 ? " -p \"" + profile + "\"" : ""; }

    void Bring(IntPtr h) {
        if (IsIconic(h)) ShowWindow(h, 9);
        SetForegroundWindow(h);
        if (GetForegroundWindow() != h) SwitchToThisWindow(h, true);
    }

    void Launch(string extra) {
        before = TerminalWindows();
        Process.Start("wt.exe", "-w " + WinName + " new-tab" + ProfileArg() + extra);
        adoptTicks = 0;
        adoptTimer.Start();
    }

    void AdoptNewWindow() {
        if (IsDisposed) return;
        adoptTicks++;
        foreach (IntPtr h in TerminalWindows()) {
            if (!before.Contains(h)) {
                term = h;
                adoptTimer.Stop();
                ApplyTerminalOpacity();
                if (termScale > 0) ApplyTerminalScale();
                return;
            }
        }
        if (adoptTicks >= 15) {
            adoptTimer.Stop();
            IntPtr fg = GetForegroundWindow();
            StringBuilder cls = new StringBuilder(64);
            GetClassName(fg, cls, 64);
            if (cls.ToString() == WtClass) {
                term = fg;
                ApplyTerminalOpacity();
                if (termScale > 0) ApplyTerminalScale();
            }
        }
    }
}
'@
} catch {
    # the pill runs in a hidden window, so say it out loud instead of vanishing
    $startErr = $_
    Write-PillLog ("could not start: " + ($startErr | Out-String).Trim())
    try {
        Add-Type -AssemblyName System.Windows.Forms
        [void][System.Windows.Forms.MessageBox]::Show("Agent Lights could not start:`n`n" + $startErr.Exception.Message +
            "`n`nDetails: $logFile", "Agent Lights")
    } catch { }
    exit 1
}

[AgentLightsPill]::Version = $PillVersion
[AgentLightsPill]::Guard()
[AgentLightsPill]::Log("start v$PillVersion (pid $PID): " + @($urls).Count + " address(es) [$StatusUrls], token " +
    $(if ($Token) { "set" } else { "MISSING" }) + ", ssh " + $(if ($SshHost) { $SshHost } else { "not set" }))
[System.Windows.Forms.Application]::EnableVisualStyles()
# an error inside the pill is logged and it carries on; if the window itself goes down, it comes back
for ($i = 1; $i -le 20; $i++) {
    try {
        [System.Windows.Forms.Application]::Run((New-Object AgentLightsPill($StatusUrls, $Token, $TermProfile, $SshHost, $OpenCmd)))
        [AgentLightsPill]::Log("closed (Exit overlay or Windows sign-out)")
        break
    } catch {
        [AgentLightsPill]::Log("stopped ($i of 20), starting again in 5 s: " + ($_.Exception | Out-String).Trim())
        Start-Sleep -Seconds 5
    }
}
