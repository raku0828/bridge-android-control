param([switch]$OfflinePreview)

$script:AppVersion = '0.1.0'
$script:OfflinePreview = [bool]$OfflinePreview
$ErrorActionPreference = 'Continue'
try {
    Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
public static class BridgeDpiAwareness {
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern uint GetDpiForSystem();
}
'@ -ErrorAction Stop
    [void][BridgeDpiAwareness]::SetProcessDPIAware()
}
catch {}
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
$script:UiScale = 1.0
try {
    Add-Type -TypeDefinition @'
using System;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public static class BridgeWindowApi {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X; public int Y; }
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr hWnd, ref POINT point);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint flags);
}

public sealed class BridgeHintForm : Form {
    public BridgeHintForm() {
        FormBorderStyle = FormBorderStyle.None;
        StartPosition = FormStartPosition.Manual;
        ShowInTaskbar = false;
        TopMost = false;
        BackColor = Color.FromArgb(233, 247, 244);
        Opacity = 0.94;
        Size = new Size(294, 42);
        var label = new Label();
        label.Text = "PC→スマホへ貼り付け: Alt+V";
        label.ForeColor = Color.FromArgb(31, 48, 75);
        label.Font = new Font("Meiryo UI", 9, FontStyle.Bold);
        label.TextAlign = ContentAlignment.MiddleCenter;
        label.Dock = DockStyle.Fill;
        Controls.Add(label);
    }
    protected override bool ShowWithoutActivation { get { return true; } }
    protected override CreateParams CreateParams {
        get { CreateParams parameters = base.CreateParams; parameters.ExStyle |= 0x08000000 | 0x00000080 | 0x00000020; return parameters; }
    }
}
'@ -ReferencedAssemblies @([System.Windows.Forms.Form].Assembly.Location, [System.Drawing.Color].Assembly.Location) -ErrorAction Stop
    $systemDpi = [double][BridgeDpiAwareness]::GetDpiForSystem()
    if ($systemDpi -ge 96) { $script:UiScale = $systemDpi / 96.0 }
}
catch {}

$script:ToolDir = Join-Path $PSScriptRoot 'scrcpy'
if (-not (Test-Path -LiteralPath (Join-Path $script:ToolDir 'scrcpy.exe'))) {
    $script:ToolDir = Join-Path $PSScriptRoot 'Tools\scrcpy-v5.1\scrcpy-win64-v5.1'
}
$script:Adb = Join-Path $script:ToolDir 'adb.exe'
$script:Scrcpy = Join-Path $script:ToolDir 'scrcpy.exe'
$script:Netstat = Join-Path $env:WINDIR 'System32\netstat.exe'
$script:Busy = $false
$script:CurrentStage = '起動処理'
$script:FatalDialogActive = $false
$script:DiagnosticEndpoint = 'https://bridge-diagnostic-intake.raku0828.workers.dev/api/report'
$script:LastHadLink = $false
$script:AutoReconnectArmed = $false
$script:MissCount = 0
$script:LastReconnect = [datetime]::MinValue
$script:LastMdns = [datetime]::MinValue
$script:OwnScrcpyPid = 0
$script:OwnScrcpyEndpoint = ''
$script:CurrentEndpoint = ''
$script:LoadingSettings = $false
$script:RecentTransferDestinations = @('/sdcard/Download')
    $script:HintOverlay = $null
    $script:HintTimer = $null
    $script:HintEndpoint = ''
    $script:HintProcessId = 0
    $script:HintDeadline = [datetime]::MinValue
    $script:HintShown = $false
