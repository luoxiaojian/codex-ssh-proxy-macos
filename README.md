# Codex SSH Proxy for macOS

让 Linux 服务器上的 Codex CLI 和 VS Code Codex 扩展复用 Mac 的网络出口，同时不依赖 Clash。

默认方案由两部分组成：仓库自带的轻量 HTTP 代理只监听 Mac 回环地址；OpenSSH 把每台服务器的回环端口固定反向转发到这个代理。远端继续使用兼容性更好的 `HTTP_PROXY` / `HTTPS_PROXY`。

```text
服务器：Codex CLI / VS Code Codex 扩展
                  │
                  │ HTTP_PROXY / HTTPS_PROXY
                  ▼
       http://127.0.0.1:17890
                  │
                  │ OpenSSH fixed reverse forwarding
                  ▼
          Mac http://[::1]:7890
                  │
                  │ 仓库自带的 direct-http-proxy.py
                  ▼
             OpenAI / 互联网
```

默认模式不安装 Homebrew 包，不解析或接管 TLS，也不读取 Codex 登录信息。代理使用 Python 标准库，只允许访问公网 HTTP `80` 和 HTTPS CONNECT `443`，并拒绝回环、私网、链路本地、保留及组播地址。

本仓库是脱敏、配置驱动的 macOS 工作流。仓库中不保存服务器 IP、用户名、SSH 私钥、Codex 登录信息或 CA 文件。

## 工具和模式

| 命令 | 用途 |
| --- | --- |
| `codex-proxies` | 增删服务器、管理本地代理和隧道、检查状态及自动恢复 |
| `codex-proxy-configure-remote` | 幂等配置远端 HTTP 代理环境和可选 CA |
| `ssh-key-setup` | 独立配置 SSH 公钥免密登录；不读取或调用代理配置 |
| `codex-proxy-uninstall` | 卸载本地工具；默认保留配置 |

两种运行模式：

- `direct-http`：默认。运行仓库自带的本地代理，由 Mac 默认路由直接访问目标地址，不需要 Clash。
- `http-forward`：兼容模式。把 SSH 隧道接到 Mac 上已有的 HTTP/CONNECT 代理；Clash 只是可选实现之一。

旧版 `settings.conf` 没有 `PROXY_MODE` 时仍按 `http-forward` 解释，升级不会静默切断已有代理。新安装使用 `direct-http`。

换一台常开的 Mac，或接手已有连接问题？先读 **[Mac mini 隧道运维交接手册](docs/mac-mini-runbook.md)**：包含只读预检、逐台切换与回退、证书/扩展故障和慢下载复用。

补充资料：[设计说明](docs/design.md) · [旧方案迁移](docs/migration.md) · [安全说明](SECURITY.md)

## 1. 第一次配置

### 1.1 前提

Mac 需要：

- macOS 自带的 OpenSSH、`curl`、`launchd` 和 `plutil`
- `/usr/bin/ssh-copy-id`（仅使用独立的 `ssh-key-setup` 时需要）
- `/usr/bin/python3`；也可以在安装时用 `CODEX_PROXIES_PYTHON_BIN` 指定 Python 3
- 能通过默认路由或 VPN 直接访问 OpenAI/ChatGPT 域名
- VS Code 与 Remote - SSH 扩展（使用 IDE 时）

服务器需要：

- 能用密码登录一次以安装公钥，或者已经具备 SSH 密钥登录
- 常见 Linux Bash 或 Zsh 环境
- `curl`

建议使用普通开发用户，不要默认使用 `root`。

### 1.2 安装

```bash
git clone https://github.com/luoxiaojian/codex-ssh-proxy-macos.git
cd codex-ssh-proxy-macos
./scripts/install.sh
```

安装器会创建：

```text
~/.local/bin/codex-proxies
~/.local/bin/codex-proxy-configure-remote
~/.local/bin/ssh-key-setup
~/.local/bin/codex-proxy-uninstall
~/.local/libexec/codex-proxies/direct-http-proxy.py
~/.config/codex-proxies/settings.conf
~/.config/codex-proxies/servers.conf
~/Library/LaunchAgents/io.github.codex-direct-http-proxy.plist
~/Library/LaunchAgents/io.github.codex-ssh-proxy.plist
```

