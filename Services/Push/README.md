# 安大通推送服务

服务使用一个 Cloudflare Worker 和 D1。TestFlight 适用于一个指定的 iOS 公开外测组，所有安装与队列按环境隔离。仓库配置仅供本地测试，PUSH_MODE 默认为 off，数据库 ID 是占位值。Worker 不参与上传构建、提审或分发。只有可测试的公开构建才进入清单。

## 本地验证

使用 Node.js 24，在本目录运行以下命令。测试会在内存中生成临时密钥并使用模拟 APNs，Miniflare 拒绝向外部发起请求。

```sh
npm ci
npm test
```

## 服务配置

在 Edge 的 Cloudflare 控制台分别管理 alpha 和 TestFlight。每端使用独立 Worker、D1、令牌加密密钥和仅限该应用及环境的 Apple 推送密钥。不要把生产密钥共享到预览环境。只托管凭据时保持 `PUSH_MODE=off`，不要启动生产定时器。

1. 在对应的空 D1 数据库执行 [基础表](migrations/0001_push.sql)、[限流表](migrations/0002_rate_buckets.sql)、[投递结果](migrations/0003_receipt.sql) 和 [来源检查](migrations/0004_notice_checks.sql)，把数据库绑定为 `DB`。
2. 运行 `npm run check`，将生成的 `build/index.js` 全文部署到目标 Worker 的模块入口。检查 `GET /health` 返回的 JSON 中 `ok` 为 true。默认模板也可能返回 200，健康检查不验证 APNs。
3. 配置下表的变量和加密 Secrets。启用接收前配置每分钟一次的 Cron 触发器。在弹窗点「添加」后，还要点击设置页底部的「保存」，刷新页面确认「下次」仍显示时间。检查第一次实际调用，确认过期清理可以持续执行。首次生效可能需要 [最多 15 分钟](https://developers.cloudflare.com/workers/configuration/cron-triggers/)。停用发信但仍有历史数据时保留清理任务。
4. 未配置原生限流绑定时，用 D1 按来源和分钟限制订阅及事件请求。只保存当前时间窗的来源摘要和请求次数，过期后每小时清理。大流量部署优先在边缘限流，减少数据库写入。

| 变量 | 用途 |
|---|---|
| `PUSH_MODE` | `off` 禁止登记与发送，`register` 仅允许生产端登记、退订和过期清理，`sandbox` 仅限已指定测试设备，`production` 启用已配置的正式来源 |
| `NOTICE_SOURCES` | 通过实测的栏目，使用英文逗号分隔的 `campus,academic,graduate` 子集。空值关闭学校公告采集 |
| `ASC_GROUP_ID` | App Store Connect 公开外测组的资源 ID。生产环境缺失时不发布 TestFlight 版本清单或新版本事件 |
| `TF_MANIFEST` | 可选。alpha 仅从可信的生产服务读取公开的 `/v1/testflight.json`，不持有生产端的 App Store Connect 密钥。未配置时不采集新版本 |
| `SANDBOX_TOPIC` | 沙盒填独立 alpha 的 Bundle ID，不能复用生产主题。真机开发签名必须包含推送权限 |

通过 Cloudflare Secrets 分别注入以下配置。APNs 使用独立的应用范围密钥。App Store Connect 使用有权读取该 App 测试组和构建的最小权限团队密钥，两把私钥不可混用。

- `APNS_TEAM_ID`、`APNS_KEY_ID`、`APNS_PRIVATE_KEY` 用于 APNs。私钥保留完整 PKCS#8 PEM 换行。
- `TOKEN_AES_KEY` 是 32 个随机字节的 Base64 表示，用于保护 D1 内的设备令牌。丢失或直接替换会使已有登记无法解密，轮换时先迁移密文或安排重新注册。
- `SANDBOX_TOKEN_HASH` 是允许测试的单台设备令牌小写十六进制字符串的 SHA-256 十六进制摘要。alpha 开启接收通知后可以在「设置 → 推送通知」复制本机摘要。更换手机或令牌后需更新白名单。
- `ASC_ISSUER_ID`、`ASC_KEY_ID`、`ASC_PRIVATE_KEY` 供 App Store Connect API 读取外测状态。可用独立的 `ASC_WEBHOOK_SECRET` 验证 Apple 事件。

App Store Connect 中仅订阅外部测试构建状态变化事件，地址为 `POST /v1/apple`。验证原始请求体的 Apple 签名后，服务仅以该事件触发重新查询。每五分钟还会重新查询一次。必须同时满足外测组与 `org.openahu.ahutong` 一致、组为外部组、公开链接已启用、构建在该组内、iOS 平台、VALID、未过期且 IN_BETA_TESTING。审核通过或上传结束都不足以通知用户。根据最近一次上报的版本筛选设备。尚未重新打开 App 的设备可能保留旧版信息。

## iOS 订阅和版本检查

- App 构建时注入 `AHUTONG_NOTICE_SUBSCRIPTIONS=https://实际域名/v1/subscriptions`，在 xcconfig 中使用 `https:/$()/实际域名/v1/subscriptions` 避免双斜杠被解析为注释。先核对成品 Info.plist 和签名权限。没有服务地址时不请求远程推送权限。
- `PUT /v1/subscriptions` 使用随机安装凭证与必选的 APNs 令牌、所选栏目，只在订阅 `testflight` 时带版本与整数构建号。使用同一凭证的 `DELETE` 可以重复执行。登记和退订只接受 204 确认，网络恢复后重试最新选择。不要记录 Authorization 和请求体。
- 只从推送服务的 `GET /v1/testflight.json` 读取 App Store Connect 核实的外测构建。没有可安装版本或已过期时返回 404。超过 15 分钟未核实且构建尚未过期时返回 503，暂停队列并保留待发记录。alpha 不使用官网清单。
- 通知只携带版本信息或白名单内的学校文章地址。App 不采信通知里的 TestFlight 跳转地址，点击后再次核验清单。校园公告首次读取或中断满 24 小时后恢复时只建立基线，不补发历史列表。HTTP 412、解析失败和空列表均保留旧记录。保持失败来源关闭，先确认官方可用数据源。

## 手动发送单机测试

仅在隔离的沙盒 D1 执行一次 [单机视图](tools/alpha-only.sql)。生产库不得创建这个视图。确保 `PUSH_MODE=sandbox`，测试机已登记且开启「学校」通知。

用 Edge 在本地打开 [单机推送页](tools/alpha-notification.html)。编辑标题和正文，点击「复制发送命令」，在 `ahutong-push-test` 的 D1 控制台执行。点击「复制状态查询」并在同一控制台执行可查看回执。同一命令重复执行会去重，消息 15 分钟后过期。定时器尚未生效时，已配对的 alpha 再次同步订阅也会尝试投递一条本机待发的手动消息。生产环境不走此路径。视图只在库中恰好有一台设备且已订阅学校通知时返回目标，发信前还会校验设备摘要。沙盒的 `last_result` 只记录阶段或 HTTP 状态与已知 Apple 错误码，随投递记录清除。不需要原始设备令牌。不要发送含私人信息的内容，命令本身也可能留在控制台历史中。

## 负载与验收

定时任务每分钟触发，轮流处理不同来源。小规模测试可直接从 D1 每轮处理 6 台，批量发布建议绑定 Cloudflare Queues。将同一个独立队列作为 JOBS 生产者和消费者，每次消费一条批消息。队列仅包含事件 ID、安装摘要和尝试序号。每分钟最多入队 100 批，每批 6 台。不使用队列时，采集校园公告的分钟会跳过投递。以下为配置片段，把占位名称换成该环境的实际队列名。

```json
{
  "queues": {
    "producers": [{ "binding": "JOBS", "queue": "ahutong-deliveries" }],
    "consumers": [{ "queue": "ahutong-deliveries", "max_batch_size": 1, "max_retries": 3 }]
  }
}
```

登记模式不读取公告或发布版本清单，也不向 APNs 发送任何消息。生产投递只允许已开启的栏目，拒绝手动测试批次。停用某个来源后，该来源已排队的消息也不能通过。投递前重新核对订阅与版本，同一安装在投递窗口内对学校和研究生院转载的同一链接只发送一次。首次成功抓取仅建立基线。投递前记录发送状态，签名失败或 Apple 明确返回可重试的错误时退避重试，失效令牌会被清理。发送结果不明时标记为 `uncertain`，不自动重发。若进程在发送期间中断，`sending` 也不会被重复领取。这样可能漏发，APNs 接受也不保证终端展示。

iOS 订阅与退订失败时按 15 秒、30 秒逐步退避，上限 15 分钟，回到前台后继续同步最新选择。设备离线期间未同步的栏目设置不能撤回已发往 Apple 的通知。

通知正文与投递明细在投递窗口到期后按小时清理，普通窗口最长 24 小时。每天清理连续 90 天未同步的登记和过期超过 90 天的去重记录。各来源保留最近检查时间，TestFlight 仅保存当前清单至过期。D1 [恢复历史](https://developers.cloudflare.com/d1/reference/time-travel/)独立于在线表，免费计划可恢复近 7 天。

上线前先在隔离账号或测试项目测量 CPU 时间、D1 实际读写、队列积压及 APNs 返回码。验证弱网重试、撤回订阅、前后台和冷启动点击。所有公开登记都需要限流。当前随机凭证只证明对本机订阅的控制权，不能证明 App 来源。暴露大规模公开流量前评估 App Attest 和额外的 Cloudflare 流量防护。未实测前勿将测试环境改作生产。