if ($script:OfflinePreview) {
    $script:LogDir = ''
    $script:LogFile = ''
    $script:RecentDevicePath = ''
    $script:SettingsPath = ''
    $script:DataDir = ''
}
else {
    $script:DataDir = Join-Path $env:LOCALAPPDATA 'Bridge'
    $script:LogDir = $script:DataDir
    $script:LogFile = Join-Path $script:LogDir 'Bridge.log'
    $script:RecentDevicePath = Join-Path $script:DataDir 'RecentDevice.json'
    $script:SettingsPath = Join-Path $script:DataDir 'Settings.json'
    if (Test-Path -LiteralPath $script:SettingsPath -PathType Leaf) {
        try {
            $initialSettings = [IO.File]::ReadAllText($script:SettingsPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($initialSettings.PSObject.Properties.Name -contains 'LogDirectory' -and [IO.Path]::IsPathRooted([string]$initialSettings.LogDirectory)) {
                $initialLogDir = [IO.Path]::GetFullPath([string]$initialSettings.LogDirectory)
                [void](New-Item -ItemType Directory -Path $initialLogDir -Force -ErrorAction Stop)
                $script:LogDir = $initialLogDir
                $script:LogFile = Join-Path $script:LogDir 'Bridge.log'
            }
        }
        catch {
            $script:LogDir = $script:DataDir
            $script:LogFile = Join-Path $script:LogDir 'Bridge.log'
        }
    }
}
$script:RecentDevice = $null
$script:SelectedDeviceName = ''
$script:SelectedDeviceIp = ''
$script:RecentDeviceLabel = $null
$script:DiagnosticButton = $null
$script:PairingButton = $null
$script:TransferButton = $null
$script:TransferProgress = $null
$script:VideoModeCombo = $null
$script:ClipboardSync = $null
$script:AutoVideoCache = @{}

$script:LastAdbStateCheck = [datetime]::MinValue
$script:AdbStateCachedText = '未接続'
$script:AdbStateCachedKind = 'info'
if (-not $script:OfflinePreview) { try { [void](New-Item -ItemType Directory -Path $script:LogDir -Force -ErrorAction Stop) } catch {} }

if (-not (Test-Path -LiteralPath $script:Adb) -or -not (Test-Path -LiteralPath $script:Scrcpy)) {
    [System.Windows.Forms.MessageBox]::Show('同梱の接続ファイルが見つかりません。Bridgeフォルダーを確認してください。', 'Bridge', 'OK', 'Error') | Out-Null
    exit 1
}

function Test-IPv4([string]$Address) {
    if ([string]::IsNullOrWhiteSpace($Address) -or $Address.Trim() -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { return $false }
    $parsed = $null
    if (-not [System.Net.IPAddress]::TryParse($Address.Trim(), [ref]$parsed)) { return $false }
    if ($parsed.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { return $false }
    $octets = @($parsed.GetAddressBytes())
    if ($octets[0] -eq 0 -or $octets[0] -eq 127 -or $octets[0] -ge 224) { return $false }
    return $true
}

function Select-AndroidEndpoint([object[]]$Targets) {
    if ($Targets.Count -eq 1) { return $Targets[0] }
    $onlineTargets = @($Targets | Where-Object { $_.Online })
    if ($onlineTargets.Count -eq 1) { return $onlineTargets[0] }

    $picker = New-Object System.Windows.Forms.Form
    $picker.Text = '接続するAndroid端末を選択'
    $picker.StartPosition = 'CenterParent'
    $picker.FormBorderStyle = 'FixedDialog'
    $picker.ClientSize = New-Object System.Drawing.Size(460, 270)
    $picker.MaximizeBox = $false
    $picker.MinimizeBox = $false
    $label = New-Object System.Windows.Forms.Label
    $label.Text = '複数の接続先が見つかりました。IPと接続用ポートを確認してください。'
    $label.Location = New-Object System.Drawing.Point(14, 12)
    $label.Size = New-Object System.Drawing.Size(430, 24)
    $picker.Controls.Add($label)
    $list = New-Object System.Windows.Forms.ListBox
    $list.Location = New-Object System.Drawing.Point(14, 42)
    $list.Size = New-Object System.Drawing.Size(430, 170)
    $list.DisplayMember = 'Display'
    for ($i = 0; $i -lt $Targets.Count; $i++) {
        $target = $Targets[$i]
        $portText = if ([int]$target.Port -gt 0) { [string]$target.Port } else { 'ポート未検出' }
        $stateText = if ($target.Online) { '検出中' } else { 'オフライン' }
        [void]$list.Items.Add([pscustomobject]@{ Display = ('{0}  {1}:{2}  [{3}]  ({4})' -f $target.Name, $target.IP, $portText, $target.Source, $stateText); Index = $i })
    }
    $picker.Controls.Add($list)
    $okButton = New-Object System.Windows.Forms.Button
    $okButton.Text = '選択'
    $okButton.Location = New-Object System.Drawing.Point(258, 225)
    $okButton.Size = New-Object System.Drawing.Size(82, 30)
    $okButton.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $picker.Controls.Add($okButton)
    $cancelButton = New-Object System.Windows.Forms.Button
    $cancelButton.Text = 'キャンセル'
    $cancelButton.Location = New-Object System.Drawing.Point(352, 225)
    $cancelButton.Size = New-Object System.Drawing.Size(92, 30)
    $cancelButton.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $picker.Controls.Add($cancelButton)
    $picker.AcceptButton = $okButton
    $picker.CancelButton = $cancelButton
    if ($script:UiScale -gt 1.01) {
        $picker.ClientSize = [System.Drawing.Size]::new([int][Math]::Round(460 * $script:UiScale), [int][Math]::Round(270 * $script:UiScale))
        Scale-BridgeControlTree $picker $script:UiScale
    }
    $selected = $null
    if ($picker.ShowDialog($script:Form) -eq [System.Windows.Forms.DialogResult]::OK -and $list.SelectedIndex -ge 0) {
        $selected = $Targets[$list.SelectedItem.Index]
    }
    $picker.Dispose()
    return $selected
}

function Discover-AndroidEndpoint {
    if ($script:Busy) { return $false }
    if ($script:IpButton) { $script:IpButton.Enabled = $false }
    $script:Busy = $true
    try {
        Set-Status 'mDNS／既存ADBから接続先を検索中...' 'info'
        [System.Windows.Forms.Application]::DoEvents()
        $targets = @(Get-MdnsAndroidTargets)
        $targets += @(Get-ActiveAdbTargets)
        $targets = @($targets | Group-Object { '{0}:{1}' -f $_.IP, $_.Port } | ForEach-Object { $_.Group[0] })

        if ($targets.Count -eq 0) {
            Set-Status '端末が見つかりません。同じLANでAndroidの「ワイヤレスデバッグ」を有効にしてください。' 'warn'
            Write-Log 'mDNSまたは既存ADB接続からAndroid端末を検出できませんでした。'
            return $false
        }
        $selected = Select-AndroidEndpoint -Targets $targets
        if (-not $selected) {
            Set-Status '端末選択をキャンセルしました。' 'info'
            return $false
        }
        $previousIp = $script:IpBox.Text.Trim()
        $script:SelectedDeviceName = [string]$selected.Name
        $script:SelectedDeviceIp = [string]$selected.IP
        $script:IpBox.Text = $selected.IP
        $detectedPort = [int]$selected.Port
        if ($detectedPort -le 0) { $detectedPort = Get-ActiveAdbPort $selected.IP }
        if ($detectedPort -gt 0) {
            $script:PortBox.Text = [string]$detectedPort
        }
        elseif ($selected.IP -ne $previousIp) {
            $script:PortBox.Clear()
        }
        if ($detectedPort -gt 0) {
            Set-Status ('接続先を自動検出: {0}:{1} ({2})' -f $selected.IP, $detectedPort, $selected.Source) 'ok'
        }
        else {
            Set-Status ('IPを検出: {0} ({1})。接続用ポートは未検出です。' -f $selected.IP, $selected.Source) 'warn'
        }
        Write-Log ('Android接続先を{0}から検出: {1} / {2}:{3}' -f $selected.Source, $selected.Name, $selected.IP, $detectedPort)
        return $true
    }
    catch {
        $detail = $_.Exception.Message
        if ($detail -match '(?i)(access is denied|読み取りが拒否)') {
            Set-Status '自動検出できませんでした。接続中ADBがない場合は「管理者として起動」を試してください。' 'warn'
            Write-Log '端末一覧の読み取りが拒否されました。'
        }
        else {
            Set-Status ('接続先検出エラー: ' + $detail) 'error'
            Write-Log ('接続先検出エラー: ' + ($detail -replace '[\r\n]+', ' '))
        }
        return $false
    }
    finally {
        $script:Busy = $false
        if ($script:IpButton -and -not $script:IpButton.IsDisposed) { $script:IpButton.Enabled = $true }
    }
}

function Test-PortText([string]$Text) {
    $number = 0
    return ([int]::TryParse($Text, [ref]$number) -and $number -ge 1 -and $number -le 65535)
}

function Test-RemoteTcpPort([string]$Address, [int]$Port) {
    if ($script:OfflinePreview) { return $false }
    $client = $null
    $waitHandle = $null
    try {
        $client = New-Object System.Net.Sockets.TcpClient
        $async = $client.BeginConnect($Address, $Port, $null, $null)
        $waitHandle = $async.AsyncWaitHandle
        if (-not $waitHandle.WaitOne(700, $false)) { return $false }
        $client.EndConnect($async)
        return $client.Connected
    }
    catch { return $false }
    finally {
        if ($waitHandle) { $waitHandle.Dispose() }
        if ($client) { $client.Close() }
    }
}

function Set-Status([string]$Text, [string]$Kind = 'info') {
    if (-not $script:StatusLabel -or $script:StatusLabel.IsDisposed) { return }
    $script:StatusLabel.Text = $Text
    if ($Kind -eq 'error') { Write-Log ('ERROR: ' + $Text) }
    switch ($Kind) {
        'ok' { $script:StatusLabel.ForeColor = [System.Drawing.Color]::FromArgb(14, 119, 103); $script:StatusLabel.BackColor = [System.Drawing.Color]::FromArgb(226, 246, 241) }
        'error' { $script:StatusLabel.ForeColor = [System.Drawing.Color]::FromArgb(160, 57, 65); $script:StatusLabel.BackColor = [System.Drawing.Color]::FromArgb(252, 234, 235) }
        'warn' { $script:StatusLabel.ForeColor = [System.Drawing.Color]::FromArgb(148, 91, 16); $script:StatusLabel.BackColor = [System.Drawing.Color]::FromArgb(253, 245, 227) }
        default { $script:StatusLabel.ForeColor = [System.Drawing.Color]::FromArgb(59, 82, 110); $script:StatusLabel.BackColor = [System.Drawing.Color]::FromArgb(232, 238, 247) }
    }
}

function Set-Indicator([System.Windows.Forms.Label]$Label, [string]$Text, [string]$Kind = 'info') {
    if (-not $Label -or $Label.IsDisposed) { return }
    $previous = $Label.Text
    $Label.Text = $Text
    switch ($Kind) {
        'ok' { $Label.ForeColor = [System.Drawing.Color]::FromArgb(14, 119, 103) }
        'error' { $Label.ForeColor = [System.Drawing.Color]::FromArgb(160, 57, 65) }
        'warn' { $Label.ForeColor = [System.Drawing.Color]::FromArgb(148, 91, 16) }
        default { $Label.ForeColor = [System.Drawing.Color]::FromArgb(88, 105, 130) }
    }
    if ($previous -ne $Text -and -not [string]::IsNullOrWhiteSpace($previous)) {
        Write-Log (($Label.AccessibleName) + ': ' + $previous + ' → ' + $Text)
    }
}

function Write-Log([string]$Message) {
    $safeMessage = [string]$Message
    $safeMessage = [regex]::Replace($safeMessage, '(?i)(?<![0-9a-f:])(?:[0-9a-f]{0,4}:){2,7}(?:[0-9a-f]{0,4}|(?:\d{1,3}\.){3}\d{1,3})(?:%[a-z0-9_.-]+)?(?![0-9a-f:])', '[IPアドレス]')
    $safeMessage = [regex]::Replace($safeMessage, '(?i)(?<![\d.])(?:\d{1,3}\.){3}\d{1,3}(?::\d{1,5})?(?![\d.])', '[IPアドレス]')
    $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $safeMessage
    if (-not $script:OfflinePreview -and $script:LogFile) { try { Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 -ErrorAction Stop } catch {} }
    if ($script:LogBox -and -not $script:LogBox.IsDisposed) {
        $script:LogBox.AppendText($line + [Environment]::NewLine)
        if ($script:LogBox.Lines.Count -gt 120) {
            $script:LogBox.Text = (($script:LogBox.Lines | Select-Object -Last 100) -join [Environment]::NewLine) + [Environment]::NewLine
        }
        $script:LogBox.SelectionStart = $script:LogBox.TextLength
        $script:LogBox.ScrollToCaret()
    }
}

function Invoke-Adb([string[]]$Arguments) {
    if ($script:OfflinePreview) { return [pscustomobject]@{ ExitCode = 1; Text = 'オフラインプレビューではADBを実行しません。' } }
    $lines = @()
    $exitCode = 1
    try {
        $lines = @(& $script:Adb @Arguments 2>&1 | ForEach-Object { $_.ToString() })
        $exitCode = $LASTEXITCODE
    }
    catch {
        $lines = @($_.Exception.Message)
        $exitCode = 1
    }
    return [pscustomobject]@{ ExitCode = [int]$exitCode; Text = ($lines -join "`r`n") }
}

function Set-RecentDeviceLabel {
    if (-not $script:RecentDeviceLabel -or $script:RecentDeviceLabel.IsDisposed) { return }
    if ($script:RecentDevice) {
        $name = [string]$script:RecentDevice.Name
        if ([string]::IsNullOrWhiteSpace($name)) { $name = 'Android端末' }
        $script:RecentDeviceLabel.Text = ('最近の接続: {0}  |  {1}:{2}' -f $name, $script:RecentDevice.IP, $script:RecentDevice.Port)
    }
    else { $script:RecentDeviceLabel.Text = '最近の接続: なし' }
}

function Normalize-AndroidDirectory([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    $value = $Path.Trim().Replace('\', '/')
    if ($value -notmatch '^/(?:sdcard|storage/emulated/0)(?:/[\p{L}\p{N} ._-]+)*/?$') { return '' }
    $segments = @($value.Trim('/').Split('/'))
    if (@($segments | Where-Object { $_ -eq '.' -or $_ -eq '..' }).Count -gt 0) { return '' }
    if ($value -match '^/sdcard/?$' -or $value -match '^/storage/emulated/0/?$') { return '' }
    return $value.TrimEnd('/')
}

function Quote-AdbShellArgument([string]$Value) {
    $quote = [string][char]39
    $escapedQuote = $quote + [string][char]92 + $quote + $quote
    return ($quote + $Value.Replace($quote, $escapedQuote) + $quote)
}

function Save-BridgeSettings {
    if ($script:OfflinePreview -or [string]::IsNullOrWhiteSpace($script:SettingsPath)) { return $false }
    $destinations = New-Object 'System.Collections.Generic.List[string]'
    foreach ($candidate in @($script:RecentTransferDestinations)) {
        $normalized = Normalize-AndroidDirectory ([string]$candidate)
        if ($normalized -and -not $destinations.Contains($normalized)) { [void]$destinations.Add($normalized) }
        if ($destinations.Count -ge 8) { break }
    }
    if ($destinations.Count -eq 0) { [void]$destinations.Add('/sdcard/Download') }
    $settings = [pscustomobject]@{
        ClipboardSync = [bool]$script:ClipboardSync.Checked
        RecentTransferDestinations = @($destinations.ToArray())
        LogDirectory = [string]$script:LogDir
    }
    $temporaryPath = $script:SettingsPath + '.tmp'
    try {
        $json = ConvertTo-Json -InputObject $settings -Depth 4 -Compress
        [IO.File]::WriteAllText($temporaryPath, $json, (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $temporaryPath -Destination $script:SettingsPath -Force -ErrorAction Stop
        return $true
    }
    catch {
        try { if (Test-Path -LiteralPath $temporaryPath) { Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue } } catch {}
        Write-Log ('設定を保存できません: ' + ($_.Exception.Message -replace '[\r\n]+', ' '))
        return $false
    }
}

function Load-BridgeSettings {
    if ($script:OfflinePreview -or -not (Test-Path -LiteralPath $script:SettingsPath)) { return $false }
    $script:LoadingSettings = $true
    try {
        $stored = [IO.File]::ReadAllText($script:SettingsPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($stored.PSObject.Properties.Name -contains 'LogDirectory' -and [IO.Path]::IsPathRooted([string]$stored.LogDirectory)) {
            $storedLogDir = [IO.Path]::GetFullPath([string]$stored.LogDirectory)
            [void](New-Item -ItemType Directory -Path $storedLogDir -Force -ErrorAction Stop)
            $script:LogDir = $storedLogDir
            $script:LogFile = Join-Path $script:LogDir 'Bridge.log'
        }
        if ($stored.PSObject.Properties.Name -contains 'ClipboardSync' -and $null -ne $stored.ClipboardSync) {
            $script:ClipboardSync.Checked = [bool]$stored.ClipboardSync
        }
        if ($stored.PSObject.Properties.Name -contains 'RecentTransferDestinations') {
            $destinations = New-Object 'System.Collections.Generic.List[string]'
            foreach ($candidate in @($stored.RecentTransferDestinations)) {
                $normalized = Normalize-AndroidDirectory ([string]$candidate)
                if ($normalized -and -not $destinations.Contains($normalized)) { [void]$destinations.Add($normalized) }
                if ($destinations.Count -ge 8) { break }
            }
            if ($destinations.Count -gt 0) { $script:RecentTransferDestinations = @($destinations.ToArray()) }
        }
        return $true
    }
    catch {
        Write-Log '設定を読み込めません。既定の値で起動します。'
        return $false
    }
    finally { $script:LoadingSettings = $false }
}

function Change-BridgeLogDirectory {
    if ($script:OfflinePreview) { return }
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = 'ログファイルの保存先を選択してください。'
    $dialog.ShowNewFolderButton = $true
    if (Test-Path -LiteralPath $script:LogDir -PathType Container) { $dialog.SelectedPath = $script:LogDir }
    try {
        if ($dialog.ShowDialog($form) -ne [System.Windows.Forms.DialogResult]::OK) { return }
        $previousDirectory = $script:LogDir
        $previousFile = $script:LogFile
        $selectedDirectory = [IO.Path]::GetFullPath($dialog.SelectedPath)
        [void](New-Item -ItemType Directory -Path $selectedDirectory -Force -ErrorAction Stop)
        $script:LogDir = $selectedDirectory
        $script:LogFile = Join-Path $selectedDirectory 'Bridge.log'
        if (-not (Save-BridgeSettings)) {
            $script:LogDir = $previousDirectory
            $script:LogFile = $previousFile
            [System.Windows.Forms.MessageBox]::Show('設定を保存できませんでした。ログ保存先は変更されていません。', 'Bridge', 'OK', 'Error') | Out-Null
            return
        }
        Write-Log 'ログ保存先を変更しました。既存のログは移動していません。'
        [System.Windows.Forms.MessageBox]::Show('ログ保存先を変更しました。既存のログは移動せず、以降のログを新しい場所に保存します。', 'Bridge', 'OK', 'Information') | Out-Null
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show('ログ保存先を変更できませんでした。別のフォルダーを選んでください。', 'Bridge', 'OK', 'Error') | Out-Null
    }
    finally { $dialog.Dispose() }
}

function Add-RecentTransferDestination([string]$Destination) {
    $normalized = Normalize-AndroidDirectory $Destination
    if (-not $normalized) { return $false }
    $script:RecentTransferDestinations = @($normalized) + @($script:RecentTransferDestinations | Where-Object { $_ -ne $normalized } | Select-Object -First 7)
    return (Save-BridgeSettings)
}

function Save-RecentDevice([string]$Name, [string]$IP, [int]$Port) {
    if ($script:OfflinePreview) { return $false }
    if (-not (Test-IPv4 $IP) -or -not (Test-PortText ([string]$Port))) { return $false }
    if ([string]::IsNullOrWhiteSpace($Name)) { $Name = 'Android端末' }
    $record = [pscustomobject]@{ Name = $Name.Trim(); IP = $IP.Trim(); Port = $Port; LastUsed = (Get-Date).ToString('o') }
    try {
        $json = ConvertTo-Json -InputObject $record -Compress
        [IO.File]::WriteAllText($script:RecentDevicePath, $json, (New-Object System.Text.UTF8Encoding($false)))
        $script:RecentDevice = $record
        $script:SelectedDeviceName = $record.Name
        $script:SelectedDeviceIp = $record.IP
        Set-RecentDeviceLabel
        Write-Log ('最近の接続先を保存: {0} / {1}:{2}' -f $record.Name, $record.IP, $record.Port)
        return $true
    }
    catch {
        Write-Log ('最近の接続先を保存できません: ' + ($_.Exception.Message -replace '[\r\n]+', ' '))
        return $false
    }
}

function Load-RecentDevice {
    if ($script:OfflinePreview) { Set-RecentDeviceLabel; return $false }
    if (-not (Test-Path -LiteralPath $script:RecentDevicePath)) { Set-RecentDeviceLabel; return $false }
    try {
        $stored = [IO.File]::ReadAllText($script:RecentDevicePath, [Text.Encoding]::UTF8) | ConvertFrom-Json
        $ip = [string]$stored.IP
        $portText = [string]$stored.Port
        if (-not (Test-IPv4 $ip) -or -not (Test-PortText $portText)) { throw '保存済みIPまたはポートが無効です。' }
        $name = [string]$stored.Name
        if ([string]::IsNullOrWhiteSpace($name)) { $name = 'Android端末' }
        $script:RecentDevice = [pscustomobject]@{ Name = $name; IP = $ip; Port = [int]$portText; LastUsed = [string]$stored.LastUsed }
        $script:SelectedDeviceName = $name
        $script:SelectedDeviceIp = $ip
        $script:IpBox.Text = $ip
        $script:PortBox.Text = $portText
        Set-RecentDeviceLabel
        Write-Log ('保存済みの最近の接続先を復元: {0} / {1}:{2}' -f $name, $ip, $portText)
        return $true
    }
    catch {
        Write-Log ('最近の接続先を読み込めません: ' + ($_.Exception.Message -replace '[\r\n]+', ' '))
        Set-RecentDeviceLabel
        return $false
    }
}

function Get-AndroidModelName([string]$Endpoint, [string]$Fallback) {
    $model = Invoke-Adb -Arguments @('-s', $Endpoint, 'shell', 'getprop', 'ro.product.model')
    if ($model.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($model.Text)) { return ($model.Text -replace '[\r\n]+', ' ').Trim() }
    if (-not [string]::IsNullOrWhiteSpace($Fallback)) { return $Fallback.Trim() }
    return 'Android端末'
}

function Get-ActiveAdbPort([string]$IpAddress) {
    if ($script:OfflinePreview) { return 0 }
    if (-not (Test-IPv4 $IpAddress)) { return 0 }
    $pattern = '^\s*TCP\s+\S+\s+' + [regex]::Escape($IpAddress) + ':(?<port>\d+)\s+ESTABLISHED\s+(?<pid>\d+)\s*$'
    $lines = @(& $script:Netstat -ano -p tcp 2>$null)
    foreach ($line in $lines) {
        if ([string]$line -match $pattern) {
            $pidValue = [int]$matches['pid']
            $process = Get-Process -Id $pidValue -ErrorAction SilentlyContinue
            if ($process -and $process.ProcessName -ieq 'adb') { return [int]$matches['port'] }
        }
    }
    return 0
}

function Test-ScrcpyEndpointCommandLine([string]$CommandLine, [string]$Endpoint) {
    if ([string]::IsNullOrWhiteSpace($CommandLine) -or [string]::IsNullOrWhiteSpace($Endpoint)) { return $false }
    $escapedEndpoint = [regex]::Escape($Endpoint.Trim())
    $pattern = '(?i)(?:^|\s)(?:--serial|-s)(?:\s+|=)"?' + $escapedEndpoint + '"?(?=\s|$)'
    return [regex]::IsMatch($CommandLine, $pattern)
}

function Get-ScrcpyProcessesForEndpoint([string]$Endpoint) {
    if ($script:OfflinePreview -or [string]::IsNullOrWhiteSpace($Endpoint)) { return @() }
    $parts = $Endpoint -split ':', 2
    if ($parts.Count -ne 2 -or -not (Test-IPv4 $parts[0]) -or -not (Test-PortText $parts[1])) { return @() }
    $found = @()
    try {
        $instances = @(Get-CimInstance -ClassName Win32_Process -Filter "Name = 'scrcpy.exe'" -ErrorAction Stop)
        foreach ($instance in $instances) {
            if (-not (Test-ScrcpyEndpointCommandLine ([string]$instance.CommandLine) $Endpoint)) { continue }
            $process = Get-Process -Id ([int]$instance.ProcessId) -ErrorAction SilentlyContinue
            if ($process) { $found += $process }
        }
    }
    catch {
        if ($script:OwnScrcpyPid -gt 0 -and $script:OwnScrcpyEndpoint -eq $Endpoint) {
            $owned = Get-Process -Id $script:OwnScrcpyPid -ErrorAction SilentlyContinue
            if ($owned) { $found += $owned }
        }
    }
    if ($script:OwnScrcpyPid -gt 0 -and $script:OwnScrcpyEndpoint -eq $Endpoint) {
        $owned = Get-Process -Id $script:OwnScrcpyPid -ErrorAction SilentlyContinue
        if ($owned -and @($found | Where-Object { $_.Id -eq $owned.Id }).Count -eq 0) { $found += $owned }
    }
    return @($found | Sort-Object Id -Unique)
}

function Update-ConnectionIndicators {
    if ($script:OfflinePreview) { return }
    $ip = $script:IpBox.Text.Trim()
    $scrcpyProcesses = @(Get-ScrcpyProcessesForEndpoint ('{0}:{1}' -f $ip, $script:PortBox.Text.Trim()))
    if ($scrcpyProcesses.Count -gt 0) { Set-Indicator $script:ScrcpyStatusLabel '起動中' 'ok' }
    else { Set-Indicator $script:ScrcpyStatusLabel '停止中' 'info' }
    if (-not (Test-IPv4 $ip)) {
        Set-Indicator $script:TcpStatusLabel 'IPv4入力待ち' 'warn'
        $script:LastAdbStateCheck = [datetime]::MinValue
        $script:AdbStateCachedText = '未接続'
        $script:AdbStateCachedKind = 'info'
        Set-Indicator $script:AdbStatusLabel '未接続' 'info'
        return
    }
    $activePort = Get-ActiveAdbPort $ip
    if ($activePort -gt 0) {
        if ($script:PortBox.Text.Trim() -ne [string]$activePort) { $script:PortBox.Text = [string]$activePort }
        Set-Indicator $script:TcpStatusLabel '接続中' 'ok'
        $endpoint = '{0}:{1}' -f $ip, $activePort
        if (((Get-Date) - $script:LastAdbStateCheck).TotalSeconds -lt 8) {
            Set-Indicator $script:AdbStatusLabel $script:AdbStateCachedText $script:AdbStateCachedKind
            return
        }
        $script:LastAdbStateCheck = Get-Date
        $previousAdbState = $script:AdbStateCachedText
        $state = Invoke-Adb -Arguments @('-s', $endpoint, 'get-state')
        if ($state.ExitCode -eq 0 -and $state.Text.Trim() -eq 'device') {
            $script:AdbStateCachedText = 'device'
            $script:AdbStateCachedKind = 'ok'
        }
        elseif ($state.Text -match '(?i)offline') {
            $script:AdbStateCachedText = 'offline'
            $script:AdbStateCachedKind = 'warn'
        }
        elseif ($state.Text -match '(?i)unauthorized') {
            $script:AdbStateCachedText = '未承認'
            $script:AdbStateCachedKind = 'warn'
        }
        elseif ($state.Text -match '(?i)(could not read ok|cannot connect to daemon|access is denied|failed to start daemon)') {
            $script:AdbStateCachedText = 'ADBサーバー確認不可'
            $script:AdbStateCachedKind = 'warn'
            if ($previousAdbState -ne $script:AdbStateCachedText) { Write-Log ('ADBサーバー確認エラー: ' + ($state.Text -replace '[\r\n]+', ' ')) }
        }
        else {
            $script:AdbStateCachedText = '状態確認エラー'
            $script:AdbStateCachedKind = 'error'
            if ($state.Text -and $previousAdbState -ne $script:AdbStateCachedText) { Write-Log ('ADB状態確認エラー: ' + ($state.Text -replace '[\r\n]+', ' ')) }
        }
        Set-Indicator $script:AdbStatusLabel $script:AdbStateCachedText $script:AdbStateCachedKind
        return
    }
    $script:LastAdbStateCheck = [datetime]::MinValue
    $script:AdbStateCachedText = '未接続'
    $script:AdbStateCachedKind = 'info'
    Set-Indicator $script:AdbStatusLabel '未接続' 'info'
    $portText = $script:PortBox.Text.Trim()
    if (Test-PortText $portText) {
        if (Test-RemoteTcpPort $ip ([int]$portText)) { Set-Indicator $script:TcpStatusLabel '到達可能' 'ok' }
        else { Set-Indicator $script:TcpStatusLabel '未接続' 'warn' }
    }
    else { Set-Indicator $script:TcpStatusLabel 'ポート入力待ち' 'info' }
}

function Get-ActiveAdbTargets {
    if ($script:OfflinePreview) { return @() }
    $lines = @(& $script:Netstat -ano -p tcp 2>$null)
    $targets = @()
    foreach ($line in $lines) {
        if ([string]$line -match '^\s*TCP\s+\S+\s+(?<remote>\S+)\s+ESTABLISHED\s+(?<pid>\d+)\s*$') {
            $remote = [string]$matches['remote']
            $pidValue = [int]$matches['pid']
            if ($remote -match '^(?<ip>\d{1,3}(?:\.\d{1,3}){3}):(?<port>\d+)$') {
                $ip = [string]$matches['ip']
                $port = [int]$matches['port']
                if ((Test-IPv4 $ip) -and (Test-PortText ([string]$port))) {
                    $process = Get-Process -Id $pidValue -ErrorAction SilentlyContinue
                    if ($process -and $process.ProcessName -ieq 'adb') {
                        $targets += [pscustomobject]@{ Name = 'ADB接続中端末'; IP = $ip; Port = $port; Online = $true; Source = '既存ADB' }
                    }
                }
            }
        }
    }
    return @($targets | Group-Object { '{0}:{1}' -f $_.IP, $_.Port } | ForEach-Object { $_.Group[0] })
}

function ConvertFrom-AdbMdnsServices([string[]]$Lines) {
    $targets = @()
    foreach ($line in $Lines) {
        $text = [string]$line
        if ($text -notmatch '(?i)adb-tls-connect\._tcp') { continue }
        $endpointMatch = [regex]::Match($text, '(?<ip>\d{1,3}(?:\.\d{1,3}){3}):(?<port>\d+)')
        if (-not $endpointMatch.Success) { continue }
        $ip = [string]$endpointMatch.Groups['ip'].Value
        $portText = [string]$endpointMatch.Groups['port'].Value
        if (-not (Test-IPv4 $ip) -or -not (Test-PortText $portText)) { continue }
        $nameMatch = [regex]::Match($text, '(?i)(?<name>\S*adb-tls-connect\._tcp\.?)')
        $name = if ($nameMatch.Success) { $nameMatch.Groups['name'].Value.TrimEnd('.') } else { 'Android mDNS端末' }
        $targets += [pscustomobject]@{ Name = $name; IP = $ip; Port = [int]$portText; Online = $true; Source = 'mDNS' }
    }
    return @($targets | Group-Object { '{0}:{1}' -f $_.IP, $_.Port } | ForEach-Object { $_.Group[0] })
}

function Get-MdnsAndroidTargets {
    $result = Invoke-Adb -Arguments @('mdns', 'services')
    if ($result.ExitCode -ne 0) {
        if ($result.Text) { Write-Log ('mDNS検出: ' + ($result.Text -replace '[\r\n]+', ' ')) }
        return @()
    }
    return @(ConvertFrom-AdbMdnsServices -Lines ($result.Text -split "`r?`n"))
}

function Find-MdnsConnectPort([string]$IpAddress) {
    $result = Invoke-Adb -Arguments @('mdns', 'services')
    if ($result.ExitCode -ne 0) {
        if ($result.Text) { Write-Log ('mDNS検出: ' + ($result.Text -replace '[\r\n]+', ' ')) }
        return 0
    }
    foreach ($line in ($result.Text -split "`r?`n")) {
        if ($line -match 'adb-tls-connect\._tcp' -and $line -match '(?<ip>\d{1,3}(?:\.\d{1,3}){3}):(?<port>\d+)') {
            if ($matches['ip'] -eq $IpAddress) { return [int]$matches['port'] }
        }
    }
    return 0
}

function Hide-ClipboardHint {
    if ($script:HintTimer) { $script:HintTimer.Stop() }
    if ($script:HintOverlay -and -not $script:HintOverlay.IsDisposed) { $script:HintOverlay.Hide() }
}

function Update-ClipboardHintOverlay {
    if ($script:OfflinePreview -or -not $script:ClipboardSync -or -not $script:ClipboardSync.Checked -or (Get-Date) -ge $script:HintDeadline) {
        Hide-ClipboardHint
        return
    }
    $process = Get-Process -Id $script:HintProcessId -ErrorAction SilentlyContinue
    if (-not $process) { Hide-ClipboardHint; return }
    try {
        $process.Refresh()
        $handle = $process.MainWindowHandle
        if ($handle -eq [IntPtr]::Zero) { return }
        if ([BridgeWindowApi]::GetForegroundWindow() -ne $handle) {
            if ($script:HintOverlay.Visible) { $script:HintOverlay.Hide() }
            return
        }
        $rect = New-Object 'BridgeWindowApi+RECT'
        if (-not [BridgeWindowApi]::GetClientRect($handle, [ref]$rect)) { return }
        $point = New-Object 'BridgeWindowApi+POINT'
        $point.X = 14
        $point.Y = 14
        if (-not [BridgeWindowApi]::ClientToScreen($handle, [ref]$point)) { return }
        $script:HintOverlay.Location = [System.Drawing.Point]::new($point.X, $point.Y)
        if (-not $script:HintOverlay.Visible) { $script:HintOverlay.Show() }
        [void][BridgeWindowApi]::SetWindowPos($script:HintOverlay.Handle, $handle, $point.X, $point.Y, $script:HintOverlay.Width, $script:HintOverlay.Height, 0x0050)
        if (-not $script:HintShown) {
            $script:HintShown = $true
            $script:HintDeadline = (Get-Date).AddSeconds(12)
        }
    }
    catch { Hide-ClipboardHint }
}

function Show-ClipboardHint([string]$Endpoint, [int]$ProcessId = 0) {
    if ($script:OfflinePreview -or -not $script:ClipboardSync -or -not $script:ClipboardSync.Checked) { return }
    $script:HintEndpoint = $Endpoint
    $script:HintProcessId = $ProcessId
    if ($script:HintProcessId -le 0) {
        $found = @(Get-ScrcpyProcessesForEndpoint $Endpoint | Select-Object -First 1)
        if ($found.Count -gt 0) { $script:HintProcessId = [int]$found[0].Id }
    }
    if ($script:HintProcessId -le 0) { return }
    if (-not $script:HintOverlay -or $script:HintOverlay.IsDisposed) { $script:HintOverlay = New-Object BridgeHintForm }
    if (-not $script:HintTimer) {
        $script:HintTimer = New-Object System.Windows.Forms.Timer
        $script:HintTimer.Interval = 200
        $script:HintTimer.Add_Tick({ Update-ClipboardHintOverlay })
    }
    $script:HintDeadline = (Get-Date).AddSeconds(60)
    $script:HintShown = $false
    $script:HintOverlay.Hide()
    $script:HintTimer.Start()
}

function Start-ScrcpyForEndpoint([string]$Endpoint) {
    if ($script:OfflinePreview) { return $false }
    if ($script:OwnScrcpyPid -gt 0 -and $script:OwnScrcpyEndpoint -ne $Endpoint) { Stop-OwnScrcpy }
    $existing = @(Get-ScrcpyProcessesForEndpoint $Endpoint)
    if ($existing.Count -gt 0) {
        Write-Log ('画面表示は既に起動しています (PID ' + $existing[0].Id + ')。重複起動しません。')
        Show-ClipboardHint $Endpoint ([int]$existing[0].Id)
        return $true
    }
    try {
        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = $script:Scrcpy
        $profile = Get-VideoProfile $Endpoint
        $info.Arguments = '--serial ' + $Endpoint + ' --max-size ' + $profile.MaxSize + ' --max-fps ' + $profile.MaxFps + ' --video-bit-rate ' + $profile.BitRate + ' --no-audio --window-title "Android画面"'
        if ($script:ClipboardSync -and -not $script:ClipboardSync.Checked) { $info.Arguments += ' --no-clipboard-autosync' }
        $info.WorkingDirectory = $script:ToolDir
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $process = [System.Diagnostics.Process]::Start($info)
        if (-not $process) { throw '画面表示を起動できませんでした。' }
        $script:OwnScrcpyPid = $process.Id
        $script:OwnScrcpyEndpoint = $Endpoint
        Write-Log ('画質設定: ' + $profile.Name + ' / 最大' + $profile.MaxSize + 'px・' + $profile.MaxFps + 'fps・' + $profile.BitRate)
        Start-Sleep -Milliseconds 600
        $check = Get-Process -Id $process.Id -ErrorAction SilentlyContinue
        if ($check) {
            Write-Log ('画面表示を起動しました (PID ' + $process.Id + ')。')
            Show-ClipboardHint $Endpoint ([int]$process.Id)
            return $true
        }
        $script:OwnScrcpyPid = 0
        $script:OwnScrcpyEndpoint = ''
        Write-Log '画面表示がすぐに終了しました。ADB接続状態を確認してください。'
        return $false
    }
    catch {
        Write-Log ('画面表示の起動エラー: ' + $_.Exception.Message)
        return $false
    }
}

function Stop-OwnScrcpy {
    if ($script:OfflinePreview) { return }
    if ($script:OwnScrcpyPid -le 0) { return }
    $process = Get-Process -Id $script:OwnScrcpyPid -ErrorAction SilentlyContinue
    if ($process) {
        try {
            [void]$process.CloseMainWindow()
            if (-not $process.WaitForExit(2500)) { Stop-Process -Id $script:OwnScrcpyPid -Force -ErrorAction SilentlyContinue }
            Write-Log 'この画面から起動した表示を終了しました。'
        }
        catch { Write-Log ('画面表示の終了通知: ' + $_.Exception.Message) }
    }
    $script:OwnScrcpyPid = 0
    $script:OwnScrcpyEndpoint = ''
}

function Connect-AndLaunch([bool]$Automatic = $false) {
    if ($script:Busy) { return }
    $ip = $script:IpBox.Text.Trim()
    $portText = $script:PortBox.Text.Trim()
    if (-not (Test-IPv4 $ip)) {
        Set-Status '接続先の有効なIPv4アドレスを入力してください。' 'error'
        return
    }
    if (-not (Test-PortText $portText)) {
        $detected = Get-ActiveAdbPort $ip
        if ($detected -gt 0) { $portText = [string]$detected; $script:PortBox.Text = $portText }
    }
    if (-not (Test-PortText $portText)) {
        Set-Status 'Androidのワイヤレスデバッグに表示される接続用ポートを入力するか、「ポート検出」を押してください。' 'warn'
        return
    }
    $endpoint = '{0}:{1}' -f $ip, [int]$portText
    $script:CurrentEndpoint = $endpoint
    $script:AutoReconnectArmed = $true
    $script:Busy = $true
    $script:ConnectButton.Enabled = $false
    $script:PortButton.Enabled = $false
    try {
        Set-Status ('ADB接続中: ' + $endpoint) 'info'
        [System.Windows.Forms.Application]::DoEvents()
        $connect = Invoke-Adb -Arguments @('connect', $endpoint)
        if ($connect.Text) { Write-Log ('adb connect: ' + ($connect.Text -replace '[\r\n]+', ' ')) }
        if ($connect.ExitCode -ne 0 -or $connect.Text -match '(?i)(failed to connect|cannot connect|could not read ok|error:)') {
            if ($connect.Text -match '(?i)(could not read ok|cannot connect to daemon|access is denied)') {
                Set-Status 'PCのADBサーバーにアクセスできません。「管理者として起動」を試してください。' 'error'
            }
            else { Set-Status ('接続できません: ' + $endpoint + '。スマホの接続用ポートを確認してください。') 'error' }
            return
        }
        $state = Invoke-Adb -Arguments @('-s', $endpoint, 'get-state')
        if ($state.ExitCode -ne 0 -or $state.Text.Trim() -ne 'device') {
            $detail = $state.Text.Trim()
            if (-not $detail) { $detail = 'device状態を確認できません。' }
            Set-Status ('ADB状態: ' + $detail) 'warn'
            Write-Log ('ADB状態確認: ' + ($detail -replace '[\r\n]+', ' '))
            return
        }
        $script:LastHadLink = $true
        $script:MissCount = 0
        $script:CurrentEndpoint = $endpoint
        $script:PortBox.Text = [string]$portText
        $fallbackName = if ($script:SelectedDeviceIp -eq $ip) { $script:SelectedDeviceName } else { '' }
        $deviceName = Get-AndroidModelName $endpoint $fallbackName
        [void](Save-RecentDevice $deviceName $ip ([int]$portText))
        $started = Start-ScrcpyForEndpoint $endpoint
        if ($started) { Set-Status ('接続中: ' + $endpoint + '  /  画面表示中') 'ok' }
        else { Set-Status ('ADB接続中: ' + $endpoint + '  /  画面表示を確認してください。') 'warn' }
    }
    finally {
        $script:Busy = $false
        $script:ConnectButton.Enabled = $true
        $script:PortButton.Enabled = $true
    }
}

function Discover-Port {
    if ($script:Busy) { return }
    $script:Busy = $true
    try {
        $ip = $script:IpBox.Text.Trim()
        if (-not (Test-IPv4 $ip)) {
            Set-Status '先に接続先IPv4アドレスを入力してください。' 'error'
            return
        }
        $active = Get-ActiveAdbPort $ip
        if ($active -gt 0) {
            $script:PortBox.Text = [string]$active
            $script:CurrentEndpoint = '{0}:{1}' -f $ip, $active
            $script:LastHadLink = $true
            $script:AutoReconnectArmed = $true
            $script:MissCount = 0
            Set-Status ('既存ADB接続を検出: ' + $script:CurrentEndpoint) 'ok'
            Write-Log ('既存接続からポートを検出: ' + $active)
            return
        }
        Set-Status 'ADBワイヤレスデバッグサービスをmDNSで検索中...' 'info'
        [System.Windows.Forms.Application]::DoEvents()
        $port = Find-MdnsConnectPort $ip
        if ($port -gt 0) {
            $script:PortBox.Text = [string]$port
            Set-Status ('mDNSで接続ポートを検出: ' + $ip + ':' + $port) 'ok'
            Write-Log ('mDNSから接続ポートを検出: ' + $port)
        }
        else {
            Set-Status '検出できません。スマホの「ワイヤレスデバッグ > IPアドレスとポート」の接続用ポートを入力してください。' 'warn'
            Write-Log '接続ポートを自動検出できませんでした。手入力してください。'
        }
    }
    catch {
        $detail = $_.Exception.Message -replace '[\r\n]+', ' '
        Set-Status ('ポート検出エラー: ' + $detail) 'error'
        Write-Log ('ポート検出エラー: ' + $detail)
    }
    finally {
        $script:Busy = $false
    }
}

function Disconnect-Endpoint {
    if ($script:Busy) { return }
    $script:AutoReconnectArmed = $false
    Write-Log '手動切断: 自動再接続を停止しました。'
    $ip = $script:IpBox.Text.Trim()
    $portText = $script:PortBox.Text.Trim()
    Stop-OwnScrcpy
    if ((Test-IPv4 $ip) -and (Test-PortText $portText)) {
        $endpoint = '{0}:{1}' -f $ip, [int]$portText
        $result = Invoke-Adb -Arguments @('disconnect', $endpoint)
        if ($result.Text) { Write-Log ('adb disconnect: ' + ($result.Text -replace '[\r\n]+', ' ')) }
        $script:LastHadLink = $false
        $script:MissCount = 0
        Set-Status ('切断しました: ' + $endpoint + '  /  自動再接続は停止中') 'info'
    }
    else { Set-Status '画面表示を終了しました。自動再接続は停止中です。' 'info' }
}

function Measure-AdbReceiveMbps([string]$Endpoint) {
    if ($script:OfflinePreview) { return 0.0 }
    $testId = [guid]::NewGuid().ToString('N')
    $localPath = Join-Path $env:TEMP ('Bridge-speedtest-' + $testId + '.bin')
    $downloadPath = Join-Path $env:TEMP ('Bridge-speedtest-received-' + $testId + '.bin')
    $remotePath = '/data/local/tmp/bridge-speedtest-' + $testId + '.bin'
    $rng = $null
    try {
        $payload = New-Object byte[] 1048576
        $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
        $rng.GetBytes($payload)
        [IO.File]::WriteAllBytes($localPath, $payload)
        $push = Invoke-Adb -Arguments @('-s', $Endpoint, 'push', $localPath, $remotePath)
        if ($push.ExitCode -ne 0) {
            Write-Log ('自動画質の測定データ送信に失敗: ' + ($push.Text -replace '[\r\n]+', ' '))
            return 0.0
        }
        $timer = [System.Diagnostics.Stopwatch]::StartNew()
        $pull = Invoke-Adb -Arguments @('-s', $Endpoint, 'pull', $remotePath, $downloadPath)
        $timer.Stop()
        if ($pull.ExitCode -ne 0 -or $timer.Elapsed.TotalSeconds -le 0 -or -not (Test-Path -LiteralPath $downloadPath) -or (Get-Item -LiteralPath $downloadPath).Length -ne $payload.LongLength) {
            Write-Log ('自動画質の受信速度測定に失敗: ' + ($pull.Text -replace '[\r\n]+', ' '))
            return 0.0
        }
        return [Math]::Round(((Get-Item -LiteralPath $downloadPath).Length * 8 / 1000000) / $timer.Elapsed.TotalSeconds, 2)
    }
    catch {
        Write-Log ('自動画質の受信速度測定エラー: ' + ($_.Exception.Message -replace '[\r\n]+', ' '))
        return 0.0
    }
    finally {
        if ($rng) { $rng.Dispose() }
        try {
            $cleanup = Invoke-Adb -Arguments @('-s', $Endpoint, 'shell', 'rm', '-f', $remotePath)
            if ($cleanup.ExitCode -ne 0) { Write-Log ('端末の測定用一時ファイルを削除できません: ' + ($cleanup.Text -replace '[\r\n]+', ' ')) }
        }
        catch { Write-Log ('端末の測定用一時ファイル削除エラー: ' + ($_.Exception.Message -replace '[\r\n]+', ' ')) }
        foreach ($temporaryPath in @($localPath, $downloadPath)) {
            try {
                if (Test-Path -LiteralPath $temporaryPath) { Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction Stop }
                if (Test-Path -LiteralPath $temporaryPath) { Write-Log ('PCの測定用一時ファイルを削除できません: ' + $temporaryPath) }
            }
            catch { Write-Log ('PCの測定用一時ファイル削除エラー: ' + ($_.Exception.Message -replace '[\r\n]+', ' ')) }
        }
    }
}

function Get-AutoVideoProfile([double]$Mbps) {
    if ($Mbps -le 0) { return [pscustomobject]@{ Name = '自動→標準（測定不可）'; MaxSize = 1280; MaxFps = 30; BitRate = '4M'; Mbps = 0.0 } }
    if ($Mbps -lt 3) { return [pscustomobject]@{ Name = '自動→低遅延'; MaxSize = 1024; MaxFps = 30; BitRate = '2M'; Mbps = $Mbps } }
    if ($Mbps -lt 8) { return [pscustomobject]@{ Name = '自動→標準'; MaxSize = 1280; MaxFps = 30; BitRate = '4M'; Mbps = $Mbps } }
    return [pscustomobject]@{ Name = '自動→高画質'; MaxSize = 1920; MaxFps = 60; BitRate = '8M'; Mbps = $Mbps }
}

function Get-VideoProfile([string]$Endpoint) {
    $mode = ''
    if ($script:VideoModeCombo -and $script:VideoModeCombo.SelectedItem) { $mode = [string]$script:VideoModeCombo.SelectedItem }
    if ($mode -eq '高画質') { return [pscustomobject]@{ Name = '高画質'; MaxSize = 1920; MaxFps = 60; BitRate = '8M'; Mbps = 0.0 } }
    if ($mode -eq '標準') { return [pscustomobject]@{ Name = '標準'; MaxSize = 1280; MaxFps = 30; BitRate = '4M'; Mbps = 0.0 } }
    if ($mode -eq '低遅延') { return [pscustomobject]@{ Name = '低遅延'; MaxSize = 1024; MaxFps = 30; BitRate = '2M'; Mbps = 0.0 } }

    if ($script:AutoVideoCache.ContainsKey($Endpoint)) {
        $cached = $script:AutoVideoCache[$Endpoint]
        if (((Get-Date) - $cached.At).TotalSeconds -lt 300) { return $cached.Profile }
    }
    Set-Status 'ADBで一時データを取得し、端末→PCの受信速度に合わせて画質を選択中...' 'info'
    [System.Windows.Forms.Application]::DoEvents()
    $mbps = Measure-AdbReceiveMbps $Endpoint
    $profile = Get-AutoVideoProfile $mbps
    $script:AutoVideoCache[$Endpoint] = [pscustomobject]@{ At = Get-Date; Profile = $profile }
    Write-Log ('画質選択: {0} / Android→PC ADB受信速度 {1} Mbps' -f $profile.Name, $mbps)
    return $profile
}

function Get-DiagnosticAdvice([string]$Stage, [string]$State) {
    $advice = switch ($Stage + '|' + $State) {
        'mDNS|found' { 'mDNS: Androidの接続サービスを検出しました。' }
        'mDNS|missing' { 'mDNS: 未検出。ネットワーク構成によって自動検出できない場合があります。IPと接続用ポートを手入力できます。' }
        'tcp|open' { 'ポート到達: TCP接続可能です。' }
        'tcp|closed' { 'ポート到達: 応答なし。IP・接続用ポート、同じLAN、Androidのワイヤレスデバッグ、ファイアウォールを確認してください。' }
        'tcp|skipped' { 'ポート到達: 有効な接続用ポートがありません。Androidのワイヤレスデバッグ画面を確認してください。' }
        'adb|authorized' { 'ADB認証: 承認済みです。' }
        'adb|unauthorized' { 'ADB認証: 未承認です。Android側に出る確認画面を許可するか、ワイヤレスデバッグから再ペア設定してください。' }
        'adb|offline' { 'ADB認証: offline状態です。ワイヤレスデバッグを入れ直し、ペア設定をやり直してください。' }
        'adb|error' { 'ADB認証: 状態確認に失敗しました。ADBサーバー、Windows権限、端末のペア設定を確認してください。' }
        'adb|skipped' { 'ADB認証: TCP到達前の段階で停止したため未確認です。' }
        'scrcpy|started' { '画面表示: 起動しました。' }
        'scrcpy|failed' { '画面表示: 起動できません。ADB認証、同梱ファイル、Androidの画面ロック状態を確認してください。' }
        'scrcpy|skipped' { '画面表示: ADB認証前の段階で停止したため未確認です。' }
        default { $Stage + ': 状態を判定できません。' }
    }
    return [pscustomobject]@{ Stage = $Stage; State = $State; Advice = [string]$advice }
}

function Invoke-ConnectionDiagnostics {
    if ($script:Busy) { return }
    $ip = $script:IpBox.Text.Trim()
    if (-not (Test-IPv4 $ip)) {
        Set-Status '診断する接続先IPv4アドレスを入力してください。' 'error'
        return
    }
    $script:Busy = $true
    if ($script:DiagnosticButton) { $script:DiagnosticButton.Enabled = $false }
    if ($script:ConnectButton) { $script:ConnectButton.Enabled = $false }
    $lines = New-Object 'System.Collections.Generic.List[string]'
    try {
        Set-Status 'mDNS・TCP・ADB・画面表示を順に診断中...' 'info'
        [System.Windows.Forms.Application]::DoEvents()
        $mdns = @((Get-MdnsAndroidTargets) | Where-Object { $_.IP -eq $ip } | Select-Object -First 1)
        if ($mdns.Count -gt 0) {
            if ([int]$mdns[0].Port -gt 0) { $script:PortBox.Text = [string]$mdns[0].Port }
            $script:SelectedDeviceName = [string]$mdns[0].Name
            $script:SelectedDeviceIp = $ip
            $mdnsResult = Get-DiagnosticAdvice 'mDNS' 'found'
            [void]$lines.Add($mdnsResult.Advice + ' (' + $mdns[0].Name + ')')
        }
        else {
            $mdnsResult = Get-DiagnosticAdvice 'mDNS' 'missing'
            [void]$lines.Add($mdnsResult.Advice)
        }

        $portText = $script:PortBox.Text.Trim()
        if (-not (Test-PortText $portText)) {
            $foundPort = Find-MdnsConnectPort $ip
            if ($foundPort -gt 0) { $portText = [string]$foundPort; $script:PortBox.Text = $portText }
        }
        $tcpOpen = $false
        if (Test-PortText $portText) {
            $tcpOpen = Test-RemoteTcpPort $ip ([int]$portText)
            $tcpState = if ($tcpOpen) { 'open' } else { 'closed' }
            [void]$lines.Add((Get-DiagnosticAdvice 'tcp' $tcpState).Advice + (' ({0}:{1})' -f $ip, $portText))
        }
        else { [void]$lines.Add((Get-DiagnosticAdvice 'tcp' 'skipped').Advice) }

        $adbAuthorized = $false
        $endpoint = ''
        if ($tcpOpen) {
            $endpoint = '{0}:{1}' -f $ip, [int]$portText
            $connect = Invoke-Adb -Arguments @('connect', $endpoint)
            if ($connect.Text) { Write-Log ('診断 adb connect: ' + ($connect.Text -replace '[\r\n]+', ' ')) }
            $state = Invoke-Adb -Arguments @('-s', $endpoint, 'get-state')
            if ($state.ExitCode -eq 0 -and $state.Text.Trim() -eq 'device') {
                $adbAuthorized = $true
                $adbState = 'authorized'
                $script:CurrentEndpoint = $endpoint
                $script:LastHadLink = $true
                $script:AutoReconnectArmed = $true
                $script:MissCount = 0
                $fallbackName = if ($script:SelectedDeviceIp -eq $ip) { $script:SelectedDeviceName } else { '' }
                [void](Save-RecentDevice (Get-AndroidModelName $endpoint $fallbackName) $ip ([int]$portText))
            }
            elseif ($state.Text -match '(?i)unauthorized') { $adbState = 'unauthorized' }
            elseif ($state.Text -match '(?i)offline') { $adbState = 'offline' }
            else { $adbState = 'error'; if ($state.Text) { Write-Log ('診断 ADB状態: ' + ($state.Text -replace '[\r\n]+', ' ')) } }
            [void]$lines.Add((Get-DiagnosticAdvice 'adb' $adbState).Advice)
        }
        else { [void]$lines.Add((Get-DiagnosticAdvice 'adb' 'skipped').Advice) }

        if ($adbAuthorized) {
            $started = Start-ScrcpyForEndpoint $endpoint
            $scrcpyState = if ($started) { 'started' } else { 'failed' }
            [void]$lines.Add((Get-DiagnosticAdvice 'scrcpy' $scrcpyState).Advice)
            if ($started) { Set-Status ('診断完了: ' + $endpoint + ' / 画面表示中') 'ok' }
            else { Set-Status '診断完了。画面表示を起動できませんでした。結果と対処案を確認してください。' 'warn' }
        }
        else { [void]$lines.Add((Get-DiagnosticAdvice 'scrcpy' 'skipped').Advice); Set-Status '診断完了。結果と対処案を確認してください。' 'warn' }
        $summary = '接続診断結果' + [Environment]::NewLine + [Environment]::NewLine + ($lines -join [Environment]::NewLine + [Environment]::NewLine)
        [System.Windows.Forms.MessageBox]::Show($summary, 'Bridge 接続診断', 'OK', 'Information') | Out-Null
    }
    finally {
        $script:Busy = $false
        if ($script:DiagnosticButton) { $script:DiagnosticButton.Enabled = $true }
        if ($script:ConnectButton) { $script:ConnectButton.Enabled = $true }
        if ($script:PortButton) { $script:PortButton.Enabled = $true }
    }
}

function Show-WirelessPairingGuide {
    $adbCommand = '"' + $script:Adb + '" pair <Android表示のIP>:<ペア設定用ポート>'
    $text = @(
        'Android 11以降で使える一般例です。メーカーやOSバージョンにより、画面名・配置は異なる場合があります。'
        'USBケーブルなしで、Wi-Fi経由で初回ペア設定できます。PCとAndroidを同じLANに接続してください。'
        ''
        '1. 「設定」→「デバイス情報」または「端末情報」→「ビルド番号」を7回タップし、開発者向けオプションを有効にします。'
        '2. 「システム」または「追加設定」→「開発者向けオプション」→「ワイヤレスデバッグ」をONにします。'
        '3. ワイヤレスデバッグ内の「ペア設定コードによるデバイスのペア設定」を開き、表示されたIP・ペア設定用ポート・コードを確認します。'
        '4. Windowsのコマンドプロンプトで次を実行します。'
        $adbCommand
        '5. 表示されたコードを入力します。ペア設定後はBridgeの「自動検出」または「接続」を使います。'
        ''
        '注意: ペア設定用ポートと、Bridgeの接続用ポートは別です。ペア設定用ポートはAndroid画面の値を使ってください.'
    ) -join [Environment]::NewLine
    [System.Windows.Forms.MessageBox]::Show($text, '無線ペア設定', 'OK', 'Information') | Out-Null
}

function Update-TransferProgress([string]$Line) {
    if ($Line -match '\[\s*(?<percent>\d{1,3})%\]') {
        $percent = [Math]::Max(0, [Math]::Min(100, [int]$matches['percent']))
        $script:TransferSawProgress = $true
        if ($script:TransferProgress.Style -ne [System.Windows.Forms.ProgressBarStyle]::Continuous) { $script:TransferProgress.Style = [System.Windows.Forms.ProgressBarStyle]::Continuous }
        $script:TransferProgress.Value = $percent
        Set-Status ('Androidへ転送中: ' + $percent + '%') 'info'
    }
    elseif (-not [string]::IsNullOrWhiteSpace($Line)) { [void]$script:TransferOutput.Add($Line.Trim()) }
}

function Invoke-AdbPushWithProgress([string]$Endpoint, [string]$LocalPath, [string]$RemotePath) {
    $process = New-Object System.Diagnostics.Process
    try {
        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = $script:Adb
        $arguments = @('-s', $Endpoint, 'push', $LocalPath, $RemotePath)
        $info.Arguments = (@($arguments | ForEach-Object { '"' + ([string]$_).Replace('"', '\"') + '"' }) -join ' ')
        $info.WorkingDirectory = $script:ToolDir
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $process.StartInfo = $info
        if (-not $process.Start()) { throw 'ADB転送プロセスを開始できませんでした。' }
        $stdoutTask = $process.StandardOutput.ReadLineAsync()
        $stderrTask = $process.StandardError.ReadLineAsync()
        while (-not $process.HasExited -or $stdoutTask -or $stderrTask) {
            if ($stdoutTask -and $stdoutTask.IsCompleted) {
                $line = $stdoutTask.Result
                if ($null -eq $line) { $stdoutTask = $null }
                else { Update-TransferProgress $line; $stdoutTask = $process.StandardOutput.ReadLineAsync() }
            }
            if ($stderrTask -and $stderrTask.IsCompleted) {
                $line = $stderrTask.Result
                if ($null -eq $line) { $stderrTask = $null }
                else { Update-TransferProgress $line; $stderrTask = $process.StandardError.ReadLineAsync() }
            }
            [System.Windows.Forms.Application]::DoEvents()
            Start-Sleep -Milliseconds 50
        }
        $process.WaitForExit()
        return [pscustomobject]@{ ExitCode = [int]$process.ExitCode; Text = ($script:TransferOutput.ToArray() -join [Environment]::NewLine) }
    }
    finally { $process.Dispose() }
}

function Select-TransferDestination([string]$SuggestedPath) {
    $picker = New-Object System.Windows.Forms.Form
    $picker.Text = 'Androidの保存先'
    $picker.StartPosition = 'CenterParent'
    $picker.FormBorderStyle = 'FixedDialog'
    $picker.ClientSize = New-Object System.Drawing.Size(570, 150)
    $picker.MaximizeBox = $false
    $picker.MinimizeBox = $false
    $label = New-Object System.Windows.Forms.Label
    $label.Text = '保存するフォルダー（例: /sdcard/Download）'
    $label.Location = New-Object System.Drawing.Point(18, 16)
    $label.Size = New-Object System.Drawing.Size(520, 24)
    $picker.Controls.Add($label)
    $combo = New-Object System.Windows.Forms.ComboBox
    $combo.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDown
    $combo.Location = New-Object System.Drawing.Point(18, 47)
    $combo.Size = New-Object System.Drawing.Size(525, 28)
    foreach ($destination in @($script:RecentTransferDestinations)) { [void]$combo.Items.Add([string]$destination) }
    $combo.Text = $SuggestedPath
    $picker.Controls.Add($combo)
    $okButton = New-Object System.Windows.Forms.Button
    $okButton.Text = 'この保存先'
    $okButton.Location = New-Object System.Drawing.Point(350, 99)
    $okButton.Size = New-Object System.Drawing.Size(100, 32)
    $okButton.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $picker.Controls.Add($okButton)
    $cancelButton = New-Object System.Windows.Forms.Button
    $cancelButton.Text = 'キャンセル'
    $cancelButton.Location = New-Object System.Drawing.Point(460, 99)
    $cancelButton.Size = New-Object System.Drawing.Size(82, 32)
    $cancelButton.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $picker.Controls.Add($cancelButton)
    $picker.AcceptButton = $okButton
    $picker.CancelButton = $cancelButton
    if ($script:UiScale -gt 1.01) {
        $picker.ClientSize = [System.Drawing.Size]::new([int][Math]::Round(570 * $script:UiScale), [int][Math]::Round(150 * $script:UiScale))
        Scale-BridgeControlTree $picker $script:UiScale
    }
    $selected = $null
    if ($picker.ShowDialog($script:Form) -eq [System.Windows.Forms.DialogResult]::OK) { $selected = Normalize-AndroidDirectory $combo.Text }
    $picker.Dispose()
    return $selected
}

function Send-SelectedFile {
    if ($script:Busy) { return }
    $ip = $script:IpBox.Text.Trim()
    $portText = $script:PortBox.Text.Trim()
    $activePort = Get-ActiveAdbPort $ip
    if ($activePort -gt 0) { $portText = [string]$activePort; $script:PortBox.Text = $portText }
    if (-not (Test-IPv4 $ip) -or -not (Test-PortText $portText)) {
        Set-Status 'ファイル転送には有効な接続先IPとポートが必要です。先に接続してください。' 'warn'
        return
    }
    $endpoint = '{0}:{1}' -f $ip, [int]$portText
    $state = Invoke-Adb -Arguments @('-s', $endpoint, 'get-state')
    if ($state.ExitCode -ne 0 -or $state.Text.Trim() -ne 'device') {
        Set-Status 'ファイル転送できません。先にAndroidを無線接続し、ADB認証を完了してください。' 'warn'
        return
    }
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Title = 'Androidへ送るファイルを選択'
    $dialog.CheckFileExists = $true
    $dialog.Multiselect = $false
    try {
        if ($dialog.ShowDialog($script:Form) -ne [System.Windows.Forms.DialogResult]::OK) { return }
        $localPath = $dialog.FileName
        $suggestedPath = if (@($script:RecentTransferDestinations).Count -gt 0) { [string]$script:RecentTransferDestinations[0] } else { '/sdcard/Download' }
        $destination = Select-TransferDestination $suggestedPath
        if (-not $destination) {
            Set-Status '保存先を確認してください。/sdcard または /storage/emulated/0 配下を指定できます。' 'warn'
            return
        }
        $fileName = [IO.Path]::GetFileName($localPath)
        $remotePath = $destination.TrimEnd('/') + '/' + $fileName
        $exists = Invoke-Adb -Arguments @('-s', $endpoint, 'shell', 'test', '-e', (Quote-AdbShellArgument $remotePath))
        $overwriteText = if ($exists.ExitCode -eq 0) { '同名ファイルがある場合は上書きされます。' } else { '同名ファイルがある場合は置き換えられる可能性があります。' }
        $question = ('次のファイルをAndroidへ転送しますか？' + [Environment]::NewLine + [Environment]::NewLine + $localPath + [Environment]::NewLine + '保存先: ' + $remotePath + [Environment]::NewLine + $overwriteText)
        if ([System.Windows.Forms.MessageBox]::Show($question, 'ファイル転送の確認', 'YesNo', 'Question') -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        $script:Busy = $true
        if ($script:TransferButton) { $script:TransferButton.Enabled = $false }
        $script:TransferProgress.Value = 0
        $script:TransferProgress.Style = [System.Windows.Forms.ProgressBarStyle]::Marquee
        $script:TransferProgress.Visible = $true
        $script:TransferOutput = New-Object 'System.Collections.Generic.List[string]'
        $attempt = 1
        $push = $null
        while ($true) {
            Set-Status ('Androidへ転送中' + $(if ($attempt -gt 1) { '（再試行 ' + $attempt + '）' } else { '...' })) 'info'
            [System.Windows.Forms.Application]::DoEvents()
            $makeDirectory = Invoke-Adb -Arguments @('-s', $endpoint, 'shell', 'mkdir', '-p', (Quote-AdbShellArgument $destination))
            if ($makeDirectory.ExitCode -ne 0) { $push = $makeDirectory }
            else { $push = Invoke-AdbPushWithProgress $endpoint $localPath $remotePath }
            if ($push.ExitCode -eq 0) { break }
            Write-Log ('ファイル転送失敗（試行 ' + $attempt + '）: ' + ($push.Text -replace '[\r\n]+', ' '))
            $detail = [string]$push.Text
            if ($detail.Length -gt 600) { $detail = $detail.Substring(0, 600) + '…' }
            $retryText = 'ファイル転送に失敗しました。接続と保存先の空き容量を確認して再試行しますか？'
            if (-not [string]::IsNullOrWhiteSpace($detail)) { $retryText += [Environment]::NewLine + [Environment]::NewLine + $detail }
            if ([System.Windows.Forms.MessageBox]::Show($retryText, 'ファイル転送の再試行', 'YesNo', 'Warning') -ne [System.Windows.Forms.DialogResult]::Yes) { break }
            $attempt++
            $script:TransferProgress.Value = 0
            $script:TransferProgress.Style = [System.Windows.Forms.ProgressBarStyle]::Marquee
            $script:TransferOutput = New-Object 'System.Collections.Generic.List[string]'
        }
        if ($push.ExitCode -eq 0) {
            $script:TransferProgress.Style = [System.Windows.Forms.ProgressBarStyle]::Continuous
            $script:TransferProgress.Value = 100
            [void](Add-RecentTransferDestination $destination)
            Set-Status ('転送完了: ' + $fileName + ' → ' + $destination) 'ok'
            Write-Log ('ファイル転送完了: ' + $remotePath + ' / ' + ($push.Text -replace '[\r\n]+', ' '))
        }
        else { Set-Status 'ファイル転送に失敗しました。接続と保存先を確認してください。' 'error' }
    }
    finally {
        $dialog.Dispose()
        $script:TransferProgress.Visible = $false
        $script:Busy = $false
        if ($script:TransferButton) { $script:TransferButton.Enabled = $true }
    }
}

function Update-Monitor {
    if ($script:OfflinePreview) { return }
    if ($script:Busy) { return }
    $ip = $script:IpBox.Text.Trim()
    Update-ConnectionIndicators
    if (-not (Test-IPv4 $ip)) { return }
    $activePort = Get-ActiveAdbPort $ip
    if ($activePort -gt 0) {
        $endpoint = '{0}:{1}' -f $ip, $activePort
        if ($script:PortBox.Text.Trim() -ne [string]$activePort) {
            $script:PortBox.Text = [string]$activePort
            Write-Log ('現在のADB接続からポートを更新: ' + $activePort)
        }
        if (-not $script:LastHadLink -and $script:MissCount -gt 0) { Write-Log ('ADB接続が復旧: ' + $endpoint) }
        $script:LastHadLink = $true
        $script:MissCount = 0
        $script:CurrentEndpoint = $endpoint
        $screens = @(Get-ScrcpyProcessesForEndpoint $endpoint)
        if ($screens.Count -gt 0) { Set-Status ('接続中: ' + $endpoint + '  /  画面表示中') 'ok' }
        else { Set-Status ('ADB接続中: ' + $endpoint + '  /  画面表示は停止中') 'warn' }
        return
    }
    $script:MissCount++
    if ($script:LastHadLink) {
        $script:LastHadLink = $false
        Write-Log 'ADB TCP接続が切れました。'
        if ($script:AutoReconnectArmed -and $script:AutoReconnect.Checked) { Set-Status '接続が切れています。自動再接続を試します。' 'warn' }
        else { Set-Status '接続が切れています。接続ボタンから再接続してください。' 'warn' }
    }
    if (-not $script:AutoReconnectArmed -or -not $script:AutoReconnect.Checked -or $script:MissCount -lt 2) { return }
    $portText = $script:PortBox.Text.Trim()
    $now = Get-Date
    if (Test-PortText $portText) {
        if (($now - $script:LastMdns).TotalSeconds -ge 30) {
            $script:LastMdns = $now
            $newPort = Find-MdnsConnectPort $ip
            if ($newPort -gt 0 -and $newPort -ne [int]$portText) {
                $script:PortBox.Text = [string]$newPort
                $script:LastReconnect = $now
                Write-Log ('mDNSで新しい接続ポートを検出: ' + $newPort)
                Connect-AndLaunch $true
                return
            }
        }
        if (($now - $script:LastReconnect).TotalSeconds -ge 15) {
            $script:LastReconnect = $now
            Write-Log ('自動再接続を試行: ' + $ip + ':' + $portText)
            Connect-AndLaunch $true
        }
    }
    elseif (($now - $script:LastMdns).TotalSeconds -ge 30) {
        $script:LastMdns = $now
        $newPort = Find-MdnsConnectPort $ip
        if ($newPort -gt 0) {
            $script:PortBox.Text = [string]$newPort
            Write-Log ('mDNSで新しい接続ポートを検出: ' + $newPort)
            Connect-AndLaunch $true
        }
        else { Set-Status '接続ポートが未入力です。スマホのワイヤレスデバッグ画面から入力してください。' 'warn' }
    }
}
$form = New-Object System.Windows.Forms.Form
$form.Text = if ($script:OfflinePreview) { 'Bridge（オフラインプレビュー）' } else { 'Bridge' }
$form.StartPosition = 'CenterScreen'
$form.ClientSize = [System.Drawing.Size]::new([int][Math]::Round(880 * $script:UiScale), [int][Math]::Round(814 * $script:UiScale))
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.MinimizeBox = $true
$form.AutoScaleMode = 'None'
$form.Font = [System.Drawing.Font]::new('Meiryo UI', 9)
$form.BackColor = [System.Drawing.Color]::FromArgb(250, 252, 255)
$script:Form = $form

function Scale-BridgeControlTree {
    param([System.Windows.Forms.Control]$Parent, [double]$Factor)
    foreach ($child in $Parent.Controls) {
        $child.Location = [System.Drawing.Point]::new([int][Math]::Round($child.Left * $Factor), [int][Math]::Round($child.Top * $Factor))
        $child.Size = [System.Drawing.Size]::new([int][Math]::Round($child.Width * $Factor), [int][Math]::Round($child.Height * $Factor))
        if ($child.Controls.Count -gt 0) { Scale-BridgeControlTree -Parent $child -Factor $Factor }
    }
}

$theme = @{
    Navy = [System.Drawing.Color]::FromArgb(226, 241, 252)
    NavyLight = [System.Drawing.Color]::FromArgb(216, 235, 248)
    Ink = [System.Drawing.Color]::FromArgb(32, 54, 78)
    Muted = [System.Drawing.Color]::FromArgb(91, 115, 140)
    Accent = [System.Drawing.Color]::FromArgb(188, 236, 228)
    AccentDark = [System.Drawing.Color]::FromArgb(18, 143, 128)
    Border = [System.Drawing.Color]::FromArgb(219, 226, 236)
    White = [System.Drawing.Color]::White
    LogBg = [System.Drawing.Color]::FromArgb(249, 252, 255)
    LogFg = [System.Drawing.Color]::FromArgb(38, 58, 82)
}

function Get-BridgeReleaseAssetUrl([object]$Asset) {
    $uri = $null
    if (-not [Uri]::TryCreate([string]$Asset.browser_download_url, [UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -ne 'https' -or $uri.Host -ine 'github.com') {
        throw '更新ファイルの配布先URLを確認できません。'
    }
    return $uri.AbsoluteUri
}

function Set-BridgeVersionStatus([string]$Text) {
    if ($script:VersionStatusLabel -and -not $script:VersionStatusLabel.IsDisposed) { $script:VersionStatusLabel.Text = $Text }
}

function Check-BridgeUpdates {
    Set-BridgeVersionStatus '更新情報を確認しています...'
    if ($script:OfflinePreview) {
        Set-BridgeVersionStatus 'オフラインプレビューでは確認できません。'
        [System.Windows.Forms.MessageBox]::Show('オフラインプレビューでは更新を確認できません。', 'Bridgeの更新', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
        return
    }

    $apiUrl = 'https://api.github.com/repos/raku0828/bridge-android-control/releases/latest'
    $headers = @{
        'User-Agent' = 'Bridge-Windows-Updater'
        'Accept' = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = '2022-11-28'
    }
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $response = Invoke-WebRequest -Uri $apiUrl -Headers $headers -UseBasicParsing -TimeoutSec 20 -ErrorAction Stop
        $release = $response.Content | ConvertFrom-Json
    }
    catch {
        $statusCode = 0
        try { $statusCode = [int]$_.Exception.Response.StatusCode } catch {}
        if ($statusCode -eq 404) {
            Set-BridgeVersionStatus '公開更新はありません。'
            [System.Windows.Forms.MessageBox]::Show('現在利用できる公開更新はありません。', 'Bridgeの更新', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
            return
        }
        Set-BridgeVersionStatus '更新情報を取得できませんでした。'
        [System.Windows.Forms.MessageBox]::Show(('更新情報を取得できませんでした。ネットワーク接続を確認してください。' + [Environment]::NewLine + [Environment]::NewLine + $_.Exception.Message), 'Bridgeの更新', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }

    $tag = [string]$release.tag_name
    $versionText = $tag -replace '^[vV]', ''
    if ($versionText -notmatch '^\d+\.\d+\.\d+$') {
        Set-BridgeVersionStatus '更新情報のバージョン表記を確認できません。'
        [System.Windows.Forms.MessageBox]::Show('最新リリースのバージョン表記を確認できません。', 'Bridgeの更新', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }
    $latestVersion = [version]$versionText
    $currentVersion = [version]$script:AppVersion
    if ($latestVersion -le $currentVersion) {
        Set-BridgeVersionStatus ('最新です（{0}）' -f $script:AppVersion)
        [System.Windows.Forms.MessageBox]::Show(('Bridgeは最新です。現在のバージョン: {0}' -f $script:AppVersion), 'Bridgeの更新', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
        return
    }

    Set-BridgeVersionStatus ('新しいバージョンがあります（{0}）' -f $versionText)
    $setupName = 'Bridge-Setup-{0}.exe' -f $versionText
    $hashName = $setupName + '.sha256'
    $setupAsset = @($release.assets | Where-Object { $_.name -ceq $setupName } | Select-Object -First 1)
    $hashAsset = @($release.assets | Where-Object { $_.name -ceq $hashName } | Select-Object -First 1)
    if ($setupAsset.Count -eq 0 -or $hashAsset.Count -eq 0) {
        Set-BridgeVersionStatus '更新用ファイルを確認できません。'
        [System.Windows.Forms.MessageBox]::Show('最新リリースに更新用インストーラーまたは検証ファイルがありません。', 'Bridgeの更新', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }

    $installPath = ''
    try {
        $registration = Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Bridge' -ErrorAction Stop
        $installPath = [string]$registration.InstallLocation
        if ([string]::IsNullOrWhiteSpace($installPath) -or -not (Test-Path -LiteralPath (Join-Path $installPath 'Bridge.cmd'))) { throw 'Windowsインストーラー版のインストール先が見つかりません。' }
    }
    catch {
        Set-BridgeVersionStatus '自動更新にはインストーラー版が必要です。'
        [System.Windows.Forms.MessageBox]::Show('自動更新にはWindowsインストーラー版が必要です。インストール先を確認できませんでした。', 'Bridgeの更新', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
        return
    }

    $answer = [System.Windows.Forms.MessageBox]::Show(('Bridge {0} が利用できます。現在のバージョンは {1} です。' -f $versionText, $script:AppVersion) + [Environment]::NewLine + [Environment]::NewLine + 'インストーラーをダウンロードし、検証して更新しますか?', 'Bridgeの更新', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
    if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { return }

    $tempDirectory = Join-Path ([IO.Path]::GetTempPath()) ('BridgeUpdate-' + [guid]::NewGuid().ToString('N'))
    $setupPath = Join-Path $tempDirectory $setupName
    $hashPath = Join-Path $tempDirectory $hashName
    try {
        New-Item -ItemType Directory -Path $tempDirectory -Force -ErrorAction Stop | Out-Null
        Invoke-WebRequest -Uri (Get-BridgeReleaseAssetUrl $setupAsset[0]) -Headers $headers -UseBasicParsing -TimeoutSec 600 -OutFile $setupPath -ErrorAction Stop
        Invoke-WebRequest -Uri (Get-BridgeReleaseAssetUrl $hashAsset[0]) -Headers $headers -UseBasicParsing -TimeoutSec 60 -OutFile $hashPath -ErrorAction Stop
        $hashText = [IO.File]::ReadAllText($hashPath, [Text.Encoding]::UTF8)
        $expectedHash = (($hashText -split '\s+')[0]).ToUpperInvariant()
        if ($expectedHash -notmatch '^[A-F0-9]{64}$') { throw '更新ファイルの検証情報が無効です。' }
        $actualHash = (Get-FileHash -LiteralPath $setupPath -Algorithm SHA256).Hash.ToUpperInvariant()
        if ($actualHash -ne $expectedHash) { throw '更新ファイルのSHA-256検証に失敗しました。' }

        $quotedInstallPath = '"' + $installPath + '"'
        Start-Process -FilePath $setupPath -ArgumentList @('/update', $quotedInstallPath, '/waitpid', [string]$PID) -ErrorAction Stop | Out-Null
        Set-BridgeVersionStatus ('更新を開始しました（{0}）' -f $versionText)
        Write-Log ('バージョン {0} の更新を開始しました。' -f $versionText)
        $script:Form.Close()
    }
    catch {
        Set-BridgeVersionStatus '更新を開始できませんでした。'
        try { if (Test-Path -LiteralPath $tempDirectory) { Remove-Item -LiteralPath $tempDirectory -Recurse -Force -ErrorAction SilentlyContinue } } catch {}
        [System.Windows.Forms.MessageBox]::Show(('更新を開始できませんでした。' + [Environment]::NewLine + [Environment]::NewLine + $_.Exception.Message), 'Bridgeの更新', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    }
}

function Show-BridgeAboutDialog {
    $about = New-Object System.Windows.Forms.Form
    $about.Text = 'Bridge バージョン情報'
    $about.StartPosition = 'CenterParent'
    $about.FormBorderStyle = 'FixedDialog'
    $about.MaximizeBox = $false
    $about.MinimizeBox = $false
    $about.ShowInTaskbar = $false
    $about.AutoScaleMode = 'None'
    $about.ClientSize = [System.Drawing.Size]::new([int][Math]::Round(480 * $script:UiScale), [int][Math]::Round(380 * $script:UiScale))
    $about.Font = [System.Drawing.Font]::new('Meiryo UI', 9)
    $about.BackColor = $theme.White
    if ($script:Form.Icon) { $about.Icon = $script:Form.Icon }

    $banner = New-Object System.Windows.Forms.Panel
    $banner.Location = New-Object System.Drawing.Point(0, 0)
    $banner.Size = New-Object System.Drawing.Size(480, 96)
    $banner.BackColor = $theme.Navy
    $about.Controls.Add($banner)

    $aboutLogo = New-Object System.Windows.Forms.PictureBox
    $aboutLogoPath = Join-Path $PSScriptRoot 'BridgeLogo.png'
    if (Test-Path -LiteralPath $aboutLogoPath) {
        try { $aboutLogo.Image = [System.Drawing.Image]::FromFile($aboutLogoPath) } catch {}
    }
    $aboutLogo.Location = New-Object System.Drawing.Point(22, 18)
    $aboutLogo.Size = New-Object System.Drawing.Size(60, 60)
    $aboutLogo.SizeMode = 'Zoom'
    $aboutLogo.BackColor = $theme.Navy
    $banner.Controls.Add($aboutLogo)

    $aboutTitle = New-Object System.Windows.Forms.Label
    $aboutTitle.Text = 'Bridge'
    $aboutTitle.Font = [System.Drawing.Font]::new('Meiryo UI', 21, [System.Drawing.FontStyle]::Bold)
    $aboutTitle.ForeColor = $theme.Ink
    $aboutTitle.Location = New-Object System.Drawing.Point(100, 17)
    $aboutTitle.Size = New-Object System.Drawing.Size(340, 40)
    $banner.Controls.Add($aboutTitle)

    $aboutVersion = New-Object System.Windows.Forms.Label
    $aboutVersion.Text = ('バージョン {0}' -f $script:AppVersion)
    $aboutVersion.Font = [System.Drawing.Font]::new('Meiryo UI', 9)
    $aboutVersion.ForeColor = $theme.Muted
    $aboutVersion.Location = New-Object System.Drawing.Point(103, 57)
    $aboutVersion.Size = New-Object System.Drawing.Size(300, 22)
    $banner.Controls.Add($aboutVersion)

    $description = New-Object System.Windows.Forms.Label
    $description.Text = 'Androidの画面表示・操作を行うWindowsアプリです。' + [Environment]::NewLine + '同じLANではmDNSでIPv4と接続用ポートを自動検出します。見つからない場合は手入力できます。'
    $description.ForeColor = $theme.Ink
    $description.Location = New-Object System.Drawing.Point(24, 111)
    $description.Size = New-Object System.Drawing.Size(432, 44)
    $about.Controls.Add($description)

    $contactLabel = New-Object System.Windows.Forms.Label
    $contactLabel.Text = 'お問い合わせ'
    $contactLabel.ForeColor = $theme.Muted
    $contactLabel.Location = New-Object System.Drawing.Point(24, 163)
    $contactLabel.Size = New-Object System.Drawing.Size(110, 22)
    $about.Controls.Add($contactLabel)

    $contactLink = New-Object System.Windows.Forms.LinkLabel
    $contactLink.Text = 'raku0828@gmail.com'
    $contactLink.Location = New-Object System.Drawing.Point(136, 163)
    $contactLink.Size = New-Object System.Drawing.Size(300, 22)
    $contactLink.LinkColor = $theme.AccentDark
    $contactLink.Add_LinkClicked({
        try { [void][System.Diagnostics.Process]::Start('mailto:raku0828@gmail.com') }
        catch { [System.Windows.Forms.MessageBox]::Show('メールアプリを起動できませんでした。','Bridge','OK','Warning') | Out-Null }
    })
    $about.Controls.Add($contactLink)

    $versionStatusCaption = New-Object System.Windows.Forms.Label
    $versionStatusCaption.Text = '更新状況'
    $versionStatusCaption.ForeColor = $theme.Muted
    $versionStatusCaption.Location = New-Object System.Drawing.Point(24, 198)
    $versionStatusCaption.Size = New-Object System.Drawing.Size(110, 22)
    $about.Controls.Add($versionStatusCaption)

    $versionStatus = New-Object System.Windows.Forms.Label
    $versionStatus.Text = '未確認'
    $versionStatus.ForeColor = $theme.Ink
    $versionStatus.Location = New-Object System.Drawing.Point(136, 198)
    $versionStatus.Size = New-Object System.Drawing.Size(320, 22)
    $about.Controls.Add($versionStatus)
    $script:VersionStatusLabel = $versionStatus

    $updateButton = New-Object System.Windows.Forms.Button
    $updateButton.Text = '更新を確認'
    $updateButton.Location = New-Object System.Drawing.Point(24, 228)
    $updateButton.Size = New-Object System.Drawing.Size(132, 34)
    $updateButton.Add_Click({ Check-BridgeUpdates })
    $about.Controls.Add($updateButton)

    $licenseNote = New-Object System.Windows.Forms.Label
    $licenseNote.Text = '同梱コンポーネントの著作権表示と利用条件は、ライセンス文書に記載されています。'
    $licenseNote.ForeColor = $theme.Muted
    $licenseNote.Location = New-Object System.Drawing.Point(24, 275)
    $licenseNote.Size = New-Object System.Drawing.Size(432, 42)
    $about.Controls.Add($licenseNote)

    $licenseButton = New-Object System.Windows.Forms.Button
    $licenseButton.Text = 'ライセンスを開く'
    $licenseButton.Location = New-Object System.Drawing.Point(24, 330)
    $licenseButton.Size = New-Object System.Drawing.Size(150, 34)
    $licenseButton.Add_Click({
        $licensePath = Join-Path $script:ToolDir 'LICENSE.txt'
        if (Test-Path -LiteralPath $licensePath) {
            try { Start-Process -FilePath $licensePath }
            catch { [System.Windows.Forms.MessageBox]::Show('ライセンス文書を開けませんでした。','Bridge','OK','Warning') | Out-Null }
        }
        else { [System.Windows.Forms.MessageBox]::Show('ライセンス文書が見つかりません。','Bridge','OK','Warning') | Out-Null }
    })
    $about.Controls.Add($licenseButton)

    $closeButton = New-Object System.Windows.Forms.Button
    $closeButton.Text = '閉じる'
    $closeButton.Location = New-Object System.Drawing.Point(354, 330)
    $closeButton.Size = New-Object System.Drawing.Size(102, 34)
    $closeButton.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $about.Controls.Add($closeButton)
    $about.AcceptButton = $closeButton

    Scale-BridgeControlTree $about $script:UiScale
    try { [void]$about.ShowDialog($script:Form) }
    finally {
        $script:VersionStatusLabel = $null
        if ($aboutLogo.Image) { $aboutLogo.Image.Dispose() }
        $about.Dispose()
    }
}

$iconPath = Join-Path $PSScriptRoot 'Bridge.ico'
if (Test-Path -LiteralPath $iconPath) {
    try { $form.Icon = New-Object System.Drawing.Icon($iconPath) } catch {}
}

$header = New-Object System.Windows.Forms.Panel
$header.Location = New-Object System.Drawing.Point(0, 0)
$header.Size = New-Object System.Drawing.Size(880, 112)
$header.BackColor = $theme.Navy
$form.Controls.Add($header)

$logo = New-Object System.Windows.Forms.PictureBox
$logoPath = Join-Path $PSScriptRoot 'BridgeLogo.png'
if (Test-Path -LiteralPath $logoPath) {
    try { $logo.Image = [System.Drawing.Image]::FromFile($logoPath) } catch {}
}
$logo.Location = New-Object System.Drawing.Point(24, 22)
$logo.Size = New-Object System.Drawing.Size(66, 66)
$logo.SizeMode = 'Zoom'
$logo.BackColor = $theme.Navy
$header.Controls.Add($logo)

$title = New-Object System.Windows.Forms.Label
$title.Text = 'Bridge'
$title.Font = [System.Drawing.Font]::new('Meiryo UI', 23, [System.Drawing.FontStyle]::Bold)
$title.ForeColor = $theme.Ink
$title.Location = New-Object System.Drawing.Point(106, 20)
$title.Size = New-Object System.Drawing.Size(360, 42)
$header.Controls.Add($title)

$subtitle = New-Object System.Windows.Forms.Label
$subtitle.Text = 'Androidの画面表示・操作'
$subtitle.Font = [System.Drawing.Font]::new('Meiryo UI', 9, [System.Drawing.FontStyle]::Bold)
$subtitle.ForeColor = [System.Drawing.Color]::FromArgb(161, 183, 211)
$subtitle.Location = New-Object System.Drawing.Point(109, 63)
$subtitle.Size = New-Object System.Drawing.Size(370, 22)
$header.Controls.Add($subtitle)

$badge = New-Object System.Windows.Forms.Label
$badge.Text = 'Android 操作'
$badge.Font = [System.Drawing.Font]::new('Meiryo UI', 9, [System.Drawing.FontStyle]::Bold)
$badge.ForeColor = [System.Drawing.Color]::FromArgb(31, 112, 103)
$badge.BackColor = $theme.NavyLight
$badge.TextAlign = 'MiddleCenter'
$badge.Location = New-Object System.Drawing.Point(704, 39)
$badge.Size = New-Object System.Drawing.Size(148, 30)
$header.Controls.Add($badge)

$accentLine = New-Object System.Windows.Forms.Panel
$accentLine.Location = New-Object System.Drawing.Point(0, 108)
$accentLine.Size = New-Object System.Drawing.Size(880, 4)
$accentLine.BackColor = $theme.Accent
$header.Controls.Add($accentLine)

$connectionCard = New-Object System.Windows.Forms.Panel
$connectionCard.Location = New-Object System.Drawing.Point(20, 126)
$connectionCard.Size = New-Object System.Drawing.Size(840, 236)
$connectionCard.BackColor = $theme.White
$connectionCard.BorderStyle = 'FixedSingle'
$form.Controls.Add($connectionCard)

$sectionTitle = New-Object System.Windows.Forms.Label
$sectionTitle.Text = '1. 接続先を設定'
$sectionTitle.Font = [System.Drawing.Font]::new('Meiryo UI', 11, [System.Drawing.FontStyle]::Bold)
$sectionTitle.ForeColor = $theme.Ink
$sectionTitle.Location = New-Object System.Drawing.Point(18, 12)
$sectionTitle.Size = New-Object System.Drawing.Size(136, 24)
$connectionCard.Controls.Add($sectionTitle)

$connectionHint = New-Object System.Windows.Forms.Label
$connectionHint.Text = '自動検出、またはIPアドレスと接続用ポートを入力'
$connectionHint.Font = [System.Drawing.Font]::new('Meiryo UI', 9)
$connectionHint.ForeColor = $theme.Muted
$connectionHint.Location = New-Object System.Drawing.Point(164, 15)
$connectionHint.Size = New-Object System.Drawing.Size(650, 20)
$connectionCard.Controls.Add($connectionHint)

$ipLabel = New-Object System.Windows.Forms.Label
$ipLabel.Text = '接続先 IPv4'
$ipLabel.Font = [System.Drawing.Font]::new('Meiryo UI', 9, [System.Drawing.FontStyle]::Bold)
$ipLabel.ForeColor = $theme.Ink
$ipLabel.Location = New-Object System.Drawing.Point(20, 57)
$ipLabel.Size = New-Object System.Drawing.Size(104, 24)
$connectionCard.Controls.Add($ipLabel)

$ipBox = New-Object System.Windows.Forms.TextBox
$ipBox.Text = ''
$ipBox.Location = New-Object System.Drawing.Point(128, 52)
$ipBox.Size = New-Object System.Drawing.Size(390, 34)
$ipBox.Font = [System.Drawing.Font]::new('Meiryo UI', 10)
$ipBox.ForeColor = $theme.Ink
$ipBox.BackColor = $theme.White
$ipBox.BorderStyle = 'FixedSingle'
$ipBox.MaxLength = 15
$connectionCard.Controls.Add($ipBox)
$script:IpBox = $ipBox

function New-BridgeButton([string]$Text, [int]$X, [int]$Y, [int]$Width, [int]$Height, [System.Drawing.Color]$BackColor, [System.Drawing.Color]$ForeColor, [bool]$Primary = $false) {
    $button = New-Object System.Windows.Forms.Button
    $button.Text = $Text
    $button.Location = New-Object System.Drawing.Point($X, $Y)
    $button.Size = New-Object System.Drawing.Size($Width, $Height)
    $button.Font = [System.Drawing.Font]::new('Meiryo UI', 9, [System.Drawing.FontStyle]::Bold)
    $button.ForeColor = $ForeColor
    $button.BackColor = $BackColor
    $button.FlatStyle = 'Flat'
    $button.FlatAppearance.BorderSize = 0
    if ($Primary) { $button.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(163, 221, 211) } else { $button.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(235, 240, 247) }
    $button.UseVisualStyleBackColor = $false
    $button.Cursor = [System.Windows.Forms.Cursors]::Hand
    return $button
}

$ipDetectButton = New-BridgeButton '接続先を自動検出' 542 50 272 36 ([System.Drawing.Color]::FromArgb(231, 247, 244)) $theme.AccentDark
$connectionCard.Controls.Add($ipDetectButton)
$script:IpButton = $ipDetectButton

$ipHelp = New-Object System.Windows.Forms.Label
$ipHelp.Text = '見つからない場合は、Androidのワイヤレスデバッグ画面で確認して入力します。'
$ipHelp.Font = [System.Drawing.Font]::new('Meiryo UI', 8)
$ipHelp.ForeColor = $theme.Muted
$ipHelp.Location = New-Object System.Drawing.Point(128, 87)
$ipHelp.Size = New-Object System.Drawing.Size(680, 18)
$connectionCard.Controls.Add($ipHelp)

$portLabel = New-Object System.Windows.Forms.Label
$portLabel.Text = '接続用ポート'
$portLabel.Font = [System.Drawing.Font]::new('Meiryo UI', 9, [System.Drawing.FontStyle]::Bold)
$portLabel.ForeColor = $theme.Ink
$portLabel.Location = New-Object System.Drawing.Point(20, 115)
$portLabel.Size = New-Object System.Drawing.Size(104, 24)
$connectionCard.Controls.Add($portLabel)

$portBox = New-Object System.Windows.Forms.TextBox
$portBox.Text = ''
$portBox.Location = New-Object System.Drawing.Point(128, 110)
$portBox.Size = New-Object System.Drawing.Size(108, 30)
$portBox.Font = [System.Drawing.Font]::new('Meiryo UI', 10)
$portBox.ForeColor = $theme.Ink
$portBox.BackColor = $theme.White
$portBox.BorderStyle = 'FixedSingle'
$portBox.MaxLength = 5
$connectionCard.Controls.Add($portBox)
$script:PortBox = $portBox

$portButton = New-BridgeButton 'ポートを検出' 274 108 140 34 ([System.Drawing.Color]::FromArgb(239, 243, 249)) $theme.Ink
$connectionCard.Controls.Add($portButton)
$script:PortButton = $portButton

$portHint = New-Object System.Windows.Forms.Label
$portHint.Text = 'ワイヤレスデバッグの「接続用」ポート（ペア設定用とは別）'
$portHint.Font = [System.Drawing.Font]::new('Meiryo UI', 8)
$portHint.ForeColor = $theme.Muted
$portHint.Location = New-Object System.Drawing.Point(430, 115)
$portHint.Size = New-Object System.Drawing.Size(384, 22)
$connectionCard.Controls.Add($portHint)

$autoReconnect = New-Object System.Windows.Forms.CheckBox
$autoReconnect.Text = '接続が切れたら自動再接続（ポート再試行・mDNSで変更も確認）'
$autoReconnect.Checked = $true
$autoReconnect.Location = New-Object System.Drawing.Point(128, 148)
$autoReconnect.Size = New-Object System.Drawing.Size(660, 23)
$autoReconnect.Font = [System.Drawing.Font]::new('Meiryo UI', 9)
$autoReconnect.ForeColor = $theme.Ink
$autoReconnect.BackColor = $theme.White
$connectionCard.Controls.Add($autoReconnect)
$script:AutoReconnect = $autoReconnect

$qualityLabel = New-Object System.Windows.Forms.Label
$qualityLabel.Text = '画質モード'
$qualityLabel.Font = [System.Drawing.Font]::new('Meiryo UI', 9, [System.Drawing.FontStyle]::Bold)
$qualityLabel.ForeColor = $theme.Ink
$qualityLabel.Location = New-Object System.Drawing.Point(20, 179)
$qualityLabel.Size = New-Object System.Drawing.Size(104, 24)
$connectionCard.Controls.Add($qualityLabel)

$videoMode = New-Object System.Windows.Forms.ComboBox
$videoMode.DropDownStyle = 'DropDownList'
$videoMode.Location = New-Object System.Drawing.Point(128, 176)
$videoMode.Size = New-Object System.Drawing.Size(180, 28)
$videoMode.Font = [System.Drawing.Font]::new('Meiryo UI', 9)
[void]$videoMode.Items.Add('自動（端末→PC）')
[void]$videoMode.Items.Add('高画質')
[void]$videoMode.Items.Add('標準')
[void]$videoMode.Items.Add('低遅延')
$videoMode.SelectedIndex = 0
$connectionCard.Controls.Add($videoMode)
$script:VideoModeCombo = $videoMode

$clipboardSync = New-Object System.Windows.Forms.CheckBox
$clipboardSync.Text = 'クリップボード同期'
$clipboardSync.Checked = $true
$clipboardSync.Location = New-Object System.Drawing.Point(326, 179)
$clipboardSync.Size = New-Object System.Drawing.Size(190, 23)
$clipboardSync.Font = [System.Drawing.Font]::new('Meiryo UI', 9)
$clipboardSync.ForeColor = $theme.Ink
$clipboardSync.BackColor = $theme.White
$connectionCard.Controls.Add($clipboardSync)
$script:ClipboardSync = $clipboardSync

$recentDeviceLabel = New-Object System.Windows.Forms.Label
$recentDeviceLabel.Text = '最近の接続: なし'
$recentDeviceLabel.Font = [System.Drawing.Font]::new('Meiryo UI', 8)
$recentDeviceLabel.ForeColor = $theme.Muted
$recentDeviceLabel.Location = New-Object System.Drawing.Point(20, 209)
$recentDeviceLabel.Size = New-Object System.Drawing.Size(800, 18)
$connectionCard.Controls.Add($recentDeviceLabel)
$script:RecentDeviceLabel = $recentDeviceLabel

$operationLabel = New-Object System.Windows.Forms.Label
$operationLabel.Text = '2. 操作'
$operationLabel.Font = [System.Drawing.Font]::new('Meiryo UI', 10, [System.Drawing.FontStyle]::Bold)
$operationLabel.ForeColor = $theme.Ink
$operationLabel.Location = New-Object System.Drawing.Point(20, 364)
$operationLabel.Size = New-Object System.Drawing.Size(90, 22)
$form.Controls.Add($operationLabel)

$connectButton = New-BridgeButton '接続して画面を表示' 20 392 254 44 $theme.Accent $theme.White $true
$form.Controls.Add($connectButton)
$script:ConnectButton = $connectButton

$diagnosticButton = New-BridgeButton '接続診断' 286 392 160 44 ([System.Drawing.Color]::FromArgb(231, 247, 244)) $theme.AccentDark
$form.Controls.Add($diagnosticButton)
$script:DiagnosticButton = $diagnosticButton

$pairingButton = New-BridgeButton '無線ペア設定案内' 458 392 180 44 ([System.Drawing.Color]::FromArgb(231, 236, 244)) $theme.Ink
$form.Controls.Add($pairingButton)
$script:PairingButton = $pairingButton

$disconnectButton = New-BridgeButton '切断' 650 392 164 44 ([System.Drawing.Color]::FromArgb(231, 236, 244)) $theme.Ink
$form.Controls.Add($disconnectButton)

$transferButton = New-BridgeButton 'ファイルをAndroidへ' 20 442 190 42 ([System.Drawing.Color]::FromArgb(231, 236, 244)) $theme.Ink
$form.Controls.Add($transferButton)
$script:TransferButton = $transferButton

$adminButton = New-BridgeButton '管理者として起動' 224 442 178 42 ([System.Drawing.Color]::FromArgb(231, 236, 244)) $theme.Ink
$form.Controls.Add($adminButton)

$transferHint = New-Object System.Windows.Forms.Label
$transferHint.Text = '接続後にファイルを選び、Android側の保存先を指定できます。'
$transferHint.Font = [System.Drawing.Font]::new('Meiryo UI', 8)
$transferHint.ForeColor = $theme.Muted
$transferHint.Location = New-Object System.Drawing.Point(420, 453)
$transferHint.Size = New-Object System.Drawing.Size(394, 20)
$form.Controls.Add($transferHint)

$statusTitle = New-Object System.Windows.Forms.Label
$statusTitle.Text = '3. 接続状態'
$statusTitle.Font = [System.Drawing.Font]::new('Meiryo UI', 10, [System.Drawing.FontStyle]::Bold)
$statusTitle.ForeColor = $theme.Ink
$statusTitle.Location = New-Object System.Drawing.Point(20, 470)
$statusTitle.Size = New-Object System.Drawing.Size(120, 20)
$form.Controls.Add($statusTitle)

$statusLabel = New-Object System.Windows.Forms.Label
$statusLabel.Text = '待機中。接続先を確認しています。'
$statusLabel.Font = [System.Drawing.Font]::new('Meiryo UI', 9, [System.Drawing.FontStyle]::Bold)
$statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(59, 82, 110)
$statusLabel.BackColor = [System.Drawing.Color]::FromArgb(232, 238, 247)
$statusLabel.TextAlign = 'MiddleLeft'
$statusLabel.Padding = New-Object System.Windows.Forms.Padding(14, 0, 8, 0)
$statusLabel.Location = New-Object System.Drawing.Point(20, 492)
$statusLabel.Size = New-Object System.Drawing.Size(840, 34)
$form.Controls.Add($statusLabel)
$script:StatusLabel = $statusLabel

$transferProgress = New-Object System.Windows.Forms.ProgressBar
$transferProgress.Location = New-Object System.Drawing.Point(20, 530)
$transferProgress.Size = New-Object System.Drawing.Size(840, 12)
$transferProgress.Minimum = 0
$transferProgress.Maximum = 100
$transferProgress.Style = [System.Windows.Forms.ProgressBarStyle]::Continuous
$transferProgress.Visible = $false
$transferProgress.AccessibleName = 'ファイル転送の進捗'
$form.Controls.Add($transferProgress)
$script:TransferProgress = $transferProgress

$indicatorItems = @(
    [pscustomobject]@{ Title = 'ネットワーク接続'; Key = 'TcpStatusLabel' }
    [pscustomobject]@{ Title = 'Androidの認証'; Key = 'AdbStatusLabel' }
    [pscustomobject]@{ Title = 'Android画面'; Key = 'ScrcpyStatusLabel' }
)
$indicatorX = 20
foreach ($item in $indicatorItems) {
    $card = New-Object System.Windows.Forms.Panel
    $card.Location = New-Object System.Drawing.Point($indicatorX, 550)
    $card.Size = New-Object System.Drawing.Size(270, 62)
    $card.BackColor = $theme.White
    $card.BorderStyle = 'FixedSingle'
    $form.Controls.Add($card)
    $caption = New-Object System.Windows.Forms.Label
    $caption.Text = $item.Title
    $caption.Font = [System.Drawing.Font]::new('Meiryo UI', 8, [System.Drawing.FontStyle]::Bold)
    $caption.ForeColor = $theme.Muted
    $caption.Location = New-Object System.Drawing.Point(12, 7)
    $caption.Size = New-Object System.Drawing.Size(246, 17)
    $card.Controls.Add($caption)
    $value = New-Object System.Windows.Forms.Label
    $value.Text = '未確認'
    $value.AccessibleName = $item.Title
    $value.Font = [System.Drawing.Font]::new('Meiryo UI', 10, [System.Drawing.FontStyle]::Bold)
    $value.ForeColor = $theme.Ink
    $value.Location = New-Object System.Drawing.Point(12, 29)
    $value.Size = New-Object System.Drawing.Size(246, 24)
    $card.Controls.Add($value)
    Set-Variable -Name $item.Key -Value $value -Scope Script
    $indicatorX += 280
}

$logLabel = New-Object System.Windows.Forms.Label
$logLabel.Text = '4. 接続ログ'
$logLabel.Font = [System.Drawing.Font]::new('Meiryo UI', 9, [System.Drawing.FontStyle]::Bold)
$logLabel.ForeColor = $theme.Ink
$logLabel.Location = New-Object System.Drawing.Point(20, 620)
$logLabel.Size = New-Object System.Drawing.Size(100, 20)
$form.Controls.Add($logLabel)

$logHint = New-Object System.Windows.Forms.Label
$logHint.Text = '日時付きで自動保存'
$logHint.Font = [System.Drawing.Font]::new('Meiryo UI', 8)
$logHint.ForeColor = $theme.Muted
$logHint.Location = New-Object System.Drawing.Point(130, 622)
$logHint.Size = New-Object System.Drawing.Size(240, 18)
$form.Controls.Add($logHint)

$logBox = New-Object System.Windows.Forms.TextBox
$logBox.Multiline = $true
$logBox.ReadOnly = $true
$logBox.ScrollBars = 'Vertical'
$logBox.WordWrap = $false
$logBox.Font = [System.Drawing.Font]::new('Consolas', 9)
$logBox.BackColor = $theme.LogBg
$logBox.ForeColor = $theme.LogFg
$logBox.BorderStyle = 'None'
$logBox.Location = New-Object System.Drawing.Point(20, 644)
$logBox.Size = New-Object System.Drawing.Size(840, 90)
$form.Controls.Add($logBox)
$script:LogBox = $logBox

$footer = New-Object System.Windows.Forms.Label
$footer.Text = if ($script:OfflinePreview) { 'オフラインプレビュー：実機・ネットワーク接続なし' } else { 'ログ保存先は「設定」で変更できます' }
$footer.Font = [System.Drawing.Font]::new('Meiryo UI', 8)
$footer.ForeColor = $theme.Muted
$footer.Location = New-Object System.Drawing.Point(20, 747)
$footer.Size = New-Object System.Drawing.Size(840, 20)
$form.Controls.Add($footer)

$script:Timer = New-Object System.Windows.Forms.Timer
$script:Timer.Interval = 3000
$script:Timer.Add_Tick({ Invoke-BridgeAction '接続状態の監視' { Update-Monitor } })

$connectButton.Add_Click({ Invoke-BridgeAction 'Androidへの接続' { Connect-AndLaunch $false } })
$ipDetectButton.Add_Click({ Invoke-BridgeAction '接続先の検出' { [void](Discover-AndroidEndpoint) } })
$portButton.Add_Click({ Invoke-BridgeAction '接続ポートの検出' { Discover-Port } })
$diagnosticButton.Add_Click({ Invoke-BridgeAction '接続診断' { Invoke-ConnectionDiagnostics } })
$pairingButton.Add_Click({ Invoke-BridgeAction '無線ペア設定案内' { Show-WirelessPairingGuide } })
$transferButton.Add_Click({ Invoke-BridgeAction 'ファイル転送' { Send-SelectedFile } })
$disconnectButton.Add_Click({ Invoke-BridgeAction '切断処理' { Disconnect-Endpoint } })
$clipboardSync.Add_CheckedChanged({
    Invoke-BridgeAction 'クリップボード設定の保存' {
        if ($script:LoadingSettings -or $script:OfflinePreview) { return }
        [void](Save-BridgeSettings)
        if (-not $script:ClipboardSync.Checked) { Hide-ClipboardHint }
        $mode = if ($script:ClipboardSync.Checked) { '有効' } else { '無効' }
        Write-Log ('クリップボード同期設定を保存: ' + $mode)
    }
})
$adminButton.Add_Click({
    if ($script:Busy) { return }
    try {
        $arguments = '-NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $PSCommandPath + '"'
        Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -WorkingDirectory $PSScriptRoot -Verb RunAs | Out-Null
        Write-Log '管理者権限で別の画面を起動しました。'
        $form.Close()
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, '管理者として起動できません', 'OK', 'Error') | Out-Null
    }
})
$form.Add_Shown({
    Invoke-BridgeAction '起動時の初期化' {
    if ($script:OfflinePreview) {
        $script:IpBox.Clear()
        $script:PortBox.Clear()
        $script:IpBox.Enabled = $false
        $script:PortBox.Enabled = $false
        $script:IpButton.Enabled = $false
        $script:PortButton.Enabled = $false
        $script:ConnectButton.Enabled = $false
        $script:DiagnosticButton.Enabled = $false
        $script:PairingButton.Enabled = $false
        $script:TransferButton.Enabled = $false
        $disconnectButton.Enabled = $false
        $adminButton.Enabled = $false
        $disabledButtonBack = [System.Drawing.Color]::FromArgb(224, 229, 237)
        $disabledButtonFore = [System.Drawing.Color]::FromArgb(126, 139, 157)
        foreach ($button in @($script:IpButton, $script:PortButton, $script:ConnectButton, $script:DiagnosticButton, $script:PairingButton, $script:TransferButton, $disconnectButton, $adminButton)) {
            $button.BackColor = $disabledButtonBack
            $button.ForeColor = $disabledButtonFore
            $button.Cursor = [System.Windows.Forms.Cursors]::Default
        }
        $autoReconnect.Checked = $false
        $autoReconnect.Enabled = $false
        $videoMode.Enabled = $false
        $clipboardSync.Enabled = $false
        $connectionHint.Text = 'オフラインプレビュー：接続機能は無効'
        $logHint.Text = 'プレビュー中（ログは保存しません）'
        Set-Status 'オフラインプレビュー：端末には接続していません。' 'info'
        Set-Indicator $script:TcpStatusLabel '未接続' 'info'
        Set-Indicator $script:AdbStatusLabel '未接続' 'info'
        Set-Indicator $script:ScrcpyStatusLabel '停止中' 'info'
        $script:LogBox.Text = 'オフラインプレビュー — ADB・mDNSは未実行'
        return
    }
    [void](Load-BridgeSettings)
    [void](Load-RecentDevice)
    [void](Discover-AndroidEndpoint)
    $ip = $script:IpBox.Text.Trim()
    $activePort = Get-ActiveAdbPort $ip
    if ($activePort -gt 0) {
        $script:PortBox.Text = [string]$activePort
        $script:CurrentEndpoint = '{0}:{1}' -f $ip, $activePort
        $script:LastHadLink = $true
        $script:AutoReconnectArmed = $true
        Set-Status ('既存ADB接続を検出: ' + $script:CurrentEndpoint) 'ok'
        Write-Log ('既存接続からポートを検出: ' + $activePort)
    }
    else {
        Write-Log 'Bridgeを開始しました。mDNSを優先して接続先IPとポートを自動検出します。手入力もできます。'
    }
    Update-ConnectionIndicators
    $script:Timer.Start()
    }
})
$form.Add_FormClosing({
    $script:Timer.Stop()
    Hide-ClipboardHint
    if ($script:HintTimer) { $script:HintTimer.Dispose() }
    if ($script:HintOverlay -and -not $script:HintOverlay.IsDisposed) { $script:HintOverlay.Dispose() }
})

$menu = New-Object System.Windows.Forms.MenuStrip
$menu.AutoSize = $false
$menu.Location = New-Object System.Drawing.Point(0, 0)
$menu.Size = New-Object System.Drawing.Size(880, 24)
$menu.BackColor = $theme.White
$menu.ForeColor = $theme.Ink
$settingsMenu = New-Object System.Windows.Forms.ToolStripMenuItem('設定')
$logDirectoryMenu = New-Object System.Windows.Forms.ToolStripMenuItem('ログ保存先を変更...')
$logDirectoryMenu.Add_Click({ Invoke-BridgeAction 'ログ保存先の変更' { Change-BridgeLogDirectory } })
[void]$settingsMenu.DropDownItems.Add($logDirectoryMenu)
[void]$menu.Items.Add($settingsMenu)
$versionInfoMenu = New-Object System.Windows.Forms.ToolStripMenuItem('バージョン情報')
$versionInfoMenu.Add_Click({ Invoke-BridgeAction 'バージョン情報' { Show-BridgeAboutDialog } })
[void]$menu.Items.Add($versionInfoMenu)
$form.Controls.Add($menu)
$form.MainMenuStrip = $menu
foreach ($control in @($form.Controls)) {
    if ($control -ne $menu) { $control.Top += 24 }
}

Scale-BridgeControlTree $form $script:UiScale
$form.PerformLayout()

$identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
$script:IsAdministrator = $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
if ($script:IsAdministrator) {
    $adminButton.Text = '管理者権限で実行中'
    $adminButton.Enabled = $false
}

function ConvertTo-BridgeDiagnosticText([string]$Text) {
    if ($null -eq $Text) { return '詳細情報はありません。' }
    $safe = $Text -replace '[\r\n\t]+', ' '
    $safe = $safe -replace '\s{2,}', ' '
    $safe = [regex]::Replace($safe, '(?i)https?://[^\s/:@]+:[^\s/@]+@', '[認証情報付きURL]')
    $safe = [regex]::Replace($safe, '(?i)\b[A-Z]:[\\/].*$', '[ローカルパスと後続の詳細を省略]')
    $safe = [regex]::Replace($safe, '(?i)\\\\[^\\\s]+\\.*$', '[ネットワークパスと後続の詳細を省略]')
    $safe = [regex]::Replace($safe, '(?i)(?:/sdcard|/storage/emulated/0)/.*$', '[端末パスと後続の詳細を省略]')
    $safe = [regex]::Replace($safe, '(?i)\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b', '[メールアドレス]')
    $safe = [regex]::Replace($safe, '(?i)(?<![0-9a-f:])(?:[0-9a-f]{0,4}:){2,7}(?:[0-9a-f]{0,4}|(?:\d{1,3}\.){3}\d{1,3})(?:%[a-z0-9_.-]+)?(?![0-9a-f:])', '[IPアドレス]')
    $safe = [regex]::Replace($safe, '(?i)\b(?:\d{1,3}\.){3}\d{1,3}(?::\d{1,5})?\b', '[IPアドレス]')
    $safe = [regex]::Replace($safe, '(?i)\b(?:Basic|Bearer)\s+[A-Za-z0-9._~+/=-]+', '[認証情報]')
    $safe = [regex]::Replace($safe, '(?i)(?<key>["'']?(?:password|passwd|token|secret|api[_-]?key|authorization|credential)["'']?\s*[:=]\s*)("[^"]*"|''[^'']*''|[^\s,;]+)', '${key}[伏字]')
    $safe = [regex]::Replace($safe, '(?i)"[^"]+\.[A-Z][A-Z0-9]{0,7}"', '"[ファイル名]"')
    $safe = [regex]::Replace($safe, "(?i)'[^']+\.[A-Z][A-Z0-9]{0,7}'", "'[ファイル名]'")
    $safe = [regex]::Replace($safe, '(?i)\b[^\\/:*?"<>|\s,;()]+\.[A-Z][A-Z0-9]{0,7}\b', '[ファイル名]')
    if ([string]::IsNullOrWhiteSpace($safe)) { return '詳細情報はありません。' }
    if ($safe.Length -gt 2000) { $safe = $safe.Substring(0, 2000) + '…' }
    return $safe.Trim()
}

function Show-BridgeFatalError([object]$ErrorObject) {
    if ($script:OfflinePreview -or $script:FatalDialogActive) { return }
    $script:FatalDialogActive = $true
    $rawError = ''
    if ($ErrorObject -is [System.Management.Automation.ErrorRecord]) { $rawError = [string]$ErrorObject.Exception.Message }
    elseif ($ErrorObject -is [System.Exception]) { $rawError = [string]$ErrorObject.Message }
    else { $rawError = [string]$ErrorObject }
    $safeError = ConvertTo-BridgeDiagnosticText $rawError

    $windowsVersion = 'Windows ' + [Environment]::OSVersion.Version.ToString()
    try {
        $windowsInfo = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
        $edition = [string]$windowsInfo.ProductName
        $displayVersion = [string]$windowsInfo.DisplayVersion
        $build = [string]$windowsInfo.CurrentBuildNumber
        if ($edition) { $windowsVersion = $edition }
        if ($displayVersion) { $windowsVersion += ' ' + $displayVersion }
        if ($build) { $windowsVersion += ' (build ' + $build + ')' }
    }
    catch {}
    $windowsVersion = ConvertTo-BridgeDiagnosticText $windowsVersion

    $payload = [ordered]@{
        bridge_version = [string]$script:AppVersion
        windows_version = [string]$windowsVersion
        failed_stage = (ConvertTo-BridgeDiagnosticText ([string]$script:CurrentStage))
        error_content = $safeError
    }
    $preview = @(
        ('Bridgeバージョン: ' + $payload.bridge_version)
        ('Windowsバージョン: ' + $payload.windows_version)
        ('失敗した段階: ' + $payload.failed_stage)
        ('エラー内容: ' + $payload.error_content)
    ) -join [Environment]::NewLine

    $reportDialog = New-Object System.Windows.Forms.Form
    $reportDialog.Text = 'エラー診断レポート'
    $reportDialog.StartPosition = 'CenterParent'
    $reportDialog.FormBorderStyle = 'FixedDialog'
    $reportDialog.MaximizeBox = $false
    $reportDialog.MinimizeBox = $false
    $reportDialog.ShowInTaskbar = $false
    $reportDialog.ClientSize = New-Object System.Drawing.Size(650, 430)
    $reportDialog.Font = [System.Drawing.Font]::new('Meiryo UI', 9)
    $reportDialog.BackColor = [System.Drawing.Color]::White

    $reportIntro = New-Object System.Windows.Forms.Label
    $reportIntro.Text = 'Bridgeは予期しないエラーで終了します。送信する場合は、以下の内容を確認してください。'
    $reportIntro.Location = New-Object System.Drawing.Point(18, 16)
    $reportIntro.Size = New-Object System.Drawing.Size(614, 40)
    $reportDialog.Controls.Add($reportIntro)

    $reportText = New-Object System.Windows.Forms.TextBox
    $reportText.Multiline = $true
    $reportText.ReadOnly = $true
    $reportText.ScrollBars = 'Vertical'
    $reportText.WordWrap = $true
    $reportText.Text = $preview
    $reportText.Location = New-Object System.Drawing.Point(18, 64)
    $reportText.Size = New-Object System.Drawing.Size(614, 286)
    $reportText.Font = [System.Drawing.Font]::new('Meiryo UI', 9)
    $reportDialog.Controls.Add($reportText)

    $sendReportButton = New-Object System.Windows.Forms.Button
    $sendReportButton.Text = '診断レポートを送信'
    $sendReportButton.Location = New-Object System.Drawing.Point(300, 374)
    $sendReportButton.Size = New-Object System.Drawing.Size(190, 36)
    $sendReportButton.BackColor = [System.Drawing.Color]::FromArgb(188, 236, 228)
    $sendReportButton.FlatStyle = 'Flat'
    $sendReportButton.FlatAppearance.BorderSize = 0
    $sendReportButton.Add_Click({ $reportDialog.Tag = 'send'; $reportDialog.Close() })
    $reportDialog.Controls.Add($sendReportButton)

    $skipReportButton = New-Object System.Windows.Forms.Button
    $skipReportButton.Text = '送信せず終了'
    $skipReportButton.Location = New-Object System.Drawing.Point(500, 374)
    $skipReportButton.Size = New-Object System.Drawing.Size(132, 36)
    $skipReportButton.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $reportDialog.Controls.Add($skipReportButton)
    $reportDialog.CancelButton = $skipReportButton

    try {
        if ($script:Form -and -not $script:Form.IsDisposed) { [void]$reportDialog.ShowDialog($script:Form) }
        else { [void]$reportDialog.ShowDialog() }
        if ($reportDialog.Tag -eq 'send') {
            try {
                [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
                $jsonBody = ConvertTo-Json -InputObject $payload -Depth 3 -Compress
                $bodyBytes = [Text.Encoding]::UTF8.GetBytes($jsonBody)
                Invoke-RestMethod -Uri $script:DiagnosticEndpoint -Method Post -ContentType 'application/json; charset=utf-8' -Body $bodyBytes -TimeoutSec 15 -ErrorAction Stop | Out-Null
                [System.Windows.Forms.MessageBox]::Show('診断レポートを送信しました。Bridgeを終了します。', 'Bridge', 'OK', 'Information') | Out-Null
            }
            catch {
                [System.Windows.Forms.MessageBox]::Show('診断レポートを送信できませんでした。レポートを保存せずにBridgeを終了します。', 'Bridge', 'OK', 'Warning') | Out-Null
            }
        }
    }
    catch {}
    finally {
        $reportDialog.Dispose()
        try { if ($script:Form -and -not $script:Form.IsDisposed) { $script:Form.Close() } } catch {}
        try { [System.Windows.Forms.Application]::Exit() } catch {}
    }
}

function Invoke-BridgeFatalError([object]$ErrorObject) {
    if ($script:OfflinePreview -or $script:FatalDialogActive) { return }
    $mainForm = $script:Form
    if ($mainForm -and -not $mainForm.IsDisposed -and $mainForm.InvokeRequired) {
        try {
            $script:PendingFatalError = $ErrorObject
            $callback = [System.Action]{ Show-BridgeFatalError -ErrorObject $script:PendingFatalError }
            [void]$mainForm.Invoke($callback)
            return
        }
        catch {}
    }
    Show-BridgeFatalError -ErrorObject $ErrorObject
}

function Invoke-BridgeAction([string]$Stage, [scriptblock]$Action) {
    if ($script:OfflinePreview) { & $Action; return }
    $script:CurrentStage = $Stage
    try { & $Action }
    catch { Invoke-BridgeFatalError -ErrorObject $_ }
}

$script:BridgeThreadExceptionHandler = [System.Threading.ThreadExceptionEventHandler]{
    param($sender, $eventArgs)
    Invoke-BridgeFatalError -ErrorObject $eventArgs.Exception
}
[System.Windows.Forms.Application]::add_ThreadException($script:BridgeThreadExceptionHandler)
$script:BridgeUnhandledExceptionHandler = [System.UnhandledExceptionEventHandler]{
    param($sender, $eventArgs)
    Invoke-BridgeFatalError -ErrorObject $eventArgs.ExceptionObject
}
[AppDomain]::CurrentDomain.add_UnhandledException($script:BridgeUnhandledExceptionHandler)

[void][System.Windows.Forms.Application]::Run($form)
