# 从旧方案迁移

如果只是把**同一套管理器**从工作电脑交给常开的 Mac mini，不需要清理远端环境。请使用 [Mac mini 接管与回退手册](mac-mini-runbook.md)，不要在仍服务的主机上执行本页的卸载步骤。

不要让旧隧道管理器和本仓库同时监听服务器的同一端口，否则会出现：

```text
remote port forwarding failed for listen port 17890
```

## 从手动反向转发迁移

1. 记录服务器 SSH 别名、本地代理端口和远端端口。
2. 停止旧的后台 SSH、LaunchAgent、autossh 或终端中的 `ssh -R`。
3. 从普通 SSH Host 中删除 `RemoteForward`、`LocalForward` 和 `DynamicForward`。
4. 确认服务器旧监听消失：

```bash
ssh -o ClearAllForwardings=yes YOUR_ALIAS "ss -H -ltn 'sport = :17890'"
```

5. 安装、添加并配置：

```bash
./scripts/install.sh
codex-proxies add YOUR_ALIAS
codex-proxy-configure-remote YOUR_ALIAS
codex-proxies doctor YOUR_ALIAS
```

6. 让 VS Code 忽略 `17890` 和 `7890`，分别验证 Codex CLI 与 VS Code Codex 扩展。

## 从依赖 Clash 的旧版配置迁移

旧 `settings.conf` 没有 `PROXY_MODE` 时会继续使用 `http-forward`，不会在升级后自动抢占 Clash 的监听端口。迁移前先确认 Mac 默认路由或 VPN 可以直接访问目标：

```bash
curl -q --noproxy '*' -sS --max-time 12 \
  -o /dev/null -w 'HTTP %{http_code}\n' \
  https://api.openai.com/v1/models
```

收到预期的未认证 `401` 后：

1. 拉取新版仓库。
2. 编辑 `~/.config/codex-proxies/settings.conf`：

```text
PROXY_MODE=direct-http
LOCAL_PROXY_HOST=::1
LOCAL_PROXY_PORT=7890
```

3. 停止 Clash 或其他占用该地址和端口的进程。
4. 重新安装并重建链路：

```bash
./scripts/install.sh
codex-proxies restart
codex-proxy-configure-remote YOUR_ALIAS
codex-proxies doctor YOUR_ALIAS
```

重新运行远端配置是幂等的，并会清除可能遗留的 `ALL_PROXY`。远端仍使用 `HTTP_PROXY` / `HTTPS_PROXY`，不需要切换成 SOCKS。

如果不能立即停用外部代理，可以先换一个未占用的 Mac 回环端口，同时更新 `LOCAL_PROXY_PORT`，再执行安装和重启。

## 回退到外部 HTTP 代理

先暂停链路，释放内置代理的监听端口：

```bash
codex-proxies pause
```

再编辑设置：

```text
PROXY_MODE=http-forward
LOCAL_PROXY_HOST=::1
LOCAL_PROXY_PORT=7890
```

确保外部代理已监听，然后执行：

```bash
codex-proxies resume
codex-proxies doctor
```

管理命令会停掉内置代理。由于远端代理 URL 没变，通常不需要再次配置服务器。

## 完全卸载

先移除远端托管环境块：

```bash
codex-proxy-configure-remote YOUR_ALIAS --remove
```

再卸载 Mac 端：

```bash
codex-proxy-uninstall
```

远端脚本第一次修改文件时会保留 `*.codex-proxy.bak`。恢复备份前请先比较内容，避免覆盖迁移后产生的其他修改。
