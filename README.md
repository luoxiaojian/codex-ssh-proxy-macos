# Codex SSH Proxy for macOS

在 Mac 上运行 Clash（或其他 HTTP 代理），通过独立的 SSH 反向隧道，让 Linux 服务器上的 Codex CLI 和 VS Code Codex 扩展复用 Mac 的网络。

本仓库是一个脱敏、配置驱动的 macOS 工作流。仓库中不保存服务器 IP、用户名、SSH 私钥、Codex 登录信息或 CA 文件。

```text
服务器：Codex CLI / VS Code Codex 扩展
                  │
                  │ HTTP(S)_PROXY=http://127.0.0.1:17890
                  ▼
服务器：127.0.0.1:17890
                  │
                  │ SSH RemoteForward
                  ▼
Mac：[::1]:7890（Clash HTTP / Mixed 端口）
                  │
                  ▼
             OpenAI / 互联网
```

为什么使用两个端口：

- `7890` 是 Mac 上的本地代理端口。
- `17890` 是每台服务器自己的回环监听端口。
- VS Code 忽略这两个端口，避免自动端口转发形成 socket 循环。
- SSH 登录连接与代理隧道是不同进程；关闭 VS Code 或退出远端 Shell 不会误关隧道。

仓库中的主要工具：

| 命令 | 用途 |
| --- | --- |
| `codex-proxies` | 增删服务器、启动/停止隧道、状态检查和自动恢复 |
| `codex-proxy-configure-remote` | 幂等配置远端代理环境和可选 CA |
| `codex-proxy-uninstall` | 卸载本地工具；默认保留配置 |

> 支持范围：本地端限制为 macOS；远端脚本面向常见 Linux Bash/Zsh 环境。所有服务器必须支持 SSH 密钥登录。

补充资料：[设计说明](docs/design.md) · [从旧方案迁移](docs/migration.md) · [安全说明](SECURITY.md)

## 1. 第一次配置：接入第一台服务器

### 1.1 准备 Mac 和服务器

需要：

- macOS 自带的 OpenSSH、`curl`、`launchd` 和 `plutil`
- VS Code 与 **Remote - SSH** 扩展
- Clash 或其他提供 HTTP/Mixed 端口的本地代理
- 一台可通过 SSH 密钥登录的 Linux 服务器
- 服务器上的 `curl`

建议使用普通开发用户，不要默认使用 `root`。

### 1.2 配置普通 SSH 别名

先在 `~/.ssh/config` 中配置一个普通登录别名。可以参考 [`templates/ssh-config.example`](templates/ssh-config.example)：

```sshconfig
Host dev-a
    HostName DEV_A_HOST_OR_IP
    User DEV_USER
    IdentityFile ~/.ssh/id_ed25519
    IdentitiesOnly yes
    ServerAliveInterval 50
    ServerAliveCountMax 3
```

要求：

- `dev-a` 只是示例，请使用自己的别名。
- 必须能无密码、非交互式地使用 SSH 密钥登录。
- 这个 Host 中不能包含 `LocalForward`、`RemoteForward` 或 `DynamicForward`；隧道工具会在运行时动态添加反向转发。

验证：

```bash
ssh -o BatchMode=yes dev-a 'echo SSH_KEY_OK'
ssh -G dev-a | grep -E '^(localforward|remoteforward|dynamicforward)'
```

第二条命令正常情况下不应输出内容。

### 1.3 启动并检查 Clash

当前方案仍然需要一个本地 HTTP 代理。Clash 是默认示例，但可以换成其他兼容客户端。

默认配置要求代理监听 `[::1]:7890`：

```bash
lsof -nP -iTCP:7890 -sTCP:LISTEN
curl -sS --max-time 12 \
  --proxy 'http://[::1]:7890' \
  -o /dev/null -w 'HTTP %{http_code}\n' \
  https://api.openai.com/v1/models
```

未携带凭据时返回 `401` 是正常的；关键是收到 HTTP 状态码，而不是连接拒绝或超时。

不需要开启 Clash 的 **Allow LAN**。SSH 客户端是在 Mac 本机访问 `::1`，属于回环连接，不是局域网设备访问。

如果代理只监听 IPv4，请编辑安装后生成的 `settings.conf`：

```text
LOCAL_PROXY_HOST=127.0.0.1
```

使用 IPv4 时更要确保 VS Code 已忽略 `7890`，且该端口只有本地代理监听。

### 1.4 安装仓库工具

克隆仓库后执行：

```bash
git clone https://github.com/YOUR_ORG/codex-ssh-proxy-macos.git
cd codex-ssh-proxy-macos
./scripts/install.sh
```

安装内容：

