# Windows 版

Windows 10 2004 或以上，x64。目前未提供原生 ARM 构建，也未完成 Windows ARM 上的运行验证。

## 使用

完整解压发布 ZIP，运行 `QuickWords.exe`。不要只复制 EXE：同目录的资源和原生 OCR 库也需要保留。

- 输入单词，回车显示本地词库简义；再回车保存。
- 输入框中按 `Ctrl+Enter`，识别刚才阅读的窗口。多个匹配会让你选择，也可以粘贴或修正原句。
- AI 解释包含本句义、词性和基本义、具体情节、原句翻译、语感与近义词区别。
- 点击“采用并保存”立即保存简义、完整讲解及上下文。同名单词直接更新。
- `Ctrl+L` 打开词本；单击词条查看完整解释。词本支持搜索、撤销删除，以及跨 Windows/macOS 的 JSON 备份导入导出。
- 右键输入框可以打开 AI 设置、隐藏窗口或退出；右键通知区域图标可以打开 AI 设置、显示窗口或退出，双击图标重新显示输入框。拖动输入框边缘可移动位置。

快捷键在本工具获得焦点时使用，不是全局快捷键。同一 Windows 登录会话内只允许一个实例，重复启动时请使用已有的通知区域图标。

在 AI 设置里选择服务地址和模型，粘贴一次自己的 API 密钥。默认 DeepSeek，其他兼容 OpenAI Chat Completions 的 HTTPS 服务也可使用。密钥保存到当前 Windows 账号的“凭据管理器”，不会写入配置、词本、导出备份或 Git。每个完整服务地址分开保存密钥；更换服务时不会把旧密钥发给新服务。移除此地址的密钥可在设置中完成。

记录目录：`%LOCALAPPDATA%\QuickWords`。`words.json` 保存词本和草稿，`words.backup.json` 保存上一次有效版本，`settings.json` 仅含地址和模型。

词本窗口的“备份…”菜单提供“导出完整备份（JSON）”“导入备份（仅添加新词）”及纯文本导出。JSON 保留完整 AI 解释，导入不会覆盖同名单词，也不会同步两个电脑后续的修改。不要在程序运行时直接替换记录文件；迁移请使用导入/导出。

## OCR

使用随包附带的 Tesseract 5.2 和英文语言模型，在本机识别。程序只记录最近的前台窗口标识；按快捷键时才读取该窗口画面。截图只在内存中短暂存在，不写入磁盘、不上传、不连续录制。发给 AI 的只有你查询的词和有限的邻近文字。没有 HTML 或特定浏览器依赖。

被保护的窗口、远程桌面、部分硬件加速应用可能拒绝截图或返回空画面。此时软件会提示粘贴上下文，不会自动截取其他窗口。跨栏或多个候选不会自动合并成唯一原句。屏幕只能提供可见上下文，完整句子若跨屏需滚动后重试或粘贴补充。

OCR 原生库需要 [Microsoft Visual C++ 2015–2022 x64 Redistributable](https://aka.ms/vs/17/release/vc_redist.x64.exe)。很多电脑已有；未安装时按界面提示从 Microsoft 下载。没有关闭系统安全保护、全局安装证书或配置第三方 OCR 的要求。

微软 [Windows.Media.Ocr](https://learn.microsoft.com/en-us/uwp/api/windows.media.ocr) 要求桌面程序具备 MSIX 包身份，本版使用 Tesseract，以保持解压即用的发行方式。

## 开发和验证

安装 [.NET 10 SDK](https://dotnet.microsoft.com/download/dotnet/10.0)，在仓库根目录运行：

```powershell
python scripts/prepare_resources.py
dotnet publish windows/QuickWords.csproj -c Release -r win-x64 --self-contained true -o dist/windows-win-x64
$testProcess = Start-Process -FilePath .\dist\windows-win-x64\QuickWords.exe -ArgumentList '--self-test' -Wait -PassThru -RedirectStandardOutput selftest.stdout.log -RedirectStandardError selftest.stderr.log
Get-Content selftest.stdout.log, selftest.stderr.log
if ($testProcess.ExitCode -ne 0) { throw "Windows self-test failed" }
```

自检使用临时词本和合成图片，验证完整释义保存、旧版数据、导入导出、列识别、词形匹配与原生 OCR 组件；不接触真实词本、密钥、屏幕或 API。实际快捷键、窗口焦点、多显示器、系统凭据管理器和受保护窗口仍应在 Windows 实机上检查。

首次构建可在 macOS 上交叉编译，但 Windows 原生运行、凭据管理器与 OCR 自检只能在 Windows 上执行。发行物内含 .NET 运行时，无须用户单独安装 .NET。

Tesseract wrapper 及引擎许可见 `Resources/TESSERACT-WRAPPER-LICENSE.txt` 和 `Resources/TESSERACT-ENGINE-LICENSE.txt`，语言模型许可及来源见 `Resources/tessdata/`；英汉词库许可随共享资源一起分发。离线词库提供常见义，语境解释仍应核对原句。
