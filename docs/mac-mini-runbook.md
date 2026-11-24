# Mac mini 隧道运维交接手册

给接手这份仓库的人或 Codex：**拿到仓库不等于获准切换隧道。** 如果任务只是熟悉项目，读本页和配置样例、运行 `make test` 就够了；不需要真实主机、SSH 密钥或 Codex 账号。收到具体连接问题时，只检查指定别名；确认所有者和影响后才修复。

## 先弄清三台机器各做什么

| 所在地 | 职责 | 不需要做什么 |
| --- | --- | --- |
| Mac mini（隧道所有者） | 以普通 macOS 用户运行本地 HTTP 代理和 SSH master；主动 SSH 到各台 Linux | 不需要公网入站端口，也不需要替 Linux 用户登录 Codex |
| Linux（开发机） | `sshd` 在回环地址接受代理请求；这里运行 CLI、VS Code Server 和远端 Codex 扩展 | 不对外开放代理端口；不复制其他用户的登录状态 |
| 工作电脑（VS Code 客户端） | Remote - SSH **直接连原来的 Linux 别名**；也可用普通 SSH | 不需要经 Mini 跳转，也不要再为已交接的别名运行隧道 |

默认请求路径：**Linux `127.0.0.1:17890` → SSH 反向转发 → Mini `[::1]:7890` → OpenAI**。SSH 是 Mini 发起的，HTTP 请求是 Linux 发起的。不同 Linux 可以都用 17890；同一台 Linux 上的同一端口只能有一个所有者，哪怕 SSH 别名或用户名不同。端口只绑定回环，但同机其他用户也可能借用这个出口，只接入受信任的服务器。

## 拿到仓库先看什么

| 要解决的问题 | 入口与判断 |
| --- | --- |
| 哪些机器、哪种出口？ | 已安装的所有者使用 `~/.config/codex-proxies/{settings,servers}.conf`。前者是模式、地址和端口，后者每行一个 SSH 别名。真实清单在仓库外；按需向用户索取，不从 Git 猜。 |
| 如何新增或移交？ | `codex-proxies preflight dev-a` 是只读的交接检查；`add` 才会登记并立即建隧道。`remove` 停止该 master 并从本机清单移除，不改 Linux 环境。 |
| 如何检查已经接管的机器？ | `status dev-a` 只查本机 Control Socket；`doctor dev-a` 同时查本地代理、SSH 登录、master 和远端 HTTPS。`test dev-a` 单独重测远端 HTTPS。三者均为 `codex-proxies` 子命令。 |
| 环境、证书是谁写的？ | `codex-proxy-configure-remote dev-a` 管理远端 shell 和 `~/.codex/.env` 中的标记块，首次修改前备份已有非空文件；它**不**安装 CLI、扩展或登录账号。 |

仓库入口：[管理器](../scripts/codex-proxies)、[远端环境脚本](../libexec/codex-proxies/remote-setup.sh)、[共用 HTTPS 探针](../libexec/codex-proxies/probe-https.sh)。用 `make test` 在隔离 HOME 和模拟传输上演练，不会访问真实服务器。

## 将来准备 Mini（不接管旧连接）

1. 选定一个普通 macOS 账户，在它的图形登录会话里安装，不用 `sudo`。用 `launchctl print "gui/$(id -u)" >/dev/null` 检查用户会话。LaunchAgent 不是登录前的系统服务；锁屏与注销不同。确认 Mini 接电时整机不睡眠、网络/VPN 可恢复，重启后有人能解锁 FileVault（如启用）并登录。只让显示器休眠不影响运行。
2. 从同一 Git 提交开始；不要复制旧 Mac 的 `~/.local`、LaunchAgent plist、`/tmp/codex-proxies-*`、钥匙串、私钥或整个 `~/.codex`。以仓库的 [settings 样例](../config/settings.example.conf) 为底，只带入需要的模式、主机和端口。把旧别名另存为私有交接清单，**不要提前填入 Mini 的生效 `servers.conf`**。
3. **仅在全新、没有本项目服务的 Mini 账户上**，可先运行下列准备命令。在已有服务的账户上，安装器会重新加载服务，`--no-launch-agent` 甚至会卸载已有的两个 LaunchAgent；不要用它来“看看状态”。

   ```sh
   make test
   ./scripts/install.sh --no-launch-agent
   export PATH="$HOME/.local/bin:$PATH"
   # 按实际出口编辑 ~/.config/codex-proxies/settings.conf，servers.conf 仍只保留注释
   ./scripts/install.sh
   ```

   新安装默认 `direct-http`：Mini 需有可执行的 Python 3 和可用的直连/VPN 路由。用 `curl -q --noproxy '*' -sS --max-time 12 -o /dev/null -w '%{http_code}\n' https://api.openai.com/v1/models` 检查直连。若必须经过已有 HTTP/CONNECT 代理，选 `http-forward` 并填写**该代理实际监听的地址和端口**；`::1` 和 `127.0.0.1` 不能互换假定。旧配置缺少 `PROXY_MODE` 时按 `http-forward` 处理。