```text
~/.local/bin/codex-proxies
~/.local/bin/codex-proxy-configure-remote
~/.local/bin/codex-proxy-uninstall
~/.local/libexec/codex-proxies/
~/.config/codex-proxies/settings.conf
~/.config/codex-proxies/servers.conf
~/Library/LaunchAgents/io.github.codex-ssh-proxy.plist
```

如果 `~/.local/bin` 不在 `PATH` 中，把它加入 Mac 的 Shell 配置：

```bash
export PATH="$HOME/.local/bin:$PATH"
```

安装器不会修改 `~/.ssh/config`，也不会覆盖已有的 `settings.conf` 或 `servers.conf`。

### 1.5 添加第一台服务器并建立隧道

先确保 Clash 已启动，然后执行：

```bash
codex-proxies add dev-a
```

`add` 会依次验证：

1. SSH 别名存在。
2. Host 没有预设端口转发。
3. SSH 密钥登录可用。
4. 将别名加入 `servers.conf`。
5. 创建服务器 `127.0.0.1:17890` → Mac `[::1]:7890` 的隧道。

检查：

```bash
codex-proxies status dev-a
```

### 1.6 配置服务器环境

默认情况下执行：

```bash
codex-proxy-configure-remote dev-a
```

脚本会在服务器上：

- 把一个带标记的代理块放到 `~/.bashrc` 开头；Zsh 用户使用 `~/.zshenv`
- 更新 `~/.codex/.env`
- 同时设置大小写形式的 HTTP(S) 代理变量
- 设置 `NODE_USE_ENV_PROXY=1`
- 保留原文件内容，并在第一次修改时创建 `*.codex-proxy.bak`
- 通过 `127.0.0.1:17890` 发起真实 HTTPS 测试

这些变量对该远端用户启动的其他命令也会生效。当隧道停止时，这些程序的外网访问也会失败；如果团队不接受用户级全局代理，应先改造为团队自己的进程级环境注入方案。

自动识别失败时可以指定远端 Shell：

```bash
codex-proxy-configure-remote dev-a --shell bash
codex-proxy-configure-remote dev-a --shell zsh
```

#### 可选：企业代理或私有 CA

只有网络存在 TLS 解密、企业根证书或 Codex 明确报告证书错误时才需要自定义 CA。

在 Mac 导出 PEM 后交给配置脚本：

```bash
security find-certificate -a -p > "$HOME/mac-ca.pem"
codex-proxy-configure-remote dev-a --ca "$HOME/mac-ca.pem"
```

CA 会上传到服务器的 `~/.codex/mac-ca.pem`。脚本随后设置：

```text
CODEX_CA_CERTIFICATE
SSL_CERT_FILE
NODE_EXTRA_CA_CERTS
```

不要把 PEM 文件放进仓库。

### 1.7 安装并登录 Codex

重新 SSH 登录，让新会话读取代理环境：

```bash
ssh dev-a
```

如果尚未安装 Codex，可以使用官方独立安装器：

```bash
curl -fsSL https://chatgpt.com/codex/install.sh | sh
```

也可以在已使用 NVM 的环境中安装 npm 包：

```bash
npm install -g @openai/codex
```

验证并在无界面服务器上登录：

```bash
codex --version
codex login --device-auth
codex login status
```

设备码属于短时凭据，不要截图或发送给他人。

### 1.8 配置 VS Code Remote

把 [`templates/vscode-settings.jsonc`](templates/vscode-settings.jsonc) 中的 `remote.portsAttributes` 合并进 Mac 的 VS Code 用户设置：

```json
"remote.portsAttributes": {
  "7890": {
    "label": "Local proxy (do not forward)",
    "onAutoForward": "ignore"
  },
  "17890": {
    "label": "Codex reverse proxy (do not forward)",
    "onAutoForward": "ignore"
  }
}
```

然后：

1. 完全退出并重新打开 VS Code。
2. 运行 **Remote-SSH: Connect to Host...**。
3. 选择普通别名 `dev-a`。
4. 在远端安装 Codex 扩展。
5. 打开远端项目并执行一次真实 Codex 请求。

不要在 VS Code 的 **Ports** 面板手动转发 `7890` 或 `17890`。

### 1.9 首次验收

在 Mac 执行：

```bash
codex-proxies doctor dev-a
```

预期包含：

```text
macOS: OK
local proxy: OK (HTTP 401)
dev-a: SSH config OK
dev-a: key login OK
dev-a: running
dev-a: proxy OK (HTTP 401)
```

最后分别验证：

- `ssh dev-a` 后运行一次 Codex CLI 请求
- VS Code Remote 连接 `dev-a` 后运行一次 Codex 扩展请求

只有两条路径都成功，首次配置才算完成。

## 2. 增加或移除服务器

### 2.1 增加服务器

