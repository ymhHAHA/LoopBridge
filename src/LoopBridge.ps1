param([string]$Preview, [switch]$TestUI)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
. "$PSScriptRoot\Tunnel.ps1"
$window = [Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText("$PSScriptRoot\Main.xaml"))
$iconPath = Join-Path $PSScriptRoot 'LoopBridge.ico'
if (Test-Path $iconPath) { $window.Icon = [Windows.Media.Imaging.BitmapFrame]::Create([Uri]::new($iconPath)) }
$ui = @{}
foreach ($id in ('Server','Inputs','LocalPort','RemotePort','LocalView','RemoteView','Toggle','Check','Copy','AutoProxy','Badge','State','Headline','Detail','Page')) {
    $ui[$id] = $window.FindName($id)
}
$script:active = $null
$script:quitting = $false
$profileDirectory = Join-Path $env:LOCALAPPDATA 'LoopBridge'
$settings = Join-Path $profileDirectory 'settings.json'
function Set-LoopInfo($Title, $Detail) {
    $ui.Headline.Text = $Title
    $ui.Detail.Text = $Detail
    $ui.Detail.ToolTip = $Detail
}
function Set-LoopState($Mode) {
    $ui.Inputs.IsEnabled = $Mode -eq 'idle'
    $ui.Toggle.IsEnabled = $Mode -ne 'stopping'
    $ui.Check.IsEnabled = $Mode -eq 'ready'
    $ui.Toggle.Background = '#08796F'
    switch ($Mode) {
        'idle' { $values = @('未连接','#E4EAF1','#536A7E','连接隧道') }
        'starting' { $values = @('连接中','#FBECCF','#855104','取消连接') }
        'ready' {
            $values = @('已连接','#D4F4E9','#056655','断开隧道')
            $ui.Toggle.Background = '#AA3B40'
        }
        'stopping' { $values = @('断开中','#FBECCF','#855104','正在断开…') }
    }
    $ui.State.Text = '●  ' + $values[0]
    $ui.Badge.Background = $values[1]
    $ui.State.Foreground = $values[2]
    $ui.Toggle.Content = $values[3]
}
function Format-LoopPort([string]$Text) {
    if (!$Text) { return '—' }
    return ':' + $Text
}
$ui.LocalPort.Add_TextChanged({ $ui.LocalView.Text = Format-LoopPort $ui.LocalPort.Text })
$ui.RemotePort.Add_TextChanged({ $ui.RemoteView.Text = Format-LoopPort $ui.RemotePort.Text })
if (!$Preview -and !$TestUI) {
    try {
        foreach ($aliasName in (Get-LoopHosts | Select-Object -Unique)) { [void]$ui.Server.Items.Add($aliasName) }
        if (Test-Path -LiteralPath $settings) {
            $saved = [IO.File]::ReadAllText($settings) | ConvertFrom-Json
            if (Test-LoopTarget $saved.Target) {
                $ui.Server.Text = $saved.Target
                $ui.LocalPort.Text = $saved.Local
                $ui.RemotePort.Text = $saved.Remote
                $ui.AutoProxy.IsChecked = [bool]$saved.Auto
            }
        }
    } catch { Set-LoopInfo '未能读取偏好设置' $_.Exception.Message }
}
$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(180)
function Disconnect-Loop {
    if (!$script:active) { return }
    Set-LoopState stopping
    Set-LoopInfo '正在断开' '等待服务器清理本次连接。'
    Stop-LoopTunnel $script:active
}
$ui.Toggle.Add_Click({
    if ($script:active) { Disconnect-Loop; return }
    try {
        $dest = $ui.Server.Text.Trim()
        if ($ui.LocalPort.Text -notmatch '^[0-9]{1,5}$' -or $ui.RemotePort.Text -notmatch '^[0-9]{1,5}$') {
            throw '请填写有效的端口数字。'
        }
        Set-LoopState starting
        Set-LoopInfo '正在连接' '检查本机代理、SSH 登录与远端监听地址…'
        $script:active = Start-LoopTunnel $dest $ui.LocalPort.Text $ui.RemotePort.Text $ui.AutoProxy.IsChecked
        $timer.Start()
    } catch {
        Set-LoopState idle
        Set-LoopInfo '连接失败' $_.Exception.Message
    }
})
$ui.Check.Add_Click({
    if (!$script:active) { return }
    try {
        Send-LoopCommand $script:active CHECK
        $ui.Check.IsEnabled = $false
        Set-LoopInfo '测试中' '正在通过远端隧道访问 www.google.com …'
    } catch { Set-LoopInfo '测试失败' $_.Exception.Message }
})
$ui.Copy.Add_Click({
    try {
        $port = [int]$ui.RemotePort.Text
        if ($port -lt 1024 -or $port -gt 65535) { throw '请填写正确的远端端口。' }
        [Windows.Clipboard]::SetText("http://127.0.0.1:$port")
        Set-LoopInfo '已复制远端 HTTP 代理地址' "http://127.0.0.1:$port"
    } catch { Set-LoopInfo '复制失败' $_.Exception.Message }
})
$timer.Add_Tick({
    try {
        foreach ($message in (Read-LoopTunnel $script:active)) {
            if ($script:active.Stopping -and $message -ne 'END') { continue }
            switch -Regex ($message) {
                '^READY$' {
                    Set-LoopState ready
                    if ($ui.AutoProxy.IsChecked) { Set-LoopInfo '隧道已连接' '重新打开远端 AI 工具或新建 SSH 会话，让代理生效。' }
                    else { Set-LoopInfo '仅转发端口' '复制地址，并在远端应用中配置 HTTP 和 HTTPS 代理。' }
                    try {
                        [void][IO.Directory]::CreateDirectory($profileDirectory)
                        $config = @{ Target = $ui.Server.Text.Trim(); Local = $ui.LocalPort.Text; Remote = $ui.RemotePort.Text; Auto = $ui.AutoProxy.IsChecked }
                        [IO.File]::WriteAllText($settings, ($config | ConvertTo-Json))
                    } catch { Set-LoopInfo '隧道已连接，偏好保存失败' $_.Exception.Message }
                }
                '^PASS$' {
                    $ui.Check.IsEnabled = $true
                    Set-LoopInfo '测试通过' 'Google HTTPS 返回 204，远端已通过本机代理访问外网。'
                }
                '^WARN ' {
                    $ui.Check.IsEnabled = $true
                    Set-LoopInfo '已连接，但 Google 测试未通过' $message.Substring(5)
                }
                '^END$' {
                    $timer.Stop()
                    $failure = $script:active.Failure
                    $script:active = $null
                    Set-LoopState idle
                    if ($failure) { Set-LoopInfo '连接结束' $failure }
                    else { Set-LoopInfo '已断开' '已关闭隧道。现有进程仍可能保留代理变量，请重新启动。' }
                    if ($script:quitting) { $window.Close() }
                }
            }
        }
    } catch {
        Set-LoopInfo '连接异常' $_.Exception.Message
        if ($script:active) { Stop-LoopTunnel $script:active }
    }
})
$window.Add_Closing({
    param($sender, $eventArgs)
    if ($script:active) {
        $eventArgs.Cancel = $true
        $script:quitting = $true
        Disconnect-Loop
    }
})
if ($Preview -or $TestUI) {
    if ($ui.LocalPort.Text -or $ui.RemotePort.Text -or $ui.LocalView.Text -ne '—' -or $ui.RemoteView.Text -ne '—') {
        throw 'Fresh profiles and previews must not contain preset ports'
    }
    Set-LoopState ready
    if (!$ui.Check.IsEnabled -or $ui.Inputs.IsEnabled) { throw 'UI validation failed' }
    Set-LoopState idle
    Set-LoopInfo '首次连接' '填写本机代理端口和空闲的远端端口。连接成功后仅在本机记住设置。'
    if ($Preview) {
        $page = $window.Content
        $page.Measure([Windows.Size]::new(528,1000))
        $size = [Windows.Size]::new(528,$page.DesiredSize.Height)
        $page.Arrange([Windows.Rect]::new($size))
        $page.UpdateLayout()
        $bitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new(528,[int]$size.Height,96,96,[Windows.Media.PixelFormats]::Pbgra32)
        $visual = New-Object Windows.Media.DrawingVisual
        $context = $visual.RenderOpen()
        $context.DrawRectangle($window.Background,$null,[Windows.Rect]::new($size))
        $context.Close()
        $bitmap.Render($visual)
        $bitmap.Render($page)
        $png = New-Object Windows.Media.Imaging.PngBitmapEncoder
        $png.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
        $stream = [IO.File]::Create($Preview)
        try { $png.Save($stream) } finally { $stream.Close() }
    }
    Set-LoopState idle
    if (!$ui.Inputs.IsEnabled -or $ui.Check.IsEnabled) { throw 'Invalid idle state' }
    Write-Output 'PASS: WPF controls and state changes'
    return
}
[void]$window.ShowDialog()
