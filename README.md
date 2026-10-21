# 隧舟 WirePin

隧舟 WirePin 是一款 macOS 原生 WireGuard 菜单栏客户端。它不依赖 Network Extension，在自己的 Mac 上从源码构建和运行时，无需加入付费的 Apple Developer Program。

你可以继续用熟悉的编辑器维护 `.conf` 文件，也可以直接在 WirePin 中编辑。WirePin 会保留原有注释，并在保存前检查外部修改，避免覆盖其他程序的改动。

## 主要功能

- **配置管理**：导入 `.conf` 文件或接管已有系统配置，重命名或删除受管配置。
- **编辑与同步**：支持配置文本编辑，保存前校验配置，并提示活动配置中尚未应用的更改。
- **菜单栏控制**：连接、切换或断开隧道，也可取消正在进行的连接。关闭工作区不会断开隧道；登录时可自动启动菜单栏应用，但不会自动连接。
- **状态与统计**：查看接口和对端详情、最近握手时间、流量速率，以及本次和累计连接时长。
- **诊断日志**：查看、复制或导出日志，记录前过滤私钥等敏感信息。

## 开发与构建

使用 Xcode 27.2 打开 `WirePin.xcodeproj`，选择 `WirePin` scheme 和 `My Mac`。按 `⌘R` 构建并运行，按 `⌘U` 运行测试。应用的最低部署版本为 macOS 27.2。

也可在仓库根目录按需运行：

```sh
scripts/build.sh Debug
scripts/build.sh Release
scripts/build.sh Debug build-for-testing  # 仅编译测试，不执行
```

如需在本机使用 ad-hoc 签名：

```sh
scripts/build.sh Debug build CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=
```

## 连接与使用

首次连接隧道前，通过 Homebrew 安装运行工具：

```sh
brew install wireguard-tools
```

1. 按 macOS 提示授权启用后台助手。WirePin 应用以普通用户身份运行，不接收管理员密码。
2. 导入自己的 `.conf` 文件，在菜单栏选择配置并点击「连接」。每台 Mac 同时最多运行一条由 WirePin 管理的隧道。

## 技术栈

- **应用**：使用 Swift 开发，以 SwiftUI 构建 macOS 原生界面。
- **进程通信**：应用通过 XPC 与后台助手通信。
- **测试**：单元测试使用 Swift Testing，界面测试使用 XCTest。

## 参与贡献

通过仓库 Issues 反馈问题时，请注明 WirePin 的版本号或提交哈希、macOS 版本和复现步骤。分享配置、截图或日志前，请移除或遮盖私钥、预共享密钥、端点地址和 IP 等敏感信息。

贡献代码时，可 Fork 仓库并创建分支。提交 Pull Request 前，请验证相关改动，并在说明中写明修改原因和验证结果。新增功能或较大的行为变更，建议先在 Issue 中讨论。

## 许可证

Copyright (c) 2026 WirePin contributors

WirePin 自有代码采用 [GNU Affero General Public License v3.0](LICENSE)（`AGPL-3.0-only`，仅第 3 版）。项目名称「WirePin」「隧舟」及自有品牌素材不在该许可的授权范围内。