4. Mini 要有自己的普通 SSH 别名和可用于非交互登录的密钥。向管理员从独立渠道核对主机指纹；只授权 **Mini 的公钥**。新别名可用 `ssh-key-setup dev-a HOST_OR_IP REMOTE_USER --identity /path/to/mini_key`；已有非托管别名沿用原配置，必要时由用户执行 `ssh-copy-id -i /path/to/mini_key.pub dev-a`。密码、密钥口令和首次主机信任由用户在终端处理；指纹变化要先核实。用 `ssh -G dev-a` 检查最终配置，普通别名（包括继承的 `Host *`）不得预置 `LocalForward`、`RemoteForward` 或 `DynamicForward`。
5. 在 Mini 执行 `codex-proxies preflight dev-a`。它不要求别名已登记，不启停服务，不修改清单、远端文件或已知主机记录。它验证 **Mini 的本地代理**、全新的公钥 SSH 连接，并让 Linux 用 `ss` 查**配置中的远端 TCP 端口**。旧 Mac 仍正常服务时，报告 `occupied` 并返回非零是预期的；不要为消除这条提示而停止旧连接。找不到 `ss`（iproute2）、主机未受信或观察失败也返回非零，不能当作端口空闲。

## 只有决定切换时才执行：一台一台，可原路回退

先选一台允许短时中断的机器。私下记录别名、旧所有者、实际远端端口；旧 Mac 上用 `doctor` 保留可用基线。确认 Mini 本地代理和 SSH 均通过，且两边配置的远端端口相同。与使用者约好窗口后：

| 顺序 | 在哪里执行 | 验收 / 停止条件 |
| --- | --- | --- |
| 1 | **旧 Mac**：`codex-proxies remove dev-a` | 只释放这一台并取消本机自动重建。不要用 `stop` 交接，下一轮巡检可能抢回；`pause` 会影响全部。不要运行远端环境的 `--remove`。 |
| 2 | **Mini**：`codex-proxies preflight dev-a` | 只有退出码为 0 且显示端口空闲才继续。忙、未知或者旧所有者无法确认：停在这里。检查是瞬时快照，不能预留端口。 |
| 3 | **Mini**：`codex-proxies add dev-a && codex-proxies doctor dev-a` | 手工添加和自动恢复共用同一个本机管理器。若 `add` 已登记但启动失败，修复后用 `start dev-a`，重复 `add` 不会重建已有条目。 |
| 4 | **Linux + 工作电脑**：分别用 CLI 和远端 Codex 扩展发一条“只回复 OK”的请求 | 端口、Linux 账户、证书都没变时，通常无需重新配置或登录。两条路径都有真实回复后，再交接下一台。 |

**回退顺序相反**：即使 Mini 的 `add` 报错，也先在 Mini 执行 `codex-proxies remove dev-a`，确认没有再次申请该端口；再在旧 Mac 确认远端监听已释放，执行 `codex-proxies add dev-a && codex-proxies doctor dev-a`。如旧版本没有 `preflight`，用下节的 Linux `ss` 命令核实。全程不删除远端 CA、账号、扩展或其他别名。不要仅靠把旧 Mac 合盖或临时 `pause` 作为长期移交。

## 排障：在哪一层失败，就在哪一层修