假设增加 `dev-b`：

1. 在 `~/.ssh/config` 添加一个不含转发指令的普通登录别名。
2. 配置 SSH 公钥并验证非交互式登录。
3. 启动隧道并写入服务器列表：

```bash
codex-proxies add dev-b
```

4. 配置远端环境；需要自定义 CA 时增加 `--ca`：

```bash
codex-proxy-configure-remote dev-b
```

5. 安装/登录 Codex，并在 VS Code 远端安装扩展。
6. 验收新增服务器：

```bash
codex-proxies doctor dev-b
```

LaunchAgent 每次运行都会读取最新的 `servers.conf`，所以增加服务器后不需要重新安装或重新加载 LaunchAgent。

### 2.2 移除服务器

如果只是不再维护这台服务器的隧道：

```bash
codex-proxies remove dev-b
```

它会停止受控隧道，并从本地 `servers.conf` 删除别名，不会删除 SSH Host 或远端文件。

如果还要移除脚本写入的远端环境块，应在 SSH Host 仍然有效时先执行：

```bash
codex-proxy-configure-remote dev-b --remove
codex-proxies remove dev-b
```

`--remove` 会保留：

- Codex 登录信息
- `~/.codex/mac-ca.pem`
- 原始配置备份

服务器正式下线时，再按团队流程处理公钥、Codex 登录状态、CA 和 VS Code Server。不要自动删除仍可能被其他工具使用的凭据。

## 3. 日常开发时怎么使用

### 3.1 使用 SSH 和 Codex CLI

1. 启动 Clash；不需要开启 **Allow LAN**。
2. 直接使用普通别名登录：

```bash
ssh dev-a
codex
```

不需要手动执行 `ssh -R`，也不需要保持额外终端窗口。退出普通 SSH Shell 不会关闭后台隧道。

### 3.2 使用 VS Code Remote 和 Codex 扩展

1. 运行 **Remote-SSH: Connect to Host...**。
2. 选择普通别名，例如 `dev-a`。
3. 打开远端项目并使用远端安装的 Codex 扩展。

切换服务器时直接连接另一个普通别名即可。不要在 **Ports** 面板操作代理端口。

### 3.3 常用命令

```bash
# 查看全部隧道
codex-proxies status

# 验证每台服务器的完整代理链路
codex-proxies test

# 只操作一台服务器
codex-proxies restart dev-a
codex-proxies test dev-a

# Mac 睡眠或切换网络后立即恢复
codex-proxies restart
codex-proxies test
```

### 3.4 自动恢复和暂停

LaunchAgent 在登录时运行，并每 60 秒执行一次 `ensure`。隧道断开后会自动重建。

因此单独运行 `codex-proxies stop` 只是暂时停止；后台任务可能在下一轮检查时重新启动它。需要暂停全部隧道和自动恢复时使用：

```bash
codex-proxies pause
```

恢复：

```bash
codex-proxies resume
```

### 3.5 修改端口

编辑：

```text
~/.config/codex-proxies/settings.conf
```

支持的配置项见 [`config/settings.example.conf`](config/settings.example.conf)。修改后执行：

```bash
codex-proxies restart
```

如果修改了远端端口，还必须重新配置每台服务器：

```bash
codex-proxy-configure-remote dev-a
```

并同步修改 VS Code 的端口忽略设置。

## 4. 异常检查、常见问题及解决方案

### 4.1 一条命令做完整诊断

```bash
codex-proxies doctor
```

它会检查：

1. 本机是否为 macOS。
2. 本地 HTTP 代理是否可用。
3. SSH Host 是否误带转发配置。
4. 密钥登录是否可用。
5. 隧道 Control Socket 是否在线。
6. 每台服务器能否通过 `127.0.0.1:17890` 收到 OpenAI HTTP 响应。

### 4.2 按层手动检查

```bash
# 1. Mac 本地代理
lsof -nP -iTCP:7890 -sTCP:LISTEN

# 2. 隧道进程
codex-proxies status

# 3. 服务器监听端口
ssh dev-a 'ss -lntp | grep :17890'

# 4. 完整网络链路
codex-proxies test dev-a

# 5. Codex CLI
ssh dev-a 'codex --version && codex login status'
```

LaunchAgent 日志：

```bash
tail -n 100 ~/Library/Logs/codex-proxies.log
tail -n 100 ~/Library/Logs/codex-proxies.error.log
```

### 4.3 `Too many open files`

这通常是端口转发循环，不应先通过提高 `ulimit -n` 掩盖。

```bash
codex-proxies pause
lsof -nP -iTCP:7890 -sTCP:LISTEN
```

正常情况下，`7890` 只应由 Clash 或所选代理客户端监听。如果看到 VS Code 或 `Code Helper`：

