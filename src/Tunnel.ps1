function Test-LoopTarget([string]$Target) {
    return ($Target.Length -lt 255 -and $Target -cmatch '\A[A-Za-z0-9_][A-Za-z0-9._-]*(?:@[A-Za-z0-9_][A-Za-z0-9._-]*)?\z')
}
function Get-LoopHosts {
    $path = Join-Path $HOME '.ssh\config'
    if (Test-Path -LiteralPath $path) {
        foreach ($line in [IO.File]::ReadAllLines($path)) {
            if ($line -match '^\s*Host[\s=]+(.+)$') {
                foreach ($entry in ($Matches[1].Split('#')[0] -split '\s+')) {
                    if (Test-LoopTarget $entry) { $entry }
                }
            }
        }
    }
}
function Start-LoopTunnel {
    param([string]$Target, [int]$LocalPort, [int]$RemotePort, [bool]$AutoProxy,
          [string]$Helper = (Join-Path $PSScriptRoot 'remote.py'))
    if (!(Test-LoopTarget $Target)) { throw '请填写 SSH 别名或 user@host。' }
    if ($LocalPort -lt 1 -or $LocalPort -gt 65535 -or $RemotePort -lt 1024 -or $RemotePort -gt 65535) {
        throw '本机端口范围为 1–65535，远端端口范围为 1024–65535。'
    }
    $ssh = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
    if (![Environment]::Is64BitProcess -and [Environment]::Is64BitOperatingSystem) {
        $ssh = Join-Path $env:SystemRoot 'Sysnative\OpenSSH\ssh.exe'
    }
    if (!(Test-Path -LiteralPath $ssh)) { throw '请在 Windows 可选功能中安装 OpenSSH 客户端。' }
    $probe = New-Object Net.Sockets.TcpClient
    try {
        $connect = $probe.BeginConnect('127.0.0.1', $LocalPort, $null, $null)
        if (!$connect.AsyncWaitHandle.WaitOne(900)) { throw 'Timeout' }
        $probe.EndConnect($connect)
    } catch { throw "本机端口 $LocalPort 无法连接，请开启 HTTP 代理或检查端口。" }
    finally { $probe.Dispose() }

    # Copy a readable helper to a private temporary directory. No shell interpolation of the target.
    $bytes = [IO.File]::ReadAllBytes($Helper)
    $command = 'umask 077; d=$(mktemp -d) || exit 1; ' +
        'trap ''rm -f -- "$d/remote.py"; rmdir -- "$d"'' EXIT; ' +
        'head -c ' + $bytes.Length + ' > "$d/remote.py" && python3 -u "$d/remote.py" ' +
        $RemotePort + ' ' + [int]$AutoProxy
    $options = '-T -o BatchMode=yes -o StrictHostKeyChecking=yes -o ExitOnForwardFailure=yes ' +
        '-o ConnectTimeout=12 -o ServerAliveInterval=15 -o ServerAliveCountMax=3 ' +
        '-o ForwardAgent=no -o ForwardX11=no -o ControlMaster=no -o ControlPath=none -o RemoteCommand=none '
    $start = New-Object Diagnostics.ProcessStartInfo
    $start.FileName = $ssh
    $start.Arguments = $options + "-R 127.0.0.1:$($RemotePort):127.0.0.1:$LocalPort -- $Target " +
        '"' + $command.Replace('"','\"') + '"'
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = [Text.Encoding]::UTF8
    $start.StandardErrorEncoding = [Text.Encoding]::UTF8
    $proc = [Diagnostics.Process]::Start($start)
    try {
        $proc.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
        $proc.StandardInput.BaseStream.Flush()
        return [pscustomobject]@{
            Process = $proc; Output = $proc.StandardOutput.ReadLineAsync()
            Errors = $proc.StandardError.ReadToEndAsync()
            Start = [datetime]::UtcNow; Ready = $false; Clean = $false
            Stopping = $false; Deadline = [datetime]::MaxValue; Failure = ''
        }
    } catch { $proc.StandardInput.Close(); $proc.Dispose(); throw }
}
function Send-LoopCommand($Session, [ValidateSet('CHECK','QUIT')][string]$Command) {
    if ($Session.Process.HasExited) { return }
    $bytes = [Text.Encoding]::ASCII.GetBytes($Command + [char]10)
    $Session.Process.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
    $Session.Process.StandardInput.BaseStream.Flush()
}
function Stop-LoopTunnel($Session) {
    if ($Session.Stopping) { return }
    $Session.Stopping = $true
    $Session.Deadline = [datetime]::UtcNow.AddSeconds(12)
    try { Send-LoopCommand $Session QUIT } catch { $Session.Process.StandardInput.Close() }
}
function Format-LoopFailure([string]$Message) {
    switch -Regex ($Message) {
        'Permission denied' { return '密钥认证失败。请先在终端配置 SSH 密钥或 ssh-agent。' }
        'Host key verification failed|IDENTIFICATION HAS CHANGED' { return '请先在终端核实 SSH 主机指纹，确认主机身份后再连接。' }
        'remote port forwarding failed' { return '远端端口已占用或禁止转发。请换个端口，或联系管理员。' }
        'python3: .*not found' { return '远端需要安装 Python 3.8 或更高版本。' }
        'ERROR BUSY' { return '远端账号已有自动代理。请先断开原来的连接。' }
        'ERROR LISTENER' { return '无法确认端口仅监听 127.0.0.1。请检查 sshd GatewayPorts 与 /proc。' }
        'ERROR UNSAFE_RC' { return '远端 .bashrc 或配置目录不适合自动修改。请关闭自动配置。' }
        'ERROR CHANGED' { return '远端 .bashrc 已变动。请检查 LoopBridge 标记和备份。' }
        default { return $Message.Trim() }
    }
}
# Poll asynchronous reads from the WPF dispatcher. No blocking reads on the UI thread.
function Read-LoopTunnel($Session) {
    $proc = $Session.Process
    while ($null -ne $Session.Output -and $Session.Output.IsCompleted) {
        $line = $Session.Output.GetAwaiter().GetResult()
        if ($null -eq $line) { $Session.Output = $null; break }
        $Session.Output = $proc.StandardOutput.ReadLineAsync()
        switch -Regex ($line) {
            '^LB1 READY$' { $Session.Ready = $true; 'READY' }
            '^LB1 CHECK 204$' { 'PASS' }
            '^LB1 WARN ' { 'WARN ' + $line.Substring(9) }
            '^LB1 ERROR ' { $Session.Failure = Format-LoopFailure $line; $Session.Deadline = [datetime]::UtcNow.AddSeconds(1) }
            '^LB1 BYE$' { $Session.Clean = $true; $Session.Deadline = [datetime]::UtcNow.AddMilliseconds(500) }
        }
    }
    if (!$Session.Ready -and !$Session.Stopping -and !$Session.Failure -and ([datetime]::UtcNow - $Session.Start).TotalSeconds -gt 26) {
        $Session.Failure = '连接超时。请先验证 SSH 登录及 Python 3 环境。'
        Stop-LoopTunnel $Session
    }
    if (!$proc.HasExited -and [datetime]::UtcNow -gt $Session.Deadline) {
        try { $proc.Kill() } catch [InvalidOperationException] { }
    }
    if ($proc.HasExited -and $null -eq $Session.Output -and $Session.Errors.IsCompleted) {
        $errors = ($Session.Errors.Result -split '\r?\n' | Where-Object { $_ -and $_ -notmatch '^Allocated port ' }) -join ' '
        if (!$Session.Clean -and !$Session.Failure) {
            if ($errors) { $Session.Failure = Format-LoopFailure $errors }
            elseif ($Session.Ready) { $Session.Failure = '隧道已中断。请重新连接并检查远端环境。' }
            elseif (!$Session.Stopping) { $Session.Failure = 'SSH 连接提前结束，请检查远端登录环境。' }
        }
        $proc.Dispose()
        'END'
    }
}