| 现象 / 证据 | 下一步 |
| --- | --- |
| 普通 SSH 通，Mini 的免密检查失败 | 从 Mini 发起新连接：`ssh -T -o BatchMode=yes -o ControlPath=none -o ClearAllForwardings=yes -o StrictHostKeyChecking=yes -o UpdateHostKeys=no dev-a true`。检查别名、目标用户、已核实的主机指纹，以及登录图形会话里的密钥是否已解锁。旧 Mac 或复用中的 SSH 连接能用，不代表 Mini 能用。 |
| Mini 本地探针失败 | 用 `lsof -nP -iTCP:7890 -sTCP:LISTEN` 看监听者和地址族。直连模式查 Mini 的实际出口和内置代理；外置模式查外置代理。未恢复本地出口前，重建远端隧道没有帮助。 |
| `remote port forwarding failed`，本机 `stopped` | 在 Linux 查 `ss -H -ltnp 'sport = :17890'`（换成实际端口）。有监听不等于本机拥有：可能是健康的旧 Mac、手工 `ssh -R`，也可能是断网后遗留的 SSH 会话。先到已知所有者核对 `status`、连接来源和自动恢复。不能只因看到 `sshd`、会话很老或没有子进程就杀进程。无法归属就交管理员；只有查明是废弃的**具体会话**、确认无其他用途且获准，才释放它。若无监听但建不起来，查服务端是否允许该用户反向转发。 |
| `running`，但 CLI/扩展仍超时 | `running` 只证明本机 master 响应。用 `test dev-a` 验证远端确实通过代理。能 SSH、甚至有监听，都不能证明 HTTP CONNECT 能通。单台确认归本机且获准修复时才 `codex-proxies restart dev-a`，随后重新 `doctor dev-a`。 |
| 探针返回 `407` / `403` / `429` | 看 **CONNECT** 与 **HTTP** 两列：CONNECT 407 是代理要求认证，不是 Codex 没登录；403/429 需分清是代理拒绝、目标访问策略还是限流。固定的匿名 models 请求预期 CONNECT 2xx、TLS=0、HTTP 401；它不是账号或模型调用成功的证明。 |
| `curl=60`、`77` 或扩展报证书错误 | 60 通常是证书验证失败，77 优先查 CA 文件路径、权限或格式。先看是哪一端失败，再核对信任链、证书有效期和系统时间。不要用 `curl -k`、关闭 Node TLS 校验或改全机信任来“修好”测试。 |
| CLI 好、VS Code 扩展失败 | 先确认 VS Code 左下角是目标 SSH 主机，扩展装在 **SSH: dev-a** 而非只在本地。查看“输出 → Remote - SSH / Codex”和远端扩展宿主日志。集成终端的环境不等于早已启动的扩展宿主。检查下节环境后重连 / `Developer: Reload Window`；仍复用旧进程时，先协调同一用户的其他窗口，再使用 `Remote-SSH: Kill VS Code Server on Host...` 后重连。 |
| `Too many open files`，或 Mac 意外监听远端端口 | 在**实际运行 VS Code 的工作电脑**合并 [端口忽略模板](../templates/vscode-settings.jsonc)，端口按现场替换；移除 Ports 面板里的重复转发。先消除转发回路，再谈文件描述符限制。 |
| 用户注销、系统重启或唤醒后断线 | 在 Mini 检查 `launchctl print "gui/$(id -u)/io.github.codex-ssh-proxy"`，内置模式另查 `io.github.codex-direct-http-proxy`。查看 `~/Library/Logs/codex-proxies.error.log` 及 `codex-direct-http-proxy.error.log`；分别核对用户会话、VPN/外置代理、无交互 SSH 和远端测试。服务已加载不等于流量可用。 |

需要复核时，在 **Linux** 上手工重现探针（默认端口；只输出状态，不带 token、不读 `.curlrc`，也不会因 `NO_PROXY=*` 绕开隧道）：

```sh
(
  set --
  if [ -r "$HOME/.codex/mac-ca.pem" ]; then set -- --cacert "$HOME/.codex/mac-ca.pem"; fi
  curl -q -sS --noproxy '' --proxy http://127.0.0.1:17890 "$@" \
    --connect-timeout 6 --max-time 15 -o /dev/null \
    -w 'CONNECT=%{http_connect} TLS=%{ssl_verify_result} HTTP=%{http_code}\n' \
    https://api.openai.com/v1/models
)
```

`HTTP=000` 不是 HTTP 状态；结合 curl 退出码区分拒绝连接（7）、超时（28）和 TLS。若只有 ChatGPT 登录或请求失败，可用同样参数检查错误中实际涉及的官方 HTTPS 域名，只访问公开入口，不重放带凭据的请求；不要把该入口的状态码当作 models 的预期值。

## 新增 Linux 主机：环境、证书、人工认证

