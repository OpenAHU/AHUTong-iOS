# 安大通 iOS

安大通支持 iOS 17 及以上版本。登录后可以查课表、成绩、考试和空教室，也可以从「小工具」打开校园邮箱、考勤、必吃榜和校园卡服务。只想看课表时，可以使用体验账户导入本地课表。

## 本地课表版

在下方生成的 Xcode 工程中选 `LocalSchedule` scheme。它与校园版共用主页、周课表、天气、电话本和课表小组件。管理课表无需联网。校园账号、支付、邮箱、自动诊断和自签更新只在校园版中提供。

- 在「课表」点右上角的加号录入课程。点课程查看详情，再点「编辑」修改或删除。课表设置里可以管理全部课程、校准教学周和导入导出 JSON。导入前请先导出要保留的课程。
- 在「小工具」可查看作息时间、搜索电话、添加小组件或查询天气。只有主动查询或刷新天气会向 UAPIs 发送城市名。上次天气结果会缓存在本机，设置中可清除。
- 设备构建的 App 和 Widget 使用同一套版本和签名配置。模拟器使用独立标识和共享组。真机需确认团队拥有两个标识和同一个 App Group。生成本地版归档后，使用 `python3 scripts/verify-widget-bundle.py /path/to/LocalSchedule.app --local-schedule --require-release` 检查，签名包再加 `--require-signature`。

## 校园版下载与使用

1. 登录 GitHub，打开 [iOS 安装包构建记录](https://github.com/OpenAHU/AHUTong-iOS/actions/workflows/ios-unsigned-ipa.yml?query=branch%3Adevelop)，选择 `develop` 最近一次成功的构建。
2. 在页面底部的 **Artifacts** 下载 `AHUTong-unsigned-ipa-构建编号`，解压得到 `AHUTong-unsigned.ipa`。附件保留 7 天。如果已经过期，需要等待下一次构建或请维护者重新打包。
3. 用 Sideloadly 或 AltStore 重签并安装。要用桌面课表，请保留小组件扩展。覆盖安装前先看[签名和更新说明](docs/release/readiness.md)。

**桌面上有小组件，却看不到课表？** 先打开 App 刷新本学期课表，再到「小工具 → 添加课表小组件」查看同步状态。重签后如果无法自动同步，可以[手动导入课表](docs/release/readiness.md#手动导入)。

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

选择 `AHUTong` scheme 和本机已有的 iPhone 17 Pro 模拟器。安装、调试和测试都用这台设备。工程配置改在 `project.yml`，再运行 XcodeGen。模拟器需要从源码构建，不能安装真机 IPA。

提交前请阅读[开发规范](AGENTS.md)和[测试说明](docs/ci.md)。维护校园服务时可查阅[支付与订单恢复](docs/payments/gateway-contract.md)、[必吃榜](docs/operations/canteen.md)和 [Sentry 诊断](docs/operations/sentry.md)。
