# 从旧的手动反向转发方案迁移

不要让旧隧道管理器与本仓库同时运行。两者如果都监听服务器的同一端口，新的隧道会报告：

```text
remote port forwarding failed for listen port 17890
```

## 迁移步骤

1. 记录原方案使用的服务器别名、本地代理端口和远端端口。
2. 停止原来的后台 SSH、LaunchAgent、autossh 或终端中的 `ssh -R`。
3. 从供 VS Code 使用的普通 SSH Host 中删除 `RemoteForward`、`LocalForward` 和 `DynamicForward`。
4. 确认服务器端旧监听已经消失：

```bash
ssh YOUR_ALIAS 'ss -lntp | grep :17890 || true'
```

5. 安装本仓库并添加服务器：

```bash
./scripts/install.sh
codex-proxies add YOUR_ALIAS
codex-proxy-configure-remote YOUR_ALIAS
codex-proxies doctor YOUR_ALIAS
```

6. 把 VS Code 的 `7890` 和 `17890` 设置为不自动转发。
7. 分别验证 Codex CLI 与 VS Code Codex 扩展。

## 回退

本地回退：

```bash
codex-proxy-uninstall
```

远端移除本仓库管理的环境块：

```bash
codex-proxy-configure-remote YOUR_ALIAS --remove
```

配置脚本第一次修改远端文件时会保留 `*.codex-proxy.bak`。恢复备份前请先比较内容，避免覆盖迁移后产生的其他用户修改。
