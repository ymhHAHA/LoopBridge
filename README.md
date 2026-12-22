# LoopBridge

让 Linux 服务器上的 AI 工具通过 SSH 反向隧道使用 Windows 电脑上的 HTTP 代理。无需管理员权限，无需在服务器安装常驻服务。

## 安装与使用

1. 在 Windows 10/11 x64 上双击 `LoopBridge-1.0.0-windows-x64.msi`，然后从开始菜单打开 **LoopBridge**。便携版请完整解压 ZIP，再双击 `LoopBridge.cmd`。
2. 启动电脑上的代理客户端，在客户端设置中找到本机 HTTP 或混合端口。纯 SOCKS5 端口不适用。
3. 在终端运行 `ssh dev-server`，把 `dev-server` 换成你的主机别名。向管理员核实首次连接的主机指纹，确认可以用密钥或 ssh-agent 免交互登录。输入 `exit` 返回。
4. 在工具中选择主机，或填写 `user@host`。首次使用时填写本机代理端口，并选择一个空闲的远端监听端口，再点 **连接隧道**。成功后会记住上次的主机、端口和勾选项。下次直接点连接即可。
5. 点 **测试连接**，远端会通过隧道请求 `https://www.google.com/generate_204` 并验证 HTTPS 证书。网络测试通过后，重新打开远端 AI 程序或重新连接远端工作区。测试无需登录，不验证模型权限。
6. 使用期间保持工具、电脑网络和本机代理运行。点 **断开隧道** 或关闭窗口，会请求移除临时设置并关闭转发。旧进程会保留启动时的环境变量，断开后请重启这些进程。

仓库中的 `docs/preview.png` 是界面示例。软件和安装包未签名。请从可信来源获取，并与发布者提供的 SHA-256 校验值核对。遵循设备的 Windows 应用和 PowerShell 执行策略，受管设备若不允许运行未签名脚本，请联系管理员签署或部署。

## 环境要求

- 本机使用 Windows 自带的 OpenSSH Client、Windows PowerShell 5.1 和 WPF。无需在 Windows 上安装 Python 即可使用发行包。
- 远端需要 Linux、Python 3.8+、可读的 `/proc/net/tcp`、标准 shell 工具和可用的 SSH 远端端口转发。建议使用 Bash。自动配置要求实际启动器会读取 `~/.bashrc`。
- 服务器应允许远端转发，且 `GatewayPorts no` 或 `clientspecified`。**请勿在强制对外监听的服务器上使用**。工具会在建立转发后检查监听地址，发现非 IPv4 回环监听即退出。即使只绑定回环地址，同一服务器上的其他用户也可使用端口。请只在可信服务器使用。
- 从 `%USERPROFILE%\.ssh\config` 的普通 Host 条目读取候选主机。非默认端口、跳板机、密钥文件等使用现有 SSH 配置。通配符及 Include 内的别名可手动输入。已有 RemoteForward 也会跟随 SSH 连接生效，建议为工具配置独立的别名，避免冲突。示例中请替换主机、用户和端口。

```sshconfig
Host dev-server
    HostName server.example.org
    User developer
    IdentityFile ~/.ssh/id_ed25519
```

## 作用范围与恢复

首次启动不预设端口。连接后，远端回环地址上的指定端口会转发到本机回环地址上的代理端口。软件不更改系统路由或本机 SSH 配置，不收集密码、密钥或模型令牌。SSH 仍由系统客户端负责认证。偏好保存在 `%LOCALAPPDATA%\LoopBridge\settings.json`。

- 勾选 **临时为远端 Bash 设置代理** 后，工具在远端登录账号的 `~/.bashrc` 开头添加带有 LoopBridge 标记且受会话锁保护的片段。它会影响该账号所有新建且读取该文件的 SSH 会话，包括其他电脑连接的会话。共享账号建议取消勾选。只处理普通文件，不跟随 .bashrc 符号链接。
- 片段设置大小写两种 HTTP_PROXY、HTTPS_PROXY 和 NO_PROXY，绕过回环、常见内网及元数据地址。使用环境变量的客户端才会跟随代理，后续配置可能覆盖变量。不会代理全部 TCP、UDP 或容器流量。
- 取消勾选可只转发端口。点 **复制地址**，在远端应用的代理设置中粘贴地址，或在远端 Bash 的当前终端按实际端口设置：

```bash
read -rp '请输入在 LoopBridge 中填写的远端端口 ' remote_port
export http_proxy="http://127.0.0.1:$remote_port"
export https_proxy="$http_proxy" HTTP_PROXY="$http_proxy" HTTPS_PROXY="$http_proxy"
export no_proxy=localhost,127.0.0.1,::1 NO_PROXY=localhost,127.0.0.1,::1
curl -sS -o /dev/null -w '%{http_code} via %{remote_ip}:%{remote_port}\n' https://www.google.com/generate_204
```

- 工具将可审阅的 `remote.py` 传到远端独立临时目录。正常结束后删除脚本和临时目录，只从 .bashrc 移除自己的片段。首次修改已有文件时的备份在 `~/.config/loopbridge/bashrc.before`。锁文件会保留，锁在进程退出时释放。
- 异常退出后远端可能需要等待 SSH 发现断线。助手退出即使残留片段失效，下一次开启自动配置并正常断开会清理完整标记。若文件手动改过，请检查 `# >>> LoopBridge managed proxy >>>` 与 `# <<< LoopBridge managed proxy <<<` 之间的内容，保留个人改动。不要用旧备份直接覆盖新内容。
- 端口被占用时，换一个 1024–65535 的空闲远端端口。SSH 登录失败请先在终端检查 `ssh -o BatchMode=yes dev-server true`。测试失败请核对本机代理端口、网络规则和远端 CA 证书。网络中断后请重新连接。
- 卸载前先断开。安装版从 Windows 的“已安装的应用”中卸载，便携版可直接移除解压目录。偏好、远端备份与锁文件保留供用户自行决定是否删除。

## 开发与验证

在 Windows x64 仓库根目录运行。打包需要 CPython 3.12 x64 自带的 msilib，3.13 已移除此模块。发行物写入 dist。

```powershell
powershell.exe -NoProfile -STA -File .\src\LoopBridge.ps1 -TestUI
powershell.exe -NoProfile -File .\tests\smoke.ps1 -Target dev-server
python build.py
```

集成测试使用临时 HOME 验证 SSH 隧道、Bash 代理、Google HTTPS 探测和还原。请选用允许测试的服务器，并按提示输入本机代理端口和空闲的远端端口。在 Linux 仓库根目录运行 `python3 tests/test_remote.py` 可独立测试文件保护和端口检查。
