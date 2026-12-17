using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;
using Microsoft.Win32;

[assembly: AssemblyTitle("Bridge Setup")]
[assembly: AssemblyProduct("Bridge")]
[assembly: AssemblyDescription("Bridge Windows Installer")]
[assembly: AssemblyVersion("0.1.0.0")]
[assembly: AssemblyFileVersion("0.1.0.0")]
[assembly: AssemblyInformationalVersion("0.1.0")]

namespace BridgeSetup
{
    internal static class Program
    {
        internal const string AppName = "Bridge";
        internal const string AppVersion = "0.1.0";
        internal const string UninstallSubKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\Bridge";
        internal static readonly Color Navy = Color.FromArgb(226, 241, 252);
        internal static readonly Color Accent = Color.FromArgb(188, 236, 228);

        [STAThread]
        private static void Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            if (args.Length > 0 && String.Equals(args[0], "/uninstall", StringComparison.OrdinalIgnoreCase))
            {
                Uninstall();
                return;
            }
            if (args.Length > 0 && String.Equals(args[0], "/update", StringComparison.OrdinalIgnoreCase))
            {
                string folder = args.Length > 1 ? args[1] : String.Empty;
                int waitPid = 0;
                for (int i = 2; i + 1 < args.Length; i++)
                {
                    if (String.Equals(args[i], "/waitpid", StringComparison.OrdinalIgnoreCase))
                        Int32.TryParse(args[i + 1], out waitPid);
                }
                ApplyUpdate(folder, waitPid);
                return;
            }
            Application.Run(new InstallerForm());
        }

        internal static string DefaultInstallDirectory()
        {
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", AppName);
        }

