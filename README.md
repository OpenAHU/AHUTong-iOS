# 安大通 iOS

安大通支持 iOS 17 及以上版本。登录后可以查课表、成绩、考试和空教室，也可以从「小工具」打开校园邮箱、考勤、必吃榜和校园卡服务。只想看课表时，可以使用体验账户导入本地课表。

## 常用设置

- 在课表右上角打开设置，可将每周的第一天改为周日。课程日期不变。
- 在「设置 → 偏好设置 → Siri 与快捷指令」查看[付款码、扫一扫和课表查询](docs/shortcuts.md)的用法。
- 在「设置 → 意见反馈 → 问题反馈」预览要发送的内容。网络详情默认关闭，勾选后可能包含账号信息。详见[隐私与数据用途](docs/release/privacy-data-map.md)。

## 本地开发

日常开发使用 [develop](https://github.com/OpenAHU/AHUTong-iOS/tree/develop)。GitHub 默认分支 `main` 用于正式发布和紧急修复。请准备 macOS、Xcode 26 或更高版本、XcodeGen 2.45.4 或更高版本，以及 Rust stable。

```bash
git clone --branch develop https://github.com/OpenAHU/AHUTong-iOS.git
cd AHUTong-iOS
git submodule update --init --depth 1 Vendor/sdk Vendor/GuiXu-Rust
xcodegen generate --spec project.yml
open AHUTong.xcodeproj
```

选择 `AHUTong` scheme 和本机 iPhone 17 Pro 模拟器。安装、调试和测试都用这台设备。工程配置改在 `project.yml`，再运行 XcodeGen。模拟器需要从源码构建。

提交前请阅读[开发规范](AGENTS.md)和[测试说明](docs/ci.md)。维护校园服务时可查阅[支付与订单恢复](docs/payments/gateway-contract.md)、[必吃榜](docs/operations/canteen.md)和 [Sentry 诊断](docs/operations/sentry.md)。
