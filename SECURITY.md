# Security

## 仓库中禁止出现的内容

- 真实服务器 IP、内部域名和个人 SSH 别名
- 用户名、密码、SSH 私钥或设备登录码
- `~/.codex/auth.json` 或任何访问 token
- 企业 CA、导出的钥匙串内容或真实环境文件
- 未脱敏的日志、终端录屏和 Issue 截图

`.gitignore` 已排除常见 PEM、Key、`.env` 和运行时配置，但不能代替提交前审查。

## 发布前检查

```bash
git status --short
git diff --cached
find . -type f -not -path './.git/*' -maxdepth 4 -print
```

建议额外使用团队认可的 secret scanner。发现凭据已经进入 Git 历史时，仅删除工作区文件并不够；应立即轮换凭据，并按团队流程清理历史。

## 运行时边界

- 远端代理固定绑定到 `127.0.0.1`。
- SSH 别名必须使用密钥登录。
- Control Socket 目录权限为 `0700`。
- 远端环境文件和脚本创建的备份权限为 `0600`。
- 工具不会读取或复制 Codex 登录凭据。
- `--remove` 不会删除 CA、Codex 登录状态或非托管配置。