        private static void ExtractPayload(string destination)
        {
            string resourceName = Assembly.GetExecutingAssembly().GetManifestResourceNames()
                .FirstOrDefault(delegate(string name) { return name.EndsWith("BridgePayload.zip", StringComparison.OrdinalIgnoreCase); });
            if (String.IsNullOrEmpty(resourceName)) throw new InvalidDataException("インストール用ファイルを読み込めません。");
            string root = Path.GetFullPath(destination).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar) + Path.DirectorySeparatorChar;
            using (Stream stream = Assembly.GetExecutingAssembly().GetManifestResourceStream(resourceName))
            using (ZipArchive archive = new ZipArchive(stream, ZipArchiveMode.Read))
            {
                foreach (ZipArchiveEntry entry in archive.Entries)
                {
                    string relative = entry.FullName.Replace('/', Path.DirectorySeparatorChar).Replace('\\', Path.DirectorySeparatorChar);
                    string target = Path.GetFullPath(Path.Combine(root, relative));
                    if (!target.StartsWith(root, StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException("インストール用ファイルのパスが無効です。");
                    if (entry.FullName.EndsWith("/", StringComparison.Ordinal) || entry.FullName.EndsWith("\\", StringComparison.Ordinal))
                    {
                        Directory.CreateDirectory(target);
                        continue;
                    }
                    string parent = Path.GetDirectoryName(target);
                    if (!Directory.Exists(parent)) Directory.CreateDirectory(parent);
                    using (Stream input = entry.Open())
                    using (FileStream output = new FileStream(target, FileMode.Create, FileAccess.Write, FileShare.None))
                        input.CopyTo(output);
                }
            }
        }

        private static void RemoveLegacyFiles(string destination)
        {
            foreach (string name in new string[] { "Bridge.cmd", "Bridge.ps1", "README.md" })
            {
                try { string path = Path.Combine(destination, name); if (File.Exists(path)) File.Delete(path); } catch { }
            }
        }

        internal static void InstallPackage(string destination, bool createDesktopShortcut)
        {
            if (Directory.Exists(destination) && Directory.GetFileSystemEntries(destination).Length > 0 && !File.Exists(Path.Combine(destination, "Bridge.cmd")) && !File.Exists(Path.Combine(destination, "Bridge.exe")))
                throw new IOException("選択したフォルダーには別のファイルがあります。空のフォルダーを選ぶか、Bridgeのインストール先を指定してください。");
            Directory.CreateDirectory(destination);
            ExtractPayload(destination);
            RemoveLegacyFiles(destination);
            string setupTarget = Path.Combine(destination, "BridgeSetup.exe");
            string currentExe = Path.GetFullPath(Application.ExecutablePath);
            if (!String.Equals(currentExe, Path.GetFullPath(setupTarget), StringComparison.OrdinalIgnoreCase))
                File.Copy(currentExe, setupTarget, true);
            CreateShortcut(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs), AppName, AppName + ".lnk"), destination);
            if (createDesktopShortcut)
                CreateShortcut(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory), AppName + ".lnk"), destination);
            RegisterInstallation(destination);
        }

        private static void CreateShortcut(string shortcutPath, string installDirectory)
        {
            string folder = Path.GetDirectoryName(shortcutPath);
            if (!Directory.Exists(folder)) Directory.CreateDirectory(folder);
            Type shellType = Type.GetTypeFromProgID("WScript.Shell");
            if (shellType == null) throw new InvalidOperationException("Windowsのショートカット機能を利用できません。");
            object shell = Activator.CreateInstance(shellType);
            object shortcut = null;
            try
            {
                shortcut = shellType.InvokeMember("CreateShortcut", BindingFlags.InvokeMethod, null, shell, new object[] { shortcutPath });
                Type type = shortcut.GetType();
                type.InvokeMember("TargetPath", BindingFlags.SetProperty, null, shortcut, new object[] { Path.Combine(installDirectory, "Bridge.exe") });
                type.InvokeMember("WorkingDirectory", BindingFlags.SetProperty, null, shortcut, new object[] { installDirectory });
                type.InvokeMember("Description", BindingFlags.SetProperty, null, shortcut, new object[] { "Androidの画面表示・操作" });
                type.InvokeMember("IconLocation", BindingFlags.SetProperty, null, shortcut, new object[] { Path.Combine(installDirectory, "Bridge.ico") + ",0" });
                type.InvokeMember("Save", BindingFlags.InvokeMethod, null, shortcut, null);
            }
            finally
            {
                if (shortcut != null && Marshal.IsComObject(shortcut)) Marshal.FinalReleaseComObject(shortcut);
                if (Marshal.IsComObject(shell)) Marshal.FinalReleaseComObject(shell);
            }
        }

        private static void RegisterInstallation(string destination)
        {
            using (RegistryKey key = Registry.CurrentUser.CreateSubKey(UninstallSubKey))
            {
                key.SetValue("DisplayName", AppName);
                key.SetValue("DisplayVersion", AppVersion);
                key.SetValue("InstallLocation", destination);
                key.SetValue("DisplayIcon", Path.Combine(destination, "Bridge.ico") + ",0");
                key.SetValue("UninstallString", "\"" + Path.Combine(destination, "BridgeSetup.exe") + "\" /uninstall");
                key.SetValue("NoModify", 1, RegistryValueKind.DWord);
                key.SetValue("NoRepair", 1, RegistryValueKind.DWord);
                key.SetValue("InstallDate", DateTime.Now.ToString("yyyyMMdd"));
                long total = 0;
                foreach (FileInfo file in new DirectoryInfo(destination).GetFiles("*", SearchOption.AllDirectories)) total += file.Length;
                key.SetValue("EstimatedSize", (int)Math.Min(Int32.MaxValue, total / 1024), RegistryValueKind.DWord);
            }
        }

        private static string RegisteredInstallDirectory()
        {
            using (RegistryKey key = Registry.CurrentUser.OpenSubKey(UninstallSubKey))
                return key == null ? null : Convert.ToString(key.GetValue("InstallLocation"));
        }

        private static void ApplyUpdate(string destination, int waitPid)
        {
            try
            {
                string registered = RegisteredInstallDirectory();
                if (String.IsNullOrWhiteSpace(registered) || !String.Equals(Path.GetFullPath(registered), Path.GetFullPath(destination), StringComparison.OrdinalIgnoreCase))
                    throw new InvalidOperationException("Bridgeのインストール先を確認できません。Windowsインストーラーからインストールした環境で更新してください。");
                if (!File.Exists(Path.Combine(destination, "Bridge.exe")) && !File.Exists(Path.Combine(destination, "Bridge.cmd"))) throw new DirectoryNotFoundException("Bridgeのインストール先が見つかりません。");
                using (Form progress = CreateProgressForm())
                {
                    progress.Show();
                    Application.DoEvents();
                    if (waitPid > 0) WaitForProcessExit(waitPid, progress);
                    ExtractPayload(destination);
                    RemoveLegacyFiles(destination);
                    string setupTarget = Path.Combine(destination, "BridgeSetup.exe");
                    if (!String.Equals(Path.GetFullPath(Application.ExecutablePath), Path.GetFullPath(setupTarget), StringComparison.OrdinalIgnoreCase))
                        File.Copy(Application.ExecutablePath, setupTarget, true);
                    RegisterInstallation(destination);
                    progress.Close();
                }
                DialogResult result = MessageBox.Show("Bridge バージョン " + AppVersion + " をインストールしました。Bridgeを起動しますか?", "Bridgeの更新完了", MessageBoxButtons.YesNo, MessageBoxIcon.Information);
                if (result == DialogResult.Yes) StartBridge(destination);
            }
            catch (Exception ex)
            {
                MessageBox.Show("更新を適用できませんでした。\r\n\r\n" + ex.Message, "Bridgeの更新", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        private static Form CreateProgressForm()
        {
            Form form = new Form();
            form.Text = "Bridgeを更新しています";
            form.StartPosition = FormStartPosition.CenterScreen;
            form.FormBorderStyle = FormBorderStyle.FixedDialog;
            form.MaximizeBox = false;
            form.MinimizeBox = false;
            form.ShowInTaskbar = true;
            form.ClientSize = new Size(440, 126);
            Label label = new Label();
            label.Text = "更新ファイルを適用しています。しばらくお待ちください。";
            label.Location = new Point(24, 24);
            label.Size = new Size(392, 28);
            label.Font = new Font("Segoe UI", 10, FontStyle.Regular);
            form.Controls.Add(label);
            ProgressBar bar = new ProgressBar();
            bar.Location = new Point(24, 68);
            bar.Size = new Size(392, 18);
            bar.Style = ProgressBarStyle.Marquee;
            bar.MarqueeAnimationSpeed = 28;
            form.Controls.Add(bar);
            return form;
        }

        private static void WaitForProcessExit(int pid, Form progress)
        {
            DateTime deadline = DateTime.Now.AddSeconds(35);
            while (DateTime.Now < deadline)
            {
                try
                {
                    using (Process process = Process.GetProcessById(pid))
                    {
                        if (process.WaitForExit(250)) return;
                    }
                }
                catch (ArgumentException) { return; }
                Application.DoEvents();
            }
            throw new TimeoutException("Bridgeを終了できませんでした。もう一度更新を実行してください。");
        }

        internal static void StartBridge(string destination)
        {
            Process.Start(new ProcessStartInfo(Path.Combine(destination, "Bridge.exe")) { WorkingDirectory = destination, UseShellExecute = true });
        }

        private static void Uninstall()
        {
            string destination = Path.GetDirectoryName(Application.ExecutablePath);
            DialogResult answer = MessageBox.Show("Bridgeをアンインストールしますか?\r\n設定・ログ・最近の接続先はユーザーデータとして保持されます。", "Bridgeのアンインストール", MessageBoxButtons.YesNo, MessageBoxIcon.Question);
            if (answer != DialogResult.Yes) return;
            try
            {
                string desktop = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory), AppName + ".lnk");
                string startMenu = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs), AppName);
                string scriptPath = Path.Combine(Path.GetTempPath(), "Bridge-Uninstall-" + Guid.NewGuid().ToString("N") + ".ps1");
                StringBuilder script = new StringBuilder();
                script.AppendLine("$ErrorActionPreference = 'SilentlyContinue'");
                script.AppendLine("Start-Sleep -Seconds 2");
                script.AppendLine("Remove-Item -LiteralPath " + PsQuote(desktop) + " -Force");
                script.AppendLine("Remove-Item -LiteralPath " + PsQuote(startMenu) + " -Recurse -Force");
                script.AppendLine("Remove-Item -LiteralPath " + PsQuote("HKCU:\\" + UninstallSubKey) + " -Recurse -Force");
                script.AppendLine("Remove-Item -LiteralPath " + PsQuote(destination) + " -Recurse -Force");
                script.AppendLine("Remove-Item -LiteralPath $MyInvocation.MyCommand.Path -Force");
                File.WriteAllText(scriptPath, script.ToString(), new UTF8Encoding(true));
                Process.Start(new ProcessStartInfo("powershell.exe", "-NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File \"" + scriptPath + "\"") { CreateNoWindow = true, UseShellExecute = false, WindowStyle = ProcessWindowStyle.Hidden });
                MessageBox.Show("アンインストールを開始しました。", "Bridge", MessageBoxButtons.OK, MessageBoxIcon.Information);
            }
            catch (Exception ex)
            {
                MessageBox.Show("アンインストールを開始できませんでした。\r\n\r\n" + ex.Message, "Bridge", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        private static string PsQuote(string value)
        {
            return "'" + value.Replace("'", "''") + "'";
        }
    }

    internal sealed class InstallerForm : Form
    {
        private readonly TextBox pathBox;
        private readonly CheckBox desktopCheck;
        private readonly CheckBox launchCheck;
        private readonly Button installButton;
        private readonly Button cancelButton;
        private readonly ProgressBar progressBar;
        private readonly Label statusLabel;
        private readonly BackgroundWorker worker;

        internal InstallerForm()
        {
            Text = "Bridge セットアップ";
            StartPosition = FormStartPosition.CenterScreen;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            MinimizeBox = false;
            ClientSize = new Size(640, 520);
            Font = new Font("Segoe UI", 9, FontStyle.Regular);
            BackColor = Color.White;
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

            Panel header = new Panel();
            header.Location = new Point(0, 0);
            header.Size = new Size(640, 118);
            header.BackColor = Program.Navy;
            Controls.Add(header);

            Label title = new Label();
            title.Text = "Bridge";
            title.Location = new Point(30, 20);
            title.Size = new Size(360, 42);
            title.Font = new Font("Segoe UI", 24, FontStyle.Bold);
            title.ForeColor = Color.FromArgb(32, 54, 78);
            header.Controls.Add(title);

            Label subtitle = new Label();
            subtitle.Text = "Androidの画面表示・操作をワイヤレスで";
            subtitle.Location = new Point(34, 68);
            subtitle.Size = new Size(420, 26);
            subtitle.Font = new Font("Segoe UI", 10, FontStyle.Regular);
            subtitle.ForeColor = Color.FromArgb(91, 115, 140);
            header.Controls.Add(subtitle);

            Label version = new Label();
            version.Text = "バージョン " + Program.AppVersion;
            version.TextAlign = ContentAlignment.MiddleRight;
            version.Location = new Point(465, 26);
            version.Size = new Size(145, 28);
            version.ForeColor = Color.FromArgb(91, 115, 140);
            header.Controls.Add(version);

            Label intro = new Label();
            intro.Text = "BridgeをこのPCにインストールします。スタートメニューからいつでも起動できます。";
            intro.Location = new Point(30, 139);
            intro.Size = new Size(580, 38);
            intro.Font = new Font("Segoe UI", 10, FontStyle.Regular);
            Controls.Add(intro);

            Label pathLabel = new Label();
            pathLabel.Text = "インストール先（現在のユーザー）";
            pathLabel.Location = new Point(30, 194);
            pathLabel.Size = new Size(300, 22);
            pathLabel.Font = new Font("Segoe UI", 9, FontStyle.Bold);
            Controls.Add(pathLabel);

            pathBox = new TextBox();
            pathBox.Text = Program.DefaultInstallDirectory();
            pathBox.Location = new Point(30, 220);
            pathBox.Size = new Size(462, 26);
            pathBox.Font = new Font("Segoe UI", 9, FontStyle.Regular);
            Controls.Add(pathBox);

            Button browseButton = new Button();
            browseButton.Text = "参照...";
            browseButton.Location = new Point(505, 218);
            browseButton.Size = new Size(105, 30);
            browseButton.Click += delegate
            {
                using (FolderBrowserDialog dialog = new FolderBrowserDialog())
                {
                    dialog.Description = "Bridgeのインストール先を選択してください。";
                    dialog.SelectedPath = Directory.Exists(pathBox.Text) ? pathBox.Text : Path.GetDirectoryName(pathBox.Text);
                    if (dialog.ShowDialog(this) == DialogResult.OK) pathBox.Text = dialog.SelectedPath;
                }
            };
            Controls.Add(browseButton);

            desktopCheck = new CheckBox();
            desktopCheck.Text = "デスクトップにショートカットを作成する";
            desktopCheck.Checked = true;
            desktopCheck.Location = new Point(30, 268);
            desktopCheck.Size = new Size(400, 24);
            Controls.Add(desktopCheck);

            launchCheck = new CheckBox();
            launchCheck.Text = "インストール後にBridgeを起動する";
            launchCheck.Checked = true;
            launchCheck.Location = new Point(30, 298);
            launchCheck.Size = new Size(400, 24);
            Controls.Add(launchCheck);

            Label dataNote = new Label();
            dataNote.Text = "設定・ログはユーザー用データとして保存され、アプリの削除後も保持されます。\r\nライセンス文書はインストール後、アプリの「バージョン情報」から確認できます。";
            dataNote.Location = new Point(30, 346);
            dataNote.Size = new Size(580, 48);
            dataNote.ForeColor = Color.FromArgb(92, 108, 128);
            Controls.Add(dataNote);

            progressBar = new ProgressBar();
            progressBar.Location = new Point(30, 435);
            progressBar.Size = new Size(580, 16);
            progressBar.Style = ProgressBarStyle.Marquee;
            progressBar.MarqueeAnimationSpeed = 28;
            progressBar.Visible = false;
            Controls.Add(progressBar);

            statusLabel = new Label();
            statusLabel.Text = "インストール先を確認し、「インストール」を選んでください。";
            statusLabel.Location = new Point(30, 457);
            statusLabel.Size = new Size(580, 22);
            statusLabel.ForeColor = Color.FromArgb(92, 108, 128);
            Controls.Add(statusLabel);

            installButton = new Button();
            installButton.Text = "インストール";
            installButton.Location = new Point(366, 480);
            installButton.Size = new Size(116, 30);
            installButton.BackColor = Program.Accent;
            installButton.ForeColor = Color.FromArgb(32, 54, 78);
            installButton.FlatStyle = FlatStyle.Flat;
            installButton.FlatAppearance.BorderSize = 0;
            installButton.Click += InstallClicked;
            Controls.Add(installButton);

            cancelButton = new Button();
            cancelButton.Text = "キャンセル";
            cancelButton.Location = new Point(494, 480);
            cancelButton.Size = new Size(116, 30);
            cancelButton.Click += delegate { Close(); };
            Controls.Add(cancelButton);

            AcceptButton = installButton;
            CancelButton = cancelButton;
            worker = new BackgroundWorker();
            worker.DoWork += WorkerDoWork;
            worker.RunWorkerCompleted += WorkerCompleted;
            FormClosing += InstallerFormClosing;
        }

        private void InstallClicked(object sender, EventArgs e)
        {
            string destination = pathBox.Text.Trim();
            if (String.IsNullOrWhiteSpace(destination))
            {
                MessageBox.Show(this, "インストール先を入力してください。", "Bridge", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            try { destination = Path.GetFullPath(destination); }
            catch
            {
                MessageBox.Show(this, "インストール先のパスを確認してください。", "Bridge", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            if ((File.Exists(Path.Combine(destination, "Bridge.cmd")) || File.Exists(Path.Combine(destination, "Bridge.exe"))) && MessageBox.Show(this, "既存のBridgeファイルを更新します。設定とログは保持されます。続けますか?", "Bridgeの更新", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes)
                return;
            pathBox.Text = destination;
            pathBox.Enabled = false;
            desktopCheck.Enabled = false;
            launchCheck.Enabled = false;
            installButton.Enabled = false;
            cancelButton.Enabled = false;
            progressBar.Visible = true;
            statusLabel.Text = "Bridgeをインストールしています...";
            worker.RunWorkerAsync(new InstallOptions(destination, desktopCheck.Checked));
        }

        private void WorkerDoWork(object sender, DoWorkEventArgs e)
        {
            InstallOptions options = (InstallOptions)e.Argument;
            Program.InstallPackage(options.Directory, options.DesktopShortcut);
            e.Result = options.Directory;
        }

        private void WorkerCompleted(object sender, RunWorkerCompletedEventArgs e)
        {
            progressBar.Visible = false;
            cancelButton.Enabled = true;
            cancelButton.Text = "閉じる";
            if (e.Error != null)
            {
                statusLabel.Text = "インストールできませんでした。";
                statusLabel.ForeColor = Color.FromArgb(160, 57, 65);
                installButton.Text = "再試行";
                installButton.Enabled = true;
                pathBox.Enabled = true;
                desktopCheck.Enabled = true;
                launchCheck.Enabled = true;
                MessageBox.Show(this, "インストールに失敗しました。\r\n\r\n" + e.Error.Message, "Bridgeのセットアップ", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return;
            }
            statusLabel.Text = "インストールが完了しました。";
            statusLabel.ForeColor = Color.FromArgb(14, 119, 103);
            installButton.Text = "完了";
            installButton.Click -= InstallClicked;
            installButton.Click += FinishClicked;
            installButton.Enabled = true;
            installButton.Location = cancelButton.Location;
            cancelButton.Visible = false;
            CancelButton = installButton;
            if (launchCheck.Checked)
            {
                try { Program.StartBridge(Convert.ToString(e.Result)); }
                catch (Exception ex) { MessageBox.Show(this, "Bridgeを起動できませんでした。\r\n\r\n" + ex.Message, "Bridge", MessageBoxButtons.OK, MessageBoxIcon.Warning); }
            }
        }

        private void FinishClicked(object sender, EventArgs e)
        {
            Close();
        }

        private void InstallerFormClosing(object sender, FormClosingEventArgs e)
        {
            if (worker.IsBusy)
            {
                e.Cancel = true;
                MessageBox.Show(this, "インストールが完了するまでお待ちください。", "Bridge", MessageBoxButtons.OK, MessageBoxIcon.Information);
            }
        }

        private sealed class InstallOptions
        {
            internal readonly string Directory;
            internal readonly bool DesktopShortcut;
            internal InstallOptions(string directory, bool desktopShortcut) { Directory = directory; DesktopShortcut = desktopShortcut; }
        }
    }
}