两个 LaunchAgent 分别负责本地代理存活和 SSH 隧道恢复。隧道代理运行常驻 supervisor，每隔 `RECOVERY_INTERVAL` 秒（默认 60）检查一次；它不依赖 GUI launchd 域的 `StartInterval` 调度，因此在该域进入 on-demand-only 模式时仍能持续工作。安装器本身不会修改 `~/.ssh/config`，也不会覆盖已有的 `settings.conf` 或 `servers.conf`；只有显式运行独立的 `ssh-key-setup` 才会添加或更新它自己的 SSH Host 块。

如果 `~/.local/bin` 不在 `PATH`：

```bash
export PATH="$HOME/.local/bin:$PATH"
```

不希望安装 LaunchAgent 时可执行 `./scripts/install.sh --no-launch-agent`。这种方式需要手动运行本地代理，也不会自动恢复隧道；安装器会输出对应命令。对已有安装重新执行该命令，也会停用并移除本项目的两个 LaunchAgent。

### 1.3 配置普通 SSH 别名和免密登录

新机器优先使用刚安装的独立工具，按“本地 SSH 名称、服务器 IP/域名、远端用户”的顺序执行：

```bash
ssh-key-setup dev-a DEV_A_HOST_OR_IP DEV_USER
```

系统 `ssh-copy-id` 会要求输入一次服务器密码并由 SSH 服务端直接校验；脚本本身不会读取、保存或记录密码。指定其他私钥或端口时：

```bash
ssh-key-setup dev-a DEV_A_HOST_OR_IP DEV_USER \
  --identity ~/.ssh/id_ed25519 \
  --port 22
```

工具不会生成、覆盖或上传私钥，只会安装对应公钥。公钥安装成功后，它会在 `~/.ssh/config` 顶部写入带标记的普通 `Host` 块，配置 `HostName`、`User`、`Port`、`IdentityFile` 和 `IdentitiesOnly`，然后分别通过原始地址和新别名验证密钥登录。修改前的配置保存在 `~/.ssh/config.ssh-key-setup.bak`。

`ssh-key-setup` 是完全独立的 SSH 工具：不读取 `~/.config/codex-proxies`，也不调用 `codex-proxies` 或 `codex-proxy-configure-remote`。已有的非托管同名 `Host` 会被拒绝，避免覆盖手工配置；重复运行工具自己创建的 Host 则会幂等更新。首次遇到主机密钥时使用 OpenSSH `accept-new`，已经变化的主机密钥仍会被拒绝。

不使用该工具时，也可以参考 [`templates/ssh-config.example`](templates/ssh-config.example) 手工配置普通 Host；不要在其中加入 `LocalForward`、`RemoteForward` 或 `DynamicForward`。

无论采用哪种方式，最后验证：

```bash
ssh -o BatchMode=yes dev-a 'echo SSH_KEY_OK'
ssh -G dev-a | grep -E '^(localforward|remoteforward|dynamicforward)'
```

第二条命令正常情况下不应输出内容。

### 1.4 检查 Mac 的直接出口

内置代理使用 socket 直接连接目标，不读取 `HTTP_PROXY`、`HTTPS_PROXY` 或 macOS 的 HTTP 代理设置。先绕过环境代理检查默认路由：

```bash
curl -q -sS --max-time 12 \
  --noproxy '*' \
  -o /dev/null -w 'HTTP %{http_code}\n' \
  https://api.openai.com/v1/models
```

此端点未携带凭据时预期返回 `401`。例如 `403` 表示能得到 HTTP 响应，但访问被拒绝，不能据此验收出口。

如果失败，请先恢复 Mac 的直接/VPN 路由，或使用后文的 `http-forward`。这些脚本不会实现 VMess、VLESS、Trojan 或 Shadowsocks 等协议。

### 1.5 接入服务器并建立隧道

确认 `ssh dev-a` 可以免密登录后，代理工具仍按原来的清晰边界分别执行：

```bash
# 只读预检通过后，才登记并建立隧道
codex-proxies preflight dev-a && codex-proxies add dev-a
codex-proxies status dev-a
```

`add` 会验证 SSH 别名、禁止已有转发、检查密钥登录，然后建立：

```text
server 127.0.0.1:17890 -> SSH -> Mac [::1]:7890
```

SSH 登录连接与代理隧道是不同进程。关闭 VS Code 或退出远端 Shell 不会关闭受管隧道。

### 1.6 配置远端环境

执行：

```bash
codex-proxy-configure-remote dev-a
```

脚本会：

