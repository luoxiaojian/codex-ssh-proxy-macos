# 设计说明

## 为什么不把 `RemoteForward` 写进普通 SSH Host

VS Code Remote SSH 与终端都使用普通 SSH Host。如果该 Host 自带 `RemoteForward`：

- 每次普通 SSH 或 VS Code 连接都会再次申请同一个远端端口。
- VS Code 可能把检测到的远端端口自动转发回 Mac。
- 当远端和本地都使用 `7890` 时，错误的自动转发可能覆盖 Clash 的监听或形成转发环路。

本仓库只在 `codex-proxies` 启动的后台 SSH master 上动态添加 `-R`。普通 SSH 与 VS Code 仍然使用原始登录别名，但不会携带反向转发。

## 为什么服务器使用 `17890`

本地和远端使用不同端口可以降低误配置风险：

```text
remote 127.0.0.1:17890 -> local [::1]:7890
```

即使 VS Code 误处理远端 `17890`，它也不会直接覆盖本地代理的 `7890`。README 仍要求 VS Code 忽略两个端口，形成第二层保护。

## 为什么本地目标默认使用 `::1`

SSH 客户端运行在 Mac 上，它访问的是本机回环地址。IPv6 回环地址与常见的 VS Code IPv4 自动转发监听进一步隔离。

如果代理客户端只监听 IPv4，可以在 `settings.conf` 中使用 `127.0.0.1`。这时必须确认 VS Code 的端口忽略配置已经生效。

## 为什么不需要 Allow LAN

`Allow LAN` 控制其他局域网设备能否访问代理。SSH 客户端访问 `::1` 或 `127.0.0.1` 属于 Mac 本机流量，因此无需开放局域网监听。

## 进程和状态模型

- 每台服务器对应一个独立的 OpenSSH master。
- Control Socket 位于 `/tmp/codex-proxies-<uid>/`，目录权限为 `0700`。
- 工具用一个原子目录锁序列化并发操作。
- 启动前会删除已确认失效的陈旧 socket。
- LaunchAgent 每 60 秒执行 `ensure`，只重建已停止的隧道。
- `test` 不把 HTTP `401` 当作失败；未认证的 OpenAI API 返回仍然证明 DNS、TCP、代理和 TLS 链路可用。

## 配置边界

仓库只保存示例。真实配置安装到：

```text
~/.config/codex-proxies/settings.conf
~/.config/codex-proxies/servers.conf
```

`servers.conf` 只保存 SSH 别名。服务器地址、用户名、私钥和 ProxyJump 等信息继续由用户自己的 `~/.ssh/config` 管理。

远端配置脚本只修改带以下标记的块：

```text
# >>> CODEX_SSH_PROXY >>>
# <<< CODEX_SSH_PROXY <<<
```

重复运行不会生成重复块；移除操作也只删除这个托管块。
