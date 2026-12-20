# 本机回归测试

在 macOS 15 或更高版本上从仓库根目录运行。使用独立 Python 环境，不需要真实服务器或账户。

```sh
python3 -m venv build/loopback-env
build/loopback-env/bin/python -m pip install 'asyncssh==2.21.1'
PYTHON=build/loopback-env/bin/python sh Integration/test.sh
```

夹具只在 127.0.0.1 的系统分配端口监听。每次生成临时密钥、随机密码和临时目录。覆盖 SSH 指纹与认证、多级跳板、ECDSA PEM、回环转发、两种代理、模拟模型调用真实测试 SSH 工具、Telnet 协商、PTY、SFTP 传输与中断清理、权限、原件替换与过期写入保护、目录复制和独立 ZIP 校验。文件目录组件直接取自 App 源码。测试过程不会读取应用钥匙串。

如有已完成依赖解析的旧版仓库，可加上环境变量 `MOBILE=../Netcatty-mobile` 和 `DART=/path/to/dart`，额外验证 Flutter → Swift → Flutter 的加密保险库往返、桌面 v2 同步历史及三设备冲突与删除。示例仅包含虚构地址和占位密钥，生成的文件在本仓库的 build 目录。