- 把带标记的托管块写到 `~/.bashrc` 开头；Zsh 使用 `~/.zshenv`
- 更新 `~/.codex/.env`
- 设置大小写形式的 `HTTP_PROXY` 和 `HTTPS_PROXY`
- 设置 `NODE_USE_ENV_PROXY=1`，并清除继承的 `ALL_PROXY`
- 保留原内容，并在第一次修改时创建 `*.codex-proxy.bak`
- 通过 `127.0.0.1:17890` 发起真实 HTTPS 测试

这些变量会影响该远端用户后续启动的其他命令。若团队不接受用户级代理，应改成团队自己的进程级环境注入。

自动识别 Shell 失败时：

```bash
codex-proxy-configure-remote dev-a --shell bash
codex-proxy-configure-remote dev-a --shell zsh
```

### 1.7 可选：企业 CA

只有网络存在 TLS 解密、企业根证书或 Codex 明确报告证书错误时才需要自定义 CA。

```bash
openssl x509 -in "$HOME/company-root.pem" -noout -sha256 -fingerprint -dates
# 与管理员通过独立渠道给出的指纹匹配后，仅上传获准的公开根证书
codex-proxy-configure-remote dev-a --ca "$HOME/company-root.pem"
```

CA 会保存到服务器的 `~/.codex/mac-ca.pem`，并配置 `CODEX_CA_CERTIFICATE`、`SSL_CERT_FILE` 和 `NODE_EXTRA_CA_CERTS`。不要导出整个钥匙串，不要上传含私钥的 PEM，也不要把证书放进仓库。

### 1.8 Codex 与 VS Code Remote

重新连接 SSH，让新进程继承代理环境：

```bash
ssh dev-a
codex --version
codex login --device-auth
codex login status
```

把 [`templates/vscode-settings.jsonc`](templates/vscode-settings.jsonc) 中的 `remote.portsAttributes` 合并到 Mac 的 VS Code 用户设置。至少应忽略 `17890`：

```json
"remote.portsAttributes": {
  "7890": {
    "label": "Codex local HTTP proxy (do not forward)",
    "onAutoForward": "ignore"
  },
  "17890": {
    "label": "Codex remote proxy (do not forward)",
    "onAutoForward": "ignore"
  }
}
```

完全退出并重新打开 VS Code，使用普通别名连接，在远端安装 Codex 扩展。不要在 Ports 面板手动转发 `17890`。

### 1.9 验收

```bash
codex-proxies doctor dev-a
```

典型输出：

```text
macOS: OK
local proxy: OK (HTTP 401)
dev-a: SSH config OK
dev-a: key login OK
dev-a: running
dev-a: proxy OK (HTTP 401)
```

最后分别执行一次 Codex CLI 请求和 VS Code Codex 扩展请求。两条路径都成功才算完成。

### 1.10 使用已有的本地 HTTP 代理

当 Mac 不能直接访问目标地址，但已有可靠的 HTTP/CONNECT 代理时，先暂停受管链路，释放内置代理端口：

```bash
codex-proxies pause
```

再编辑 `~/.config/codex-proxies/settings.conf`：

```text
PROXY_MODE=http-forward
LOCAL_PROXY_HOST=::1
LOCAL_PROXY_PORT=7890
```

然后启动外部代理并执行：

```bash
codex-proxies resume
codex-proxies doctor
```

切换模式不会改变远端代理 URL，因此不需要重写远端环境。外部代理只需监听 Mac 回环地址；只监听 IPv4 时使用 `127.0.0.1`。

## 2. 多台服务器

新机器需要时先独立建立 SSH 免密登录：

```bash
ssh-key-setup dev-b DEV_B_HOST_OR_IP DEV_USER
```

然后与已有普通 SSH 别名一样，分别接入代理：

```bash
codex-proxies add dev-b
codex-proxy-configure-remote dev-b
codex-proxies doctor dev-b
```

每台服务器都有独立的回环网络命名空间，因此可以共同使用 `17890`。Supervisor 每轮都会读取最新的 `servers.conf`，增加服务器后不必重新安装。

移除远端环境和本地管理记录：

```bash
codex-proxy-configure-remote dev-b --remove
codex-proxies remove dev-b
```

`--remove` 不会删除 Codex 登录信息、CA、备份或其他非托管内容。

## 3. 日常使用

```bash
# 查看与测试全部隧道
codex-proxies status
codex-proxies test

# 只操作一台
codex-proxies restart dev-a
codex-proxies test dev-a

# 睡眠或切换网络后立即重连全部链路
codex-proxies restart
codex-proxies test
```