1. 免密 SSH 核对后，在所有者 Mac 走 `preflight → add → codex-proxy-configure-remote dev-a → doctor`。远端要有 `curl`；预检另需 `ss`。配置脚本给 Bash 的 `~/.bashrc` 或 Zsh 的 `~/.zshenv` **开头**和 `~/.codex/.env` 写托管块；自定义 shell 选择用 `--shell bash|zsh`。大小写 HTTP(S) 代理指向远端回环、回环在 `NO_PROXY` 内，shell 清除旧 `ALL_PROXY`。不要手工追加第二套冲突的变量。
2. **只有需要企业 CA 时**才配置。向管理员获取允许分发的**单个公开根 CA**，从独立渠道核对 SHA-256 指纹、有效期和 `CA:TRUE`。例如 `openssl x509 -in company-root.pem -noout -sha256 -fingerprint -dates`。此命令只读第一张证书；确认文件只有一张证书，没有私钥。不要导出整个钥匙串。源文件在 Mac 时，用 `codex-proxy-configure-remote dev-a --ca /approved/path/company-root.pem`。工具在联网前拒绝夹带私钥块或非证书内容的 PEM，但不代替指纹/用途核验；上传会写入或覆盖远端指定文件，已有不同 CA 时先确认。
3. 若用户已把核实的公有 CA 放在 **Linux** 的 `~/mac-ca.pem`，脚本实际查的是 **`~/.codex/mac-ca.pem`**。在目标用户下创建 `~/.codex`（0700）；目标尚不存在时 `install -m 600 "$HOME/mac-ca.pem" "$HOME/.codex/mac-ca.pem"`，已存在则先比对指纹。再在 Mac 重跑远端配置。shell 设置 `NODE_EXTRA_CA_CERTS`、`SSL_CERT_FILE`、`CODEX_CA_CERTIFICATE`，后两者也写进 Codex 的 `.env`。**重新建立 SSH 和远端扩展宿主进程**后再测。如果怀疑未继承，只对自己已确认的扩展宿主 PID 用 `grep -zFxq 'HTTPS_PROXY=http://127.0.0.1:17890' "/proc/$pid/environ"` 查该值；别打印整个环境。
4. 在新的 **Linux SSH 会话**中执行 `command -v codex`、`codex --version`。缺 CLI 才按 [OpenAI 的 Linux 安装说明](https://developers.openai.com/codex/cli/)安装对应架构的 CLI，优先普通用户目录；安装后再次核对 PATH 和版本。需要时由**用户本人**执行 `codex login --device-auth` 并在浏览器完成授权，再运行 `codex login status`。若组织未允许设备码，向管理员确认[可用的登录方式](https://developers.openai.com/codex/auth/)；不让用户把密码、设备码、API key 或 `auth.json` 发给接手人。已有有效登录无需重登。
5. 在工作电脑的 Remote 窗口安装 [OpenAI Codex 扩展](https://developers.openai.com/codex/ide/)（`openai.chatgpt`），确认显示在远端。不要以 Mac 上 `code --list-extensions` 或 Linux 上 `codex --version` 代替远端扩展验收。最后分别用 CLI 和扩展发出最小请求。

## 下载很慢时，如何复用一台已就绪的 Linux

- **先匹配再搬。** 在可信来源和目标分别看 `uname -srm`、libc/CPU 兼容性、`codex --version`；VS Code Server 以工作电脑的 `code --version` 和 Remote - SSH **实际请求的 commit、渠道、平台**为准，扩展核对 ID、版本、Linux 架构及依赖。不要把 Mac 的二进制、另一 CPU 平台的包或“差不多”的 Server 版本复制过去。
- **优先复制原始安装包，而不是安装现场。** 白名单只含官方 CLI 发布包、对应 commit 的 Server 包和可信来源的 VSIX（包括实际需要的依赖/语言包）。若源机只有 standalone 的版本化 release，可以复用已核实的那一个 release，不是整个 `~/.codex`。用 Mini 作传输中转，不把任何 SSH 私钥或 agent 转发给源机。例如在两边已建好的私有暂存目录之间传单个制品：`scp -3 -o ClearAllForwardings=yes dev-b:transfer/codex-linux.tar.gz dev-a:transfer/codex-linux.tar.gz`（文件名替换为实际制品，确保目标名空闲）。用两端 `sha256sum` 比对，能获得官方校验值/签名时一并核实；两份摘要一致只说明传输一致。
- **VS Code 卡在下载 Server / 扩展时先看 Remote - SSH 日志。** 支持的做法是在工作电脑用 `remote.SSH.localServerDownload` 设为 `always`，让客户端下载匹配版本再传；远端窗口用 `Extensions: Install from VSIX...` 安装匹配包，随后核对远端安装位置。见 [Microsoft Remote FAQ](https://code.visualstudio.com/docs/remote/faq)。若从可信源机的 `~/.vscode-server/data/CachedExtensionVSIXs/` 找到无后缀包，先核对扩展身份，复制到**缓存外**的私有暂存目录并命名为 `.vsix`，不要改缓存或伪造扩展注册表。安装后重连并发真实请求。
- **不克隆运行状态。** 不复制整棵 `~/.vscode-server`、运行中 Server 的 PID/日志/socket、`globalStorage`、扩展注册表、远端 shell 配置、`.env`、`auth.json`、会话历史或证书库。目标已经有其他版本或资料时不覆盖；架构、来源或版本对不上，回到官方安装路径。

交接记录只需：**别名（私下）、哪一层失败、已验证到哪一层、改了什么、还需要谁认证**。区分“网络已通”“用户已登录”“CLI 和 IDE 均实际可用”；不要把真实主机清单、未脱敏日志、PEM 或凭据写回仓库。更多边界见 [SECURITY.md](../SECURITY.md)。