1. 确认 VS Code 将 `7890` 和 `17890` 设置为 `onAutoForward: ignore`。
2. 在 **Ports** 面板停止这两个端口的手动转发。
3. 完全关闭相关 Remote SSH 窗口。
4. 确认普通 SSH Host 不含任何转发指令。
5. 重新打开 VS Code，然后执行：

```bash
codex-proxies resume
codex-proxies doctor
```

不要再运行旧式命令：

```bash
ssh -R 7890:127.0.0.1:7890 dev-a
```

### 4.4 `remote port forwarding failed for listen port 17890`

通常是旧隧道或其他进程占用了远端端口：

```bash
codex-proxies restart dev-a
ssh dev-a 'ss -lntp | grep :17890'
```

先确认监听进程身份，不要直接结束不明进程。如果另一套隧道管理器仍在运行，应先停止旧管理器；两套工具不能同时占用同一台服务器的 `17890`。

### 4.5 `running` 但 `test` 失败

`running` 只表示 SSH Control Socket 存在，不代表代理出口一定正常。依次检查：

- Clash 是否仍运行。
- Clash 是否仍监听 `::1:7890`。
- Mac 是否刚切换网络或从睡眠恢复。
- 自定义 CA 是否过期。
- 服务器是否安装 `curl`。

快速恢复：

```bash
codex-proxies restart dev-a
codex-proxies test dev-a
```

### 4.6 SSH 或 VS Code Remote 无法连接

先绕开所有转发，仅检查基础 SSH：

```bash
ssh -o ClearAllForwardings=yes -vvv dev-a
```

基础 SSH 失败通常与 Clash/Codex 代理无关，应检查服务器地址、SSH 端口、安全组、防火墙、用户名和私钥权限。

命令行 SSH 成功但 VS Code 失败时，查看 **Remote - SSH** 输出日志，并确认选择的是普通别名。

### 4.7 CLI 可用，但 VS Code Codex 扩展无法联网

检查：

1. Codex 扩展安装在 SSH 远端，而不是只安装在 Mac。
2. `~/.bashrc` 的托管代理块位于非交互式提前返回语句之前。
3. Zsh 用户使用的是 `~/.zshenv`。
4. 已完全关闭并重新连接远端窗口。
5. `codex-proxies test dev-a` 成功。

可以重新幂等执行：

```bash
codex-proxy-configure-remote dev-a
```

### 4.8 证书错误

```bash
ssh dev-a '
  test -r "$HOME/.codex/mac-ca.pem" &&
  head -n 1 "$HOME/.codex/mac-ca.pem" &&
  env | grep -E "CODEX_CA_CERTIFICATE|NODE_EXTRA_CA_CERTS|SSL_CERT_FILE"
'
```

PEM 第一行应为：

```text
-----BEGIN CERTIFICATE-----
```

重新上传并配置：

```bash
codex-proxy-configure-remote dev-a --ca "$HOME/mac-ca.pem"
```

### 4.9 卸载

卸载工具和 LaunchAgent，但保留服务器列表及设置：

```bash
codex-proxy-uninstall
```

连同本地配置和日志一起清理：

```bash
codex-proxy-uninstall --purge
```

卸载脚本不会自动清理服务器。需要时先逐台执行：

```bash
codex-proxy-configure-remote dev-a --remove
```

### 4.10 安全边界

- `servers.conf` 只保存 SSH 别名，不保存地址、用户名或密码。
- 远端代理只绑定 `127.0.0.1`，不要改成 `0.0.0.0`。
- 不要提交 SSH 私钥、`~/.codex/auth.json`、CA 文件或真实环境配置。
- 不要把密码写进脚本、README、Issue 或 CI Secret 以外的仓库文件。
- 分享日志前先检查服务器名、路径、token 和内部地址。
- 优先使用普通开发用户，并按需使用 `sudo`。

### 4.11 参考资料

- [Codex 环境变量](https://learn.chatgpt.com/docs/config-file/environment-variables)
- [Codex 身份认证](https://learn.chatgpt.com/docs/auth)
- [Codex CLI](https://learn.chatgpt.com/docs/codex/cli)
- [Codex IDE 扩展](https://learn.chatgpt.com/docs/codex/ide)
- [VS Code Remote SSH](https://code.visualstudio.com/docs/remote/ssh)
- [VS Code 网络与代理](https://code.visualstudio.com/docs/setup/network)

## 仓库开发

运行本地测试：

```bash
make test
```

测试使用隔离的临时 HOME 和伪造的 SSH/Curl/launchctl，不会连接真实服务器，也不会修改当前用户配置。GitHub Actions 在 `macos-latest` 上执行同一套测试。

## License

[MIT](LICENSE)
