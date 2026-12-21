# 安装与桌面课表

## TestFlight 校园版

使用 `AHUTong-TestFlight` scheme 的 Archive 动作和 `TestFlight` 配置。主程序使用 `org.openahu.ahutong`，扩展使用 `org.openahu.ahutong.widget`，共享组为 `group.org.openahu.ahutong.shared`。常规开发版与 TestFlight 使用不同的版本设置。

- 这轮测试保留 `MARKETING_VERSION = 1.0.0`。下一次打包只递增 [project.yml](../../project.yml) 中的 `&tfBuild`，主程序和小组件共用该值。导出时关闭自动管理版本和构建号，核对 IPA 内两份 Info.plist。
- 生成归档前配置[必吃榜写入参数](../operations/canteen.md)，验证归档和导出包，不把签名文件、配置、日志或 IPA 提交到 Git。
- 从免登录版升级前，建议先在课表设置导出 JSON。校园版的体验账户可在课表设置中导入本学期或下学期的课表。
- 对外分发时如实更新测试说明、账号访问方式和加密信息。重大功能更新按 [Apple 审核指南第 2.2 条](https://developer.apple.com/cn/app-store/review/guidelines/#beta-testing) 提交 TestFlight App 审核。

### 本地导出 Transporter IPA

1. 用 XcodeGen 重新生成工程。通过私密环境注入必吃榜配置，使用 `AHUTong-TestFlight`、`TestFlight` 和 `generic/platform=iOS` 执行 `xcodebuild archive`，保留签名归档和 dSYM。核对 App、Widget 的团队、版本、共享组及各自的 dSYM UUID。
2. 将归档路径赋给 `ARCHIVE`，将独立的本地导出目录赋给 `OUT`。在临时的 `ExportOptions.plist` 设置 `method=app-store-connect`、`destination=export`、`signingStyle=automatic`，`teamID` 取归档的 `ApplicationProperties.Team`。布尔项 `manageAppVersionAndBuildNumber` 和 `testFlightInternalTestingOnly` 设为 false，`stripSwiftSymbols` 和 `uploadSymbols` 设为 true。
3. 运行下列命令导出和验证。开发签名的归档可由 Xcode 在导出时重新签名。即使本地钥匙串只列出开发签名，也应实际尝试导出并检查最终签名。

```bash
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$OUT" -exportOptionsPlist "$OPTIONS"
CHECK="$(mktemp -d)"
ditto -x -k "$OUT/安大通.ipa" "$CHECK"
APP="$CHECK/Payload/AHUTong.app"
codesign --verify --deep --strict "$APP"
python3 scripts/verify-widget-bundle.py "$APP" --require-signature --require-release
python3 scripts/configure-canteen-key.py "$APP" --verify-app --require-key
```

其中 `OPTIONS` 是上一步生成的 plist 路径。解包后核对 App 和 Widget 的版本号、构建号、Apple Distribution 签名及 App Store 描述文件。确认 `beta-reports-active` 为真、`get-task-allow` 为假或缺省，证书与描述文件匹配，并验证必吃榜配置与归档一致。校验通过后将 IPA 存为「下载/安大通-版本号-Build构建号.ipa」，核对 SHA-256，保留已有文件。只请求导出时，到此结束，交由用户用 Transporter 上传。

### 让旧版提示更新

Build 5 开始可在 TestFlight 构建配置注入 `AHUTONG_NOTICE_SUBSCRIPTIONS`，值为已验证的推送服务 HTTPS 地址，路径为 `/v1/subscriptions`。客户端会从同一服务读取 `/v1/testflight.json`。确保 [Worker 的外测组配置](../../Services/Push/README.md)与受众一致。导出后核对主应用签名中 `aps-environment` 为 `production`。未配置服务时隐藏推送入口，保留官网清单检查。

独立 alpha 使用开发签名及独立 Sandbox 服务，启用 `AHUTONG_ALPHA` 并按对应的 TestFlight 版本和构建号判断是否有更新。不要将 alpha 安装包自己的版本号用于外测比较。两端的应用标识、推送主题、凭据和订阅不能混用。

兼容 Build 3 和 4 时，可将原站 `/ahutong/testflight.json` 单独映射到 Worker 的同名路径。未映射时，外测组确认可安装后，将[版本清单模板](testflight.example.json)中的 `version` 和 `build` 改为实际对外开放的版本号与整数构建号，`joinCode` 填入该组 Apple 公开链接 `https://testflight.apple.com/join/` 后的 8 位代码。仅使用可公开的外测组，不在清单中放置私密邀请或密钥。空代码会停用提示。

将文件作为官网静态资源 `public/ahutong/testflight.json` 发布，确认 `https://openahu.org/ahutong/testflight.json` 直接返回这份 JSON。清单发布独立于构建。请勿在仅上传、等待审核或尚未开放安装时提前更新清单。

包含检查功能的 TestFlight 版在同意隐私政策、进入主界面时检查。先比较版本号，再比较同版本的构建号。用户处理弹窗后，同一安装只再提醒更高的版本组合。检查成功后在本次运行中间隔一小时再查，清单缺失、格式异常或网络失败时五分钟后可重试。提醒在应用前台展示，不依赖系统通知授权。

Debug、TestFlight 和使用 `AHUTONG_ALPHA` 编译的本机测试版可以在「设置」连续点按版本卡片 10 次（相邻不超过一秒）。「预览更新弹窗」复用正式提示，「发送模拟更新通知」只在本机安排 5 秒后的通知。模拟结果不写入正式提醒记录。外测说明中应注明调试入口及模拟功能。

## 用 Sideloadly 或 AltStore 安装

从 [GitHub Actions](https://github.com/OpenAHU/AHUTong-iOS/actions/workflows/ios-unsigned-ipa.yml?query=branch%3Adevelop) 下载最近 7 天内成功构建的 `AHUTong-unsigned-ipa-构建编号`。解压后选择 `AHUTong-unsigned.ipa`，用自己的开发者账号重签。保留 `PlugIns/AHUTongWidget.appex`，否则系统找不到课表小组件。

更新时尽量沿用原签名团队、Bundle ID 和 Keychain 授权，直接覆盖安装。先卸载可能丢失本机数据。安装有效期取决于签名和描述文件。请勿上传账号密码、证书、描述文件或签名后的 IPA。

## 添加课表小组件

1. 打开安大通，进入「课表」，确认当前学期、周次和课程正确。
2. 长按主屏幕空白处，点「编辑」或「+」，搜索「安大通课表」并添加。
3. 长按小组件，选择「编辑小组件」调整外观。希望自动同步时，请将「课表码」留空。

校园版小组件右上角的「校园卡」会在安大通内打开付款码，需登录校园账号。点课程区域打开课表。默认跟随应用主题，手动选择的深浅色优先。

## 共享课表

1. 在「课表 → 课表设置」点「共享课表」，选「生成并复制分享码」。确认后可将分享文案发给使用安大通 Android 或 iOS 的好友。分享码 30 分钟有效，每日最多生成 5 次。
2. 在同一页面粘贴好友的 8 位分享码或整段文案，选择「导入并列课表」。仅能导入本学期的课表。导入后可切换「我的」「并列」「对方」。对方课程带爱心标记，不参与自己的提醒和自动小组件同步。
3. 在共享课表页可关闭并列或删除副本。换人、调课或换学期时，先删除副本再导入新码。

## 手动导入小组件

1. 长按桌面上的安大通课表，选择「编辑小组件」。可使用好友发来的分享码，也可在「小工具 → 添加课表小组件」生成自己的分享码。体验账户在「课表设置」中也能生成。
2. 在 30 分钟内将分享码粘贴到「课表码」，退出编辑。首次导入需要联网，之后可离线显示当学期课表。旧版 AHU1 课表码仍可使用。
3. 清空课表码可恢复自动同步。每个小组件单独设置，换号或退出登录后手动配置仍会保留。

分享码包含课表的读取权限，请仅发给信任的人。个人课表变更后需重新生成并替换原码。

## 常见问题

| 现象 | 处理方法 |
| --- | --- |
| 添加列表没有安大通 | 安装后先打开一次 App。仍找不到时，检查重签工具是否移除了扩展。 |
| 能添加，但提示没有共享权限 | 可以手动导入。若需要自动同步，App 和扩展须由同一团队签名，且双方的描述文件和签名都允许访问同一个 App Group。 |
| 能看到课程，但调课后没变化 | 查看「编辑小组件」里的课表码。填过码就需要重新导入，留空时请到 App 里刷新课表。 |
| 提示课表码无效 | 确认是本学期的课表，在分享码有效期内重新导入。 |
| 没有「课表码」输入框 | 确认当前安装的 App 和扩展都已更新，并且使用的是「安大通课表」。 |

仍有问题时，可从「小工具 → 添加课表小组件 → 分享安装检查」导出签名和同步状态。检查结果不含账号、课表码、课程名或地点。

## 开发者检查

按 [README](../../README.md) 生成工程。在 Xcode 中为 App 和 Widget 选择同一开发团队和已获授权的标识。连接并解锁 iPhone，选择设备运行。修改共享组名称本身不会获得权限。

构建真机 Archive 后，使用 `scripts/package-resignable-ipa.py` 生成重签包。检查最终签名和自动同步权限时运行以下命令。

```bash
python3 scripts/verify-widget-bundle.py /path/to/AHUTong.ipa --require-signature --require-release
```

最后在真机上刷新一次课表，确认桌面内容更新。手动导入另测一次，检查非连续周课程、编辑后更新，以及清空课表码后的自动同步。
