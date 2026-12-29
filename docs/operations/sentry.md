# Sentry 诊断与反馈

进入 [ahutong-ios](https://ratatoskr.sentry.io/settings/projects/ahutong-ios/) 后，先选 `production` 和目标版本，再核对时间范围。诊断事件仅将匿名随机安装标识 `dau_id` 写入 `user.id` 以便按安装去重统计影响范围，不包含任何个人或校园账号资料。

## 排查问题

| 现象 | 先看什么 |
| --- | --- |
| 崩溃、异常退出或卡顿 | 在 Issues 区分未处理的崩溃、MetricKit 报告和普通错误，再看 Release Health。 |
| 教务或校园卡登录反复失效 | 查 `session-refresh-failed` 的 `ahu.scope`、`ahu.failure` 和可用的网络错误码。先分清网络失败、续期推迟、验证码失败和明确拒绝登录。 |
| 桌面课表没有内容 | 查 `widget-sharing-unavailable` 的 `ahu.widget_issue`。共享授权缺失和快照写入失败要分开排查。参见[安装说明](../release/readiness.md)。 |
| 用户主动反馈 | 在 User Feedback 按时间和版本定位。只查看处理该问题所需的附件，勿将原始网络详情贴到公开 Issue。 |
| 页面或请求耗时 | 在 Explore → Spans 查看 UI 和 HTTP 记录。Release 性能采样率为 10%。 |

`app.dau` 独立采样，按设备本地日期和随机安装标识 `dau_id` 去重。它统计活跃安装量，同一人可能使用多台设备。

## 登录续期

在 Issues 搜索 `ahu.signal:session-refresh-failed`，再按构建筛选。问题标题直接显示 `ahu.scope`（`academic` 教务或 `campusCard` 校园卡）和 `ahu.failure`。判断趋势时按版本分开看，旧构建的 `deferred` 无法追溯具体原因。

| 常见原因 | 含义 |
| --- | --- |
| `notForeground` | 前台窗口尚未就绪，或静默登录期间进入后台（属预期生命周期推迟，不再作为 warning 上报） |
| `formUnavailable` / `interactionRequired` | 教务表单未就绪或脚本未成功提交 / 校方要求进一步操作 |
| `network` / `timedOut` | 网络失败或超时，具体请求可能先于 60 秒静默登录上限结束 |
| `sessionExpired` | 续登后校验或安全查询重试仍返回会话失效 |
| `credentialsUnavailable` / `credentialsRejected` | 缺少登录信息 / 明确拒绝凭据 |
| `captchaRecognitionFailed` / `captchaRejected` | 验证码识别失败 / 校方拒绝验证码 |

教务和校园卡分别冷却。首次临时失败后，自动续登等待 15 秒，连续失败时每次等待 60 秒。成功或切换账号后重置，主动重试不受限。

同一进程内相同的失败记录会去重。取消和冷却期间跳过的续登不重复上报，事件数不代表提示次数。

## 采集范围

用户接受当前隐私政策后启动诊断，撤回后停止并清理诊断缓存。自动事件过滤请求正文、错误原文、用户资料和栈变量，不启用截图或会话回放。

「设置 → 意见反馈 → 问题反馈」允许逐次选择和预览附件。运行、错误和网络记录在内存中保留最近 10 分钟，合计最多 5 MiB。网络详情默认关闭，可能包含账号、Cookie、Token 和查询结果。换号或退出后，原预览失效。页面提示提交成功表示已交给发送队列。

单独导出日志时，App 使用 `AHUTONG-LOG-1` 公钥格式加密，只写入密文。直接反馈通过 Sentry SDK 的 HTTPS 通道发送。详见[隐私与数据用途](../release/privacy-data-map.md)。

## 构建与测试

SDK 版本和静态链接配置见 [project.yml](../../project.yml)。CI 工作流从同一份 Archive 上传 dSYM，令牌放在 Actions Secret `SENTRY_AUTH_TOKEN` 中。本机导出 TestFlight Archive 后同样应执行 `SENTRY_CONFIG_FILE=/path/to/.sentry-ios.local.json bash scripts/upload-sentry-symbols.sh "$ARCHIVE"` 上传匹配符号，核对崩溃符号时以实际构建的 UUID 为准。

普通测试使用本地拦截。只有明确要验证线上收件时才设置 `AHUTONG_SENTRY_SMOKE=1`，且只发送合成数据。
