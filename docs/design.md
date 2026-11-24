# 设计说明

## 最终架构

默认 `direct-http` 模式保留 HTTP 代理语义，只替换 Clash 这一实现：

```text
remote HTTP_PROXY=http://127.0.0.1:17890
        -> OpenSSH fixed reverse forwarding
        -> Mac http://[::1]:7890
        -> bundled direct-http-proxy.py
        -> Mac direct/VPN route
```

远端程序看到的是普通 HTTP/CONNECT 代理，因此 Codex CLI、IDE 扩展、Apps/MCP 相关进程和 `curl` 可以共享同一套 `HTTP_PROXY` / `HTTPS_PROXY` 环境。

## 为什么没有把 SOCKS 作为默认方案

OpenSSH 支持反向动态 SOCKS 转发，看起来可以完全省掉 Mac 上的代理进程。但 Codex 的不同网络路径并不都稳定支持只配置 `ALL_PROXY=socks5h://...`。官方仓库中的 [SOCKS-only Apps/MCP 兼容性问题 #16360](https://github.com/openai/codex/issues/16360) 展示了主请求成功而 Apps/MCP 初始化仍失败的情况。

因此这里选择一个很小的 HTTP 适配层：远端接口不变，底层连接仍通过 Mac 默认路由直接发出。它比要求所有调用路径同时正确支持 SOCKS 更可控。

## 内置代理的边界

`direct-http-proxy.py` 只使用 Python 标准库，并刻意限制能力：

- 只允许监听 `127.0.0.1` 或 `::1`。
- 明文 HTTP 只允许目标端口 `80`。
- HTTPS CONNECT 只允许目标端口 `443`。
- DNS 在 Mac 上解析，并只连接解析结果中的公网单播地址。
- 拒绝回环、私网、链路本地、保留、未指定和组播地址。
- 不进行 TLS 解密，不读取请求内容或 Codex 凭据，也不记录目标地址。

它不是通用代理协议客户端。如果 Mac 本身必须先经过另一个 HTTP/CONNECT 代理，应使用 `PROXY_MODE=http-forward`。如果 Mac 通过 VPN 获得可用的默认路由，`direct-http` 可以直接使用该路由。

## 为什么使用固定反向转发

每个受管 SSH master 都添加：

```text
-R 127.0.0.1:17890:[::1]:7890
```

其中 `17890` 在服务器回环地址监听，`7890` 在 Mac 回环地址监听。每台服务器有独立的网络命名空间，因此可以同时使用同一个远端端口。

普通 SSH Host 不能预置 `LocalForward`、`RemoteForward` 或 `DynamicForward`。如果普通 Shell、VS Code 和后台管理器都重复申请转发，容易发生端口竞争；错误的双向映射还可能形成 socket 循环。

## 两种模式

`direct-http`：

```text
remote :17890 -> SSH -> managed local HTTP proxy :7890 -> direct egress
```

`http-forward`：

```text
remote :17890 -> SSH -> existing local HTTP/CONNECT proxy :7890
```

两种模式使用相同的 SSH 转发和远端环境。切换模式只改变谁监听 Mac 的 `LOCAL_PROXY_HOST:LOCAL_PROXY_PORT`。进入 `http-forward` 时，管理命令会停止内置代理，避免和外部代理争用端口。

为兼容旧安装，缺少 `PROXY_MODE` 的配置按 `http-forward` 解释；新示例显式使用 `direct-http`。

## 进程和恢复模型

- `io.github.codex-direct-http-proxy` LaunchAgent 保持内置代理存活。
- `io.github.codex-ssh-proxy` LaunchAgent 保持一个前台 supervisor 存活；supervisor 每隔 `RECOVERY_INTERVAL` 秒（默认 60）启动一次独立的 `ensure`。
- Supervisor 不长期占用操作锁，交互式的 `status`、`restart` 和 `doctor` 可以与它并存。
- 该模型不依赖 GUI launchd 域的 `StartInterval` 调度；两个服务都使用 `KeepAlive`，安装和 `resume` 还会显式 kickstart。
- 每轮 `ensure` 不只检查本地代理是否已加载，还检查其进程是否真正处于 running 状态；已加载但被 launchd 挂起时会主动启动。
- 稳定状态的巡检保持静默，日志只保留 supervisor 启动、隧道重建和错误，避免长期运行时无界堆积重复状态行。
- 每台服务器对应独立的 OpenSSH master。
- Control Socket 位于 `/tmp/codex-proxies-<uid>/`，目录权限为 `0700`。
- 原子目录锁会序列化管理操作；启动前会删除确认失效的陈旧 socket。
- `pause` 同时停止两个 LaunchAgent 和全部隧道；`resume` 按依赖顺序恢复。
- `doctor` 检查本地 HTTP 代理，再检查 SSH 和远端完整链路。
- `preflight` 可在登记别名前检查：不取操作锁、不写清单、不申请转发，以独立 SSH 连接查询 Linux 的目标 TCP 监听端口。它用于交接，不是对活动隧道的健康检查。
- 本地诊断、`test` 与远端配置验收共用同一 HTTPS 探针：禁用 curlrc、强制使用指定代理，同时要求 curl 成功、CONNECT 2xx、TLS 校验结果为 0、固定 API 返回匿名访问预期的 401。只有实际 CLI/IDE 请求才能验证账号可用。

## 配置边界

真实配置安装到：

```text
~/.config/codex-proxies/settings.conf
~/.config/codex-proxies/servers.conf
```

`servers.conf` 只保存 SSH 别名。地址、用户名、私钥和 ProxyJump 由 SSH 配置管理。

核心安装器、`codex-proxies` 和 `codex-proxy-configure-remote` 都不修改 `~/.ssh/config`。独立的 `ssh-key-setup` 只有在用户显式调用时才通过系统 `ssh-copy-id` 安装公钥，并在主配置顶部写入它自己的带标记 Host 块。

该块只包含普通登录参数和 `IdentityFile`，不包含任何代理或转发。工具不读取代理配置，也不调用任何代理命令。现有非托管同名 Host 不会被覆盖；更新前的主配置保存在 `~/.ssh/config.ssh-key-setup.bak`。

远端脚本只修改以下标记之间的内容：

```text
# >>> CODEX_SSH_PROXY >>>
# <<< CODEX_SSH_PROXY <<<
```

它设置 `HTTP_PROXY`、`HTTPS_PROXY`、小写变体、`NO_PROXY` 和 `NODE_USE_ENV_PROXY=1`，并清除继承的 `ALL_PROXY`。重复运行不会产生重复块，移除操作也只删除托管块。
