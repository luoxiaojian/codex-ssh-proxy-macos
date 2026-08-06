# Contributing

提交变更前运行：

```bash
make test
```

要求：

- 保持本地端兼容 macOS 自带工具，不依赖 Homebrew。
- Shell 脚本应通过 `sh -n` 和 `zsh -n`。
- 新增配置必须有安全默认值和输入校验。
- 测试不得连接真实服务器或修改真实用户 HOME。
- 示例、测试输出和提交记录不得包含真实基础设施信息或凭据。
