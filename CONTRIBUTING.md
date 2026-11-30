# 修改与提交

1. 从默认分支创建工作分支，例如 `codex/improve-context`。
2. `python3 scripts/prepare_resources.py` 准备离线词库。
3. 修改对应平台代码，运行 [构建文档](docs/build.md) 中的测试和构建。
4. `python3 scripts/check_public.py` 检查待发布文件；确认没有个人词本、密钥、截图和本机路径。
5. 提交并推送分支，检查两平台 GitHub Actions 结果。

维护者请求的软件迭代以发布两平台新版为完整交付：验证通过后合入 `main`，同步两个客户端版本号与 `CHANGELOG.md`，推送新 `v*` 标签，等待 Release 中的 Mac 和 Windows 下载包都生成。维护者已授权直接完成常规提交、推送和发布，不需逐次确认。具体执行要求见 [AGENTS.md](AGENTS.md)；仅文档改动无需创建软件版本。

不要提交 `dist`、`bin`、`obj`、个人配置、词本或 API 密钥。需要复现问题时，使用自写的短句和测试词条，不上传私人屏幕内容。

修改 `shared/AI-prompt.txt` 中的输出字段时，要同步检查 Swift 与 C# 的模型、解析、展示、备份兼容性。旧词本必须继续能读取；确认保存失败时不得清空用户草稿或旧记录。

AI 请求只可由用户主动触发。OCR 截图保持本机处理；不要在日志中记录截图、上下文、密钥或授权头。新加服务商选项时，要保留 HTTPS 校验、重定向限制和按接口隔离密钥的行为。
