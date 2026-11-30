# 本地构建与版本发布

工程的代码、提示词和离线词库都在仓库中。构建不需要 API 密钥，不读取个人词本，也不需要英语学习 HTML 文件。

## 准备共享资源

安装 Python 3.10 或更高版本，在仓库根目录运行：

```sh
python3 scripts/prepare_resources.py
python3 -m unittest discover -s tests -v
python3 scripts/check_public.py
```

Windows 可将 `python3` 换成 `python`。准备脚本核对压缩包 SHA-256、解压后 SHA-256、SQLite 完整性和记录数；校验通过才替换目标文件。解压上限受 manifest 和脚本共同限制。此步骤只读仓库资源，不联网。

仓库保留约 19 MB 的 `shared/dictionary.sqlite.gz`，生成约 45 MB 的 `shared/EnglishChinese.sqlite`。后者是构建产物，不提交 Git。原始来源、固定提交和校验值见 [dictionary-manifest.json](../shared/dictionary-manifest.json)，许可证见 [ECDICT-LICENSE.txt](../shared/ECDICT-LICENSE.txt)。不要用个人词本替换此公共词库。

## macOS

需要 macOS 14 或更高版本和 Xcode Command Line Tools。第一次配置开发工具可运行：

```sh
xcode-select --install
```

构建 Apple Silicon 与 Intel 通用版本：

```sh
python3 scripts/prepare_resources.py
python3 macos/test.py
python3 macos/build.py --arch universal
```

输出为 `dist/macOS/随手记词.app` 和 `dist/macOS/QuickWords-macOS-universal.zip`。只测试当前机器时可使用 `--arch native`；也支持 `arm64`、`x86_64`。

默认构建使用临时签名（ad-hoc），适合自己编译和验证。它不等于 Apple Developer ID 签名或公证；公开分发若要获得稳定的应用身份和正常的系统信任，应使用开发者自己的 Developer ID 签名证书，再通过 Apple 的公证流程分发。`CODE_SIGN_IDENTITY` 可指定已有的签名身份，证书与密码不能提交仓库。重新构建临时签名版本可能需要在系统设置里重新授予录屏权限。

自动化测试不截图、不调用模型、不读取钥匙串。真实屏幕识别还需要在已授权的 Mac 上手动检查窗口定位、双栏文字和多屏情况。

## Windows

需要 Windows 10 2004（build 19041）或更新版本、[.NET 10 SDK](https://dotnet.microsoft.com/download/dotnet/10.0) 和 Python。Windows 运行时、OCR 的具体要求见 [Windows 说明](../windows/README.windows.md)。构建：

```powershell
python scripts/prepare_resources.py
dotnet publish windows/QuickWords.csproj -c Release -r win-x64 --self-contained true -o dist/windows-win-x64
$testProcess = Start-Process -FilePath .\dist\windows-win-x64\QuickWords.exe -ArgumentList '--self-test' -Wait -PassThru -RedirectStandardOutput selftest.stdout.log -RedirectStandardError selftest.stderr.log
Get-Content selftest.stdout.log, selftest.stderr.log
if ($testProcess.ExitCode -ne 0) { throw "Windows self-test failed" }
Compress-Archive -Path dist/windows-win-x64/* -DestinationPath dist/QuickWords-Windows-x64.zip -Force
```

自包含构建会打包所需的 .NET 运行时。发布时分发整个 ZIP，不能只复制其中的 EXE；本地 OCR 引擎、词库和提示词都是运行所需文件。未签名的 Windows 程序可能受到系统信誉检查；正式分发可使用自己的代码签名证书，不能把证书私钥放进仓库。

自检使用 `Start-Process -Wait -PassThru` 等待 GUI 程序退出，并读取该进程的 `ExitCode`；不要用异步启动后的 `$LASTEXITCODE` 判断自检结果。两份日志只包含合成数据的测试结果。

## GitHub 自动构建

`.github/workflows/build.yml` 会在 `main`、`codex/**` 分支更新、拉取请求和手动运行时检查公共文件、共享契约，分别在 macOS 和 Windows 环境构建并上传 ZIP。普通提交只产生 Actions 构建产物，不自动发布 Release。Windows 英文 OCR 模型已包含在仓库中，来源提交及 SHA-256 存在 `windows/Resources/tessdata/SOURCE.json`，共享测试会检查其完整性；构建和运行都无需另行下载该模型。Windows 自检还会生成一张测试图片，实际调用所打包的原生 OCR 引擎与语言模型识别，避免只检查文件存在而遗漏运行库问题。

macOS 构建使用 GitHub 当前提供的 `macos-15`（Apple Silicon）运行器，应用部署目标仍为 macOS 14，输出同时包含 arm64 与 x86_64。运行器标签需按 [GitHub 官方可用镜像列表](https://github.com/actions/runner-images#available-images)维护；不要把应用最低支持版本直接当作可用的云端运行器标签。

确认版本号、变更记录和两个平台的运行结果后，再创建版本标签。例如：

```sh
git tag v0.2.0
git push origin v0.2.0
```

只有 `v` 开头的标签会触发发布步骤；两个平台任务都成功后，工作流才把两份 ZIP 放到该标签的 GitHub Release。标签发布不需要个人访问令牌，使用仓库授予该发布任务的短期 `GITHUB_TOKEN`；AI 密钥完全不参与构建。

工作流依赖固定到官方 Actions 的完整提交 SHA，Dependabot 会提出更新。更新时应核对官方仓库对应 tag，不能把未知来源的工作流替换进来。

## 发布前复核

```sh
git add README.md shared macos windows scripts tests docs .github
python3 scripts/check_public.py --tracked
git diff --cached --stat
git diff --cached
```

扫描器只报告文件位置和问题类别，不输出匹配到的密钥。它能发现常见凭据格式、个人目录、词本、运行配置和私钥文件，但不能代替人工检查。用户自己的 API 密钥、词本、备份、屏幕截图和签名材料都不应出现在公开仓库中。
