# Netcatty for iOS

[![iOS](https://github.com/wxte/Netcatty-iOS/actions/workflows/ios.yml/badge.svg)](https://github.com/wxte/Netcatty-iOS/actions/workflows/ios.yml)

Netcatty 0.3.0 是面向 iOS 17 及以上的 SwiftUI / UIKit 预览版。保留独立的主应用与实时活动扩展，可与 [Flutter 版](https://github.com/wxte/Netcatty-mobile) 共存。

[下载预览版](https://github.com/wxte/Netcatty-iOS/releases) · [构建与测试](https://github.com/wxte/Netcatty-iOS/actions/workflows/ios.yml)

## 从旧版迁移

1. 在 Flutter 版导出 `netcatty-mobile-export.json`。明文导出可能含有登录密码和私钥，请在自己设备上保管。
2. 在原生版打开「设置 → 导入旧版与加密备份 → 导入 Netcatty JSON」。如果使用加密保险库，先输入备份密码。
3. 核对新增和跳过的数量再确认。导入会添加主机、关联密钥、分组和命令片段，保留已有记录。请在连接前核对主机、跳板、代理、启动命令和凭据。无法解析的关联、重复记录、不支持的协议等会被跳过。
4. 从原生 0.1 或 0.2 版升级时，保留原签名团队和 Bundle ID，可继续读取原生钥匙串。AI 设置、对话存档、已信任主机指纹均不包含在导出文件中。确认原生版可用后再处理旧 App 和导出文件。

## 五个页面

- **保险库** 支持网格、列表和分组树，按地址、标签等搜索，置顶常用主机、拖动排序或按名称、地址、分组排序，复用 SSH 密钥或从文件导入。SSH 登录支持密码、OpenSSH Ed25519 私钥以及未加密 ECDSA PEM（P-256、P-384 和 P-521）。可设置超时、TCP 保活、环境变量、需确认的启动命令、多级 SSH 跳板以及独立或共享的 HTTP CONNECT / SOCKS5 代理。首次登录先核对 SHA256 指纹，变更时阻止连接。每一级跳板需事先单独连接并验证，按连接顺序添加。
- **终端** 新建主机时可选 SSH 或 Telnet。Telnet 默认端口为 23，明文传输，连接前会警告，连接后需手动登录。支持拖动会话排序、横竖分屏、全屏、画中画、10,000 行回滚、F1 至 F12、按键重排、修饰键、主题和安全键盘。长按空白处粘贴，双击选词、三击选行，拖动手柄调整选区。点右上角菜单可复制屏幕快照。端口转发仅在手机回环地址上监听，用于连接当前 SSH 服务器本机的指定端口。停止转发或断开会话会关闭监听。
- **文件** 可在本机文稿目录和已连接的 SSH 会话之间选择。单栏或双栏浏览，支持横竖排列、搜索、显示隐藏文件、批量导入、分享、重命名、建目录、删除单文件或空目录。双栏支持多选、递归复制文件夹及修改普通 Unix 权限，单目录树限 32 层及 10,000 项。中断时已复制完成的文件会保留。跨服务器传输经本机临时目录中转，请预留空间。可查看进度、停止传输。UTF-8 文本最大 1 MB，支持撤销、重做、系统查找替换、行号、换行、缩放与基础代码高亮。可以另存或保存原件。远程原件保存前检查内容、权限和属主，更名后保留同目录隐藏备份，失败时尝试回滚。请留意备份路径和磁盘占用。另支持本机多选 ZIP 压缩（每项及结果均小于 4 GiB）。Telnet 无 SFTP 通道。
- **片段** 支持分组、编辑、复制和发送。确认目标与命令后，单行可仅填入，多行发送可能立即执行。
- **设置** 可选择全局或仅终端背景图，调整不透明度与九宫格对齐，管理外观、快捷键、密钥、分组、备份和 Catty，检查新版本。云端支持 WebDAV、私密 GitHub Gist 和 S3。「导入旧版与加密备份」仍提供独立快照。双向同步使用单独的「云同步」入口。请另行妥善保管主密码。

## 双向云同步

在「设置 → 云同步」选择 WebDAV、GitHub 私密 Gist 或 S3，填写服务配置、保险库主密码和目标。WebDAV 和 S3 的默认文件名为 `netcatty-vault.json`，Gist ID 留空会新建私密 Gist。GitHub 支持直接填入令牌或用你自己的 OAuth App 公开 Client ID 发起[设备授权](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/authorizing-oauth-apps#device-flow)，只请求 Gist 权限。不要填写 Client Secret。

首次使用建议先导出加密备份。「保存并同步」会将两端的主机、密钥、代理配置、片段、分组合并，后续会同步修改和删除。自动同步默认关闭，开启后在启动和回到前台时检查，本机编辑后等待 4 秒，前台每 5 分钟检查一次。可随时暂停或断开。配置、主密码和上次成功同步的加密基线仅存本机钥匙串。支持导出上次同步的完整加密文件。

同一字段的不同修改或删除与修改相遇时，自动同步暂停，可明确选择如何处理冲突。临时不可见的云端文件、错误密码、版本倒退、格式异常及缺少强 ETag 的对象存储覆盖均会被拦截。Gist 在更新前复查版本与内容，三种服务都回读核对。Gist 更新不能保证并发原子性，建议避免多人同时写入。Gist 同步写入上限为 990,000 字节，其他服务为 16 MiB。

兼容旧版加密格式和已有桌面 v2 的单一获胜值历史，保留桌面额外字段和删除记录。首次连接已有 v2 文件，建议使用空保险库拉取。若存在缺少可信基线的本机独有记录、历史分叉或尚未解决的多候选值，请先用原客户端核对。原生版不会将 v2 降级为 v1。

## 系统管理与 Catty

在 SSH 终端菜单打开「监控与系统管理」。可读取 Linux CPU、内存、负载、磁盘和网络吞吐，查看进程、Docker 容器与镜像、Compose 项目、systemd / OpenRC 服务、tmux 及 Caddy 版本和模块。依赖服务器已有命令与当前账号权限。部分管理动作支持预览后填入当前终端，手动按回车执行。

在「设置 → Catty 模型」填写兼容 Chat Completions 的 HTTPS 地址、模型 ID 和密钥。点星光按钮进入独立对话或各会话对话。支持拉取和切换模型、可选思考强度、流式回答、Markdown、代码块复制、手动存档和继续对话。点输入框旁的终端图标，可读取系统概览、进程、磁盘、容器或服务。可选自动保存本机对话。终端选区和屏幕内容需主动附加，发送前可编辑。单行 shell 代码可确认后填入原 SSH 会话，不会自动回车。关闭会话会丢弃该会话未存档的对话。

连接 SSH 后在 Catty 输入区上方选择执行权限。新会话从「仅建议」开始。开通工具前请核对模型服务和当前会话。工具输出会经过尽力脱敏再发给模型，仍可能包含敏感信息。可随时停止请求，已执行的操作不会被撤销。

| 模式 | 内置状态查询 | 重启本轮已查到的 Docker 容器 |
| --- | --- | --- |
| 仅建议 | 不调用 | 不调用 |
| 每步确认 | 每次确认 | 确认后执行 |
| 只读自动 | 自动执行并继续分析 | 不调用 |
| 自动 | 自动执行并继续分析 | 确认后执行 |

每轮最多 8 步、一次容器重启。可展开步骤查看输出。自动工具使用同一 SSH 连接的独立通道，工具回合等完整响应，普通建议可流式显示。切换服务商会清空未存档对话。独立对话和 Telnet 不启用 SSH 工具。

## 后台与隐私

主机资料、密钥、服务凭据和手动存档保存在本机钥匙串。画中画仅在主动打开时展示指定会话的文本。灵动岛和锁屏默认显示连接数和处理状态，可选择显示主机名或回答摘要。点击实时活动可回到对应会话。开启「Catty 后台提醒」后，待确认、回答完成或失败时优先使用现有实时活动，没有可用活动时才请求本地通知。实际展示受系统权限和专注模式影响。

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

### 与 Flutter 版逐项对照

| 模块 | 0.3 原生版覆盖 | 与旧版仍有差异 |
| --- | --- | --- |
| 保险库与登录 | 三种布局、搜索与分组、跳板链、共享代理、密码和部分私钥 | RSA、keyboard-interactive / MFA、更多私钥格式 |
| 终端 | SSH、Telnet、多标签、分屏、画中画、触控键、回环端口转发 | 动态 SOCKS5 转发、任意转发目标 |
| 文件 | 双栏、递归复制、远端原件编辑、权限、本机 ZIP | 服务器间直传、批量剪切移动、服务端压缩解压、正则搜索 |
| 系统管理 | 资源详情、流量时间轴、进程、Docker、Compose、服务、tmux、Caddy 版本与模块 | Caddy 站点编辑与回滚、完整的管理动作和监控常驻采样 |
| Catty | 多服务配置、四档权限、连续工具、步骤输出、存档、灵动岛提醒 | 自由生成的 shell 命令仅可预览和填入，未开放无人确认执行。长对话保留较早消息摘录 |
| 云同步 | 三个服务、手动与自动、冲突选择、删除传播、v2 增量更新 | 对分叉历史与多候选值采取停止写入策略，需由桌面端合并 |
| 设置 | 外观与背景图、更新检查、隐私选项 | 完整中英文切换 |

建议保留 Flutter 版及迁移前的加密备份。真机安装、第三方键盘、后台实时活动与实际服务商账号仍需在自己的环境里核验。

交互参考 [Netcatty](https://github.com/binaricat/Netcatty) 和 [Netcatty Mobile](https://github.com/kmh1145/Netcatty-mobile)，图标沿用 [wxte/Netcatty-mobile](https://github.com/wxte/Netcatty-mobile)。项目采用 [GPL-3.0-or-later](LICENSE)。

终端使用 [SwiftTerm 1.99.6](https://github.com/migueldeicaza/SwiftTerm/tree/v1.99.6)。SSH 与 SFTP 使用 [Citadel 0.12.1](https://github.com/orlandos-nl/Citadel/tree/0.12.1)，仓库中保留了 [SFTP v3 与会话关闭修复](Core/Vendor/Citadel/README.md)。详见[第三方许可](App/Acknowledgements.txt)。