`stop` 只暂时停止隧道，自动恢复可能在下一轮重建。需要同时停用自动恢复、本地代理和所有隧道：

```bash
codex-proxies pause
```

恢复：

```bash
codex-proxies resume
```

修改 `settings.conf` 后执行 `codex-proxies restart`。如果修改 `RECOVERY_INTERVAL`，再执行一次 `codex-proxies resume` 以重启 supervisor；如果修改 `REMOTE_PROXY_PORT`，还要逐台重新运行 `codex-proxy-configure-remote`，并同步修改 VS Code 的端口忽略设置。

## 4. 排查

### 4.1 完整诊断

```bash
codex-proxies doctor
```

它会检查 Mac、配置的本地 HTTP 代理、SSH Host、密钥登录、Control Socket 和每台服务器的完整 HTTPS 链路。

按层检查：

```bash
# Mac 直接出口
curl --noproxy '*' -sS --max-time 12 \
  -o /dev/null -w 'HTTP %{http_code}\n' \
  https://api.openai.com/v1/models

# Mac 本地代理监听
lsof -nP -iTCP:7890 -sTCP:LISTEN

# 隧道与服务器监听
codex-proxies status
ssh dev-a 'ss -lntp | grep :17890'

# 完整链路
codex-proxies test dev-a
```

日志：

```bash
tail -n 100 ~/Library/Logs/codex-direct-http-proxy.error.log
tail -n 100 ~/Library/Logs/codex-proxies.error.log
```

### 4.2 `running` 但 `test` 失败

`running` 只证明 SSH Control Socket 存在。依次检查：

- `direct-http`：Mac 的直接出口、`/usr/bin/python3` 和本地代理错误日志
- `http-forward`：外部 HTTP 代理是否监听配置的地址和端口
- Mac 是否刚切换网络或从睡眠恢复
- 自定义 CA 是否有效
- 服务器是否安装 `curl`

```bash
codex-proxies restart dev-a
codex-proxies test dev-a
```

### 4.3 远端端口被占用

出现 `remote port forwarding failed for listen port 17890` 时，先查监听，再决定是否重建：

```bash
codex-proxies status dev-a
ssh -o ClearAllForwardings=yes dev-a "ss -H -ltnp 'sport = :17890'"
```

确认进程身份后停止旧隧道管理器。不要直接结束不明进程，也不要让两套工具同时占用 `17890`。

### 4.4 `Too many open files`

这通常是错误的双向端口转发形成循环，不应先提高 `ulimit -n`。

```bash
codex-proxies pause
lsof -nP -iTCP:17890 -sTCP:LISTEN
```

Mac 本机不应监听 `17890`；它只应出现在服务器回环地址。如果看到 VS Code 或 Code Helper：

1. 让 VS Code 忽略 `17890` 和 `7890`。
2. 停止 Ports 面板中的手动转发。
3. 确认普通 SSH Host 不含任何转发指令。
4. 重新连接后执行 `codex-proxies resume` 和 `codex-proxies doctor`。

不要再运行会制造回路的旧式命令：

```bash
ssh -R 7890:127.0.0.1:7890 dev-a
```

### 4.5 基础 SSH 或 VS Code 失败

```bash
ssh -o ClearAllForwardings=yes -vvv dev-a
```

如果基础 SSH 失败，应检查地址、端口、防火墙、用户名和私钥权限。命令行成功但 VS Code 失败时，查看 Remote - SSH 输出，并确认连接的是普通别名。

CLI 可用但扩展失败时，确认扩展安装在远端、托管环境块位于 Shell 的非交互式提前返回之前，然后完全关闭并重新连接远端窗口。可再次幂等执行：

```bash
codex-proxy-configure-remote dev-a
```

### 4.6 卸载

仅卸载本地命令和两个 LaunchAgent，保留配置：

```bash
codex-proxy-uninstall
```

连配置和日志一起清理：

```bash
codex-proxy-uninstall --purge
```

卸载不会修改服务器，也不会删除 `ssh-key-setup` 已写入 `~/.ssh/config` 的 Host 块或服务器上的公钥。需要时应先逐台运行 `codex-proxy-configure-remote dev-a --remove`；SSH Host 块和 `authorized_keys` 中的公钥应按实际使用情况分别手动移除。

## 仓库开发

```bash
make test
```

测试使用隔离的临时 HOME 和伪造的 SSH、curl、scp、launchctl，不连接真实服务器，也不修改当前用户配置。

## License

[MIT](LICENSE)
