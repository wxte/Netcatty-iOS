# Netcatty for iOS

[![iOS](https://github.com/wxte/Netcatty-iOS/actions/workflows/ios.yml/badge.svg)](https://github.com/wxte/Netcatty-iOS/actions/workflows/ios.yml)

Netcatty 0.2.0 是面向 iOS 17 及以上的 SwiftUI / UIKit 预览版。保留独立的主应用与实时活动扩展，可与 [Flutter 版](https://github.com/wxte/Netcatty-mobile) 共存。

[下载预览版](https://github.com/wxte/Netcatty-iOS/releases) · [构建与测试](https://github.com/wxte/Netcatty-iOS/actions/workflows/ios.yml)

## 从旧版迁移

1. 在 Flutter 版导出 `netcatty-mobile-export.json`。明文导出可能含有登录密码和私钥，请在自己设备上保管。
2. 在原生版打开「设置 → 导入旧版与加密备份 → 导入 Netcatty JSON」。如果使用加密保险库，先输入备份密码。
3. 核对新增和跳过的数量再确认。导入会添加主机、关联密钥、分组和命令片段，保留已有记录。请在连接前核对主机、跳板、代理、启动命令和凭据。无法解析的关联、重复记录、多级跳板等会被跳过。
4. 原生 0.1 版升级时，保留原签名团队和 Bundle ID，可继续读取原生钥匙串。AI 设置、对话存档、已信任主机指纹均不包含在导出文件中。确认原生版可用后再处理旧 App 和导出文件。

## 五个页面

- **保险库** 支持网格、列表和分组树，按地址、标签等搜索，置顶常用主机、拖动排序或按名称、地址、分组排序，复用 SSH 密钥或从文件导入。SSH 登录支持密码和 OpenSSH Ed25519 私钥。可设置超时、TCP 保活、环境变量、需确认的启动命令、单级 SSH 跳板或 HTTP CONNECT / SOCKS5 代理。首次登录先核对 SHA256 指纹，变更时阻止连接。跳板需事先单独连接并验证。
- **终端** 新建主机时可选 SSH 或 Telnet。Telnet 默认端口为 23，明文传输，连接前会警告，连接后需手动登录。支持拖动会话排序、横竖分屏、全屏、画中画、10,000 行回滚、F1 至 F12、按键重排、修饰键、主题和安全键盘。长按空白处粘贴，双击选词、三击选行，拖动手柄调整选区。点右上角菜单可复制屏幕快照。
- **文件** 可在本机文稿目录和已连接的 SSH 会话之间选择。单栏或双栏浏览，支持横竖排列、搜索、显示隐藏文件、批量导入、分享、重命名、建目录、删除单文件或空目录。双栏支持多选、递归复制文件夹及修改普通 Unix 权限，单目录树限 32 层及 10,000 项。中断时已复制完成的文件会保留。跨服务器传输经本机临时目录中转，请预留空间。可查看进度、停止传输。UTF-8 文本最大 1 MB，远端修改后另存为新文件。本机原件保存前检查是否被改动。Telnet 无 SFTP 通道。
- **片段** 支持分组、编辑、复制和发送。确认目标与命令后，单行可仅填入，多行发送可能立即执行。
- **设置** 可选择全局或仅终端背景图，调整不透明度与九宫格对齐，管理外观、快捷键、密钥、分组、备份和 Catty，检查新版本。云端支持 WebDAV、私密 GitHub Gist 和 S3。每次手动备份新建加密文件，回读校验后保存标识，可从标识恢复。使用独立备份，不覆盖已有桌面同步文件。请另行妥善保管主密码。

## 系统管理与 Catty

在 SSH 终端菜单打开「监控与系统管理」。可读取 Linux CPU、内存、负载、磁盘和网络吞吐，查看进程、Docker 容器与镜像、Compose 项目、systemd / OpenRC 服务、tmux 及 Caddy 版本和模块。依赖服务器已有命令与当前账号权限。部分管理动作支持预览后填入当前终端，手动按回车执行。

在「设置 → Catty 模型」填写兼容 Chat Completions 的 HTTPS 地址、模型 ID 和密钥。点星光按钮进入独立对话或各会话对话。支持拉取和切换模型、可选思考强度、流式回答、Markdown、代码块复制、手动存档和继续对话。点输入框旁的终端图标，可读取系统概览、进程、磁盘、容器或服务。仅主动附加的状态、选区或屏幕内容会随提问发送，发送前可编辑。单行 shell 代码可确认后填入原 SSH 会话，不会自动回车。关闭会话会丢弃该会话未存档的对话。

## 后台与隐私

主机资料、密钥、服务凭据和手动存档保存在本机钥匙串。画中画仅在主动打开时展示指定会话的文本。灵动岛和锁屏默认显示连接数和处理状态，可选择显示主机名或回答摘要。点击实时活动可回到对应会话。开启「Catty 后台提醒」后，回答完成或失败时优先使用现有实时活动，没有可用活动时才请求本地通知。实际展示受系统权限和专注模式影响。

后台请求使用系统分配的短时任务。没有定位保活或循环播放静音。iOS 可能挂起 SSH、传输或长时间运行的模型请求。代理认证信息和 Telnet 内容可能明文传输，请仅在可信网络使用。

## 下载和构建

在 [Actions](https://github.com/wxte/Netcatty-iOS/actions/workflows/ios.yml) 的成功构建中下载 `Netcatty-iOS-unsigned`。解压后是未签名 IPA，真机安装前需要同时签名主应用和内嵌的 `NetcattyWidgets.appex`。保留扩展才能测试灵动岛。

本地开发使用支持 Swift 6.2 的 Xcode 26 或更新版本，直接打开 `Netcatty.xcodeproj`，选择 Netcatty 方案。为两个目标设置同一个开发团队和自己的 Bundle ID，扩展 ID 应以主应用 ID 加点号开头。SwiftTerm 依赖构建插件，请在首次构建时检查插件内容。

```sh
swift test --package-path Core
xcodebuild -project Netcatty.xcodeproj -scheme Netcatty \
  -destination 'generic/platform=iOS' -configuration Release \
  CODE_SIGNING_ALLOWED=NO build
```

使用 [本机回归测试](Integration/README.md) 可在临时服务器上验证传输、连接与旧版加密格式。

已提交 Xcode 工程。新增文件或调整目标时修改 `project.yml` 并运行 `xcodegen generate`。建议真机分别检查第三方键盘、长按选区、横竖屏缩放、后台完成和关闭实时活动后的通知回退。

## 范围与来源

尚未完整迁移桌面三方自动同步、GitHub OAuth、多级跳板、其他 SSH 私钥类型、完整中英文切换、Caddy 配置编辑和 Catty 自动工具调用。建议保留旧版以使用这些功能。

交互参考 [Netcatty](https://github.com/binaricat/Netcatty) 和 [Netcatty Mobile](https://github.com/kmh1145/Netcatty-mobile)，图标沿用 [wxte/Netcatty-mobile](https://github.com/wxte/Netcatty-mobile)。项目采用 [GPL-3.0-or-later](LICENSE)。

终端使用 [SwiftTerm 1.99.6](https://github.com/migueldeicaza/SwiftTerm/tree/v1.99.6)。SSH 与 SFTP 使用 [Citadel 0.12.1](https://github.com/orlandos-nl/Citadel/tree/0.12.1)，仓库中保留了 [SFTP v3 与会话关闭修复](Core/Vendor/Citadel/README.md)。详见[第三方许可](App/Acknowledgements.txt)。
