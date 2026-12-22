param(
    [Parameter(Mandatory=$true)][string]$Target,
    [Parameter(Mandatory=$true)][ValidateRange(1,65535)][int]$LocalPort,
    [Parameter(Mandatory=$true)][ValidateRange(1024,65535)][int]$RemotePort
)
$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $PSScriptRoot '..')
. .\src\Tunnel.ps1
New-Item -ItemType Directory -Path build\test -Force | Out-Null
$helper = [IO.File]::ReadAllText("$PWD\tests\isolated.py") + "`n" + [IO.File]::ReadAllText("$PWD\src\remote.py")
$helper = $helper.Replace("emit('READY')", @'
assert str(Path.home()) == sandbox
        probe = 'source "$HOME/.bashrc"; test "$HTTPS_PROXY" = "http://127.0.0.1:%s"' % port
        subprocess.check_call(['bash', '--norc', '-c', probe])
        emit('READY')
'@)
$helper = $helper.Replace("emit('BYE')", @'
assert (Path.home() / '.bashrc').read_bytes() == b'# original\n[ -z "$PS1" ] && return\n'
    emit('BYE')
'@)
[IO.File]::WriteAllText("$PWD\build\test\remote.py",$helper,[Text.UTF8Encoding]::new($false))
$session = Start-LoopTunnel $Target $LocalPort $RemotePort $true "$PWD\build\test\remote.py"
$passed = $false
$done = $false
try {
    do {
        Start-Sleep -Milliseconds 100
        foreach ($eventName in (Read-LoopTunnel $session)) {
            Write-Output $eventName
            switch -Regex ($eventName) {
                '^READY$' { Send-LoopCommand $session CHECK }
                '^PASS$' { $passed = $true; Stop-LoopTunnel $session }
                '^WARN' { Stop-LoopTunnel $session }
                '^END$' { $done = $true }
            }
        }
        if (([datetime]::UtcNow - $session.Start).TotalSeconds -gt 45) { throw 'Timeout' }
    } until ($done)
} finally { if (!$done) { Stop-LoopTunnel $session } }
if ($session.Failure) { throw $session.Failure }
if (!$passed -or !$session.Clean) { throw 'Smoke test failed' }
Write-Output 'PASS: connection, isolated Bash proxy, TLS check, restore and disconnect'
