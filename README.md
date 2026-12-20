# Netcatty for iOS

[![iOS](https://github.com/wxte/Netcatty-iOS/actions/workflows/ios.yml/badge.svg)](https://github.com/wxte/Netcatty-iOS/actions/workflows/ios.yml)

面向 iOS 17 及以上的原生 SSH 客户端，使用 SwiftUI 和 UIKit。当前是 0.1.0 预览版。主应用与实时活动扩展均使用独立的 Bundle ID，可以与 Flutter 版共存。旧版主机、密钥和聊天记录不会自动迁移。

## 上手

1. 在「主机」点加号，填写地址、端口和用户名，选择密码或 OpenSSH Ed25519 私钥。主机资料、私钥、密码和 AI 配置保存在本机钥匙串。
2. 点主机连接。首次登录前请通过可信渠道核对 SHA256 主机指纹。指纹改变时连接会被阻止，确认变更原因后可以在主机编辑页重置。
3. 在「终端」长按空白处粘贴，双击选词、三击选行，再拖动手柄调整范围。顶部可新开、切换和关闭会话，底部有常用组合键。
4. 打开「文件」浏览当前 SSH 会话的 SFTP 目录。点文件下载并通过系统分享面板存储，点加号上传或新建目录。支持重命名和删除单个文件或空目录。上传先写临时文件，完成后再重命名。
5. 在「设置 → Catty 模型」配置兼容 Chat Completions 的 HTTPS 基础地址、模型 ID 和密钥。Catty 按 SSH 会话保留内存中的对话。点输入框旁的终端按钮，预览并编辑选区或可见屏幕，再发送。默认不附带终端输出。回答可以复制，应用不会自动执行命令。

## 后台与隐私

灵动岛与锁屏显示连接数、计时和处理状态，隐藏主机地址、用户名、命令及聊天内容。「Catty 后台提醒」默认关闭。开启后，回答完成或请求出错时优先更新现有实时活动，无法使用实时活动时才请求本地通知。实际展示由系统权限和专注模式等决定。

后台请求仅使用 iOS 分配的短时任务，不申请定位或播放保活音频。系统可能挂起较长的 SSH 会话、传输或模型请求，回到前台后可重连或重试。关闭会话会清除该会话的对话。

## 下载和构建

在 [Actions](https://github.com/wxte/Netcatty-iOS/actions/workflows/ios.yml) 的成功构建中下载 `Netcatty-iOS-unsigned`。解压后是未签名 IPA，真机安装前需要同时签名主应用和内嵌的 `NetcattyWidgets.appex`。保留扩展才能测试灵动岛。

本地开发使用支持 Swift 6.2 的 Xcode 26 或更新版本，直接打开 `Netcatty.xcodeproj`，选择 Netcatty 方案。为两个目标设置同一个开发团队和自己的 Bundle ID，扩展 ID 应以主应用 ID 加点号开头。SwiftTerm 依赖构建插件，请在首次构建时检查插件内容。

```sh
swift test --package-path Core
xcodebuild -project Netcatty.xcodeproj -scheme Netcatty \
  -destination 'generic/platform=iOS' -configuration Release \
  CODE_SIGNING_ALLOWED=NO build
```

已提交 Xcode 工程。新增文件或调整目标时修改 `project.yml` 并运行 `xcodegen generate`。建议真机分别检查第三方键盘、长按选区、横竖屏缩放、后台完成和关闭实时活动后的通知回退。

## 范围与来源

本版聚焦 SSH、主机、SFTP、Catty 和实时活动。尚未迁移云同步、跳板机、端口转发、命令片段和自动工具调用。只支持密码和 Ed25519 登录。

交互参考 [Netcatty](https://github.com/binaricat/Netcatty) 和 [Netcatty Mobile](https://github.com/kmh1145/Netcatty-mobile)，图标沿用 [wxte/Netcatty-mobile](https://github.com/wxte/Netcatty-mobile)。项目采用 [GPL-3.0-or-later](LICENSE)。

终端使用 [SwiftTerm 1.99.6](https://github.com/migueldeicaza/SwiftTerm/tree/v1.99.6)。SSH 与 SFTP 使用 [Citadel 0.12.1](https://github.com/orlandos-nl/Citadel/tree/0.12.1)，仓库中保留了 [SFTP v3 与会话关闭修复](Core/Vendor/Citadel/README.md)。详见[第三方许可](App/Acknowledgements.txt)。
