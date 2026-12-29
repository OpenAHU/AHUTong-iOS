# iOS 测试与构建

## 本地检查

在 iOS 仓库根目录运行。若 `xcode-select -p` 指向 Command Line Tools，可先为当前终端设置 `DEVELOPER_DIR`，否则部分依赖 iPhoneOS SDK 的打包测试会跳过。

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
python3 scripts/check-swift-test-budget.py
python3 scripts/ci-test-shards.py validate
python3 -m unittest discover -s scripts/tests -v
xcodegen generate --spec project.yml
```

Swift 单元测试方法上限为 800。UI、Python 和 Rust 测试单独统计。新增 UI 测试后检查 `.github/ci-test-shards.json`，每个测试只能分到一组。下面的命令可查看一组测试的实际选择器。

```bash
python3 scripts/ci-test-shards.py options ui-settings
```

本机安装、调试和测试都用已有的 iPhone 17 Pro 模拟器，串行运行，测试数据与日常使用的账号分开。若已安装多个系统版本，可用 `xcrun simctl list devices available` 确认设备，再将命令中的 `name=iPhone 17 Pro` 换成 `id=设备编号`。以下命令只跑 Swift 单元测试和启动性能测试。去掉两个 `-only-testing` 参数即可执行整个 scheme。

```bash
xcodebuild -project AHUTong.xcodeproj -scheme AHUTong \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -parallel-testing-enabled NO \
  -only-testing:AHUTongTests \
  -only-testing:AHUTongUITests/StartupScheduleUITests/testLaunchPerformance test
```

## 看懂 CI 结果

[完整 CI](../.github/workflows/ios-ci.yml) 在推送和 PR 时检查 `develop`、`main`，也可手动运行。先测试 Rust、Python 并生成一份测试产物，再由各组复用。Swift 单元测试在 `ui-navigation` 组运行。UI 测试失败时允许一次重试，重试通过会在摘要中标记。

`ui-settings` 中的启动测试每轮先结束上一个进程，再从调用 `launch()` 计时到首页可见且课表按钮可点击。CI 从 `xcresult` 检查 5 个有效样本并报告中位数。这个时间包含 UI 自动化开销，不能和旧版系统启动指标或真机耗时直接比较。

排查失败时下载对应分组的附件，用 Xcode 打开 `.xcresult` 查看失败步骤、截图和重试记录。启动测试另附 `launch-metrics.json`。不要把打包成功当成测试通过。

## 真机产物

- [Build unsigned IPA](../.github/workflows/ios-unsigned-ipa.yml) 生成供重签的 IPA，检查版本、扩展、课表码配置、快捷指令和签名声明。IPA 保留 7 天，dSYM 保留 30 天。
- [Release readiness archive](../.github/workflows/ios-release-readiness.yml) 检查隐私清单和归档内容，Archive 保留 7 天。

两者中，[Build unsigned IPA](../.github/workflows/ios-unsigned-ipa.yml) 仅支持手动触发（`workflow_dispatch`），不再随 `develop` 推送自动运行；[Release readiness archive](../.github/workflows/ios-release-readiness.yml) 在 `develop` 的应用或构建配置变更后运行，也可手动触发。真机包需要 [必吃榜写入配置](operations/canteen.md)。配置 [Sentry 令牌](operations/sentry.md) 后，工作流会上传同一份 Archive 的符号文件。不要把密钥写进工程、测试或日志。
