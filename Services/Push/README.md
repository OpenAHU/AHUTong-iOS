# 安大通推送服务

服务使用一个 Cloudflare Worker 和 D1。TestFlight 适用于一个指定的 iOS 公开外测组，所有安装与队列按环境隔离。仓库配置仅供本地测试，PUSH_MODE 默认为 off，数据库 ID 是占位值。Worker 不参与上传构建、提审或分发。只有可测试的公开构建才进入清单。

## 本地验证

使用 Node.js 24，在本目录运行以下命令。测试会在内存中生成临时密钥并使用模拟 APNs，Miniflare 拒绝向外部发起请求。

```sh
npm ci
npm test
npx wrangler d1 migrations apply DB --local
npm run dev
```

## 服务配置

将 `wrangler.jsonc` 复制为本地忽略的 `wrangler.test.local.jsonc` 或 `wrangler.production.local.jsonc`。为每个环境分别选择项目名、数据库、限流命名空间和队列，替换数据库 ID。队列和数据库内不可存放私钥。每条 Wrangler 命令都要用同一份 `--config`。先以 off 模式迁移和验证。不要在日志、构建参数、Git 或客户端放入密钥。

| 变量 | 用途 |
|---|---|
| `PUSH_MODE` | `off` 禁止登记与发送，`sandbox` 仅限已指定测试设备，`production` 用于正式 TestFlight |
| `NOTICE_SOURCES` | 通过实测的栏目，使用英文逗号分隔的 `campus,academic,graduate` 子集。空值关闭学校公告采集 |
| `ASC_GROUP_ID` | App Store Connect 公开外测组的资源 ID。缺失时不生成版本清单，不能订阅 TestFlight |
| `SANDBOX_TOPIC` | 沙盒填独立 alpha 的 Bundle ID，不能复用生产主题。真机开发签名必须包含推送权限 |

通过 Cloudflare Secrets 分别注入以下配置。APNs 使用独立的应用范围密钥。App Store Connect 使用有权读取该 App 测试组和构建的最小权限团队密钥，两把私钥不可混用。

- `APNS_TEAM_ID`、`APNS_KEY_ID`、`APNS_PRIVATE_KEY` 用于 APNs。私钥保留完整 PKCS#8 PEM 换行。
- `TOKEN_AES_KEY` 是 32 个随机字节的 Base64 表示，用于保护 D1 内的设备令牌。丢失或直接替换会使已有登记无法解密，轮换时先迁移密文或安排重新注册。
- `SANDBOX_TOKEN_HASH` 是允许测试的单台设备令牌小写十六进制字符串的 SHA-256 十六进制摘要。沙盒不发 TestFlight 更新。
- `ASC_ISSUER_ID`、`ASC_KEY_ID`、`ASC_PRIVATE_KEY` 供 App Store Connect API 读取外测状态。可用独立的 `ASC_WEBHOOK_SECRET` 验证 Apple 事件。

App Store Connect 中仅订阅外部测试构建状态变化事件，地址为 `POST /v1/apple`。验证原始请求体的 Apple 签名后，服务仅以该事件触发重新查询。每五分钟还会重新查询一次。必须同时满足外测组与 `org.openahu.ahutong` 一致、组为外部组、公开链接已启用、构建在该组内、iOS 平台、VALID、未过期且 IN_BETA_TESTING。审核通过或上传结束都不足以通知用户。根据最近一次上报的版本筛选设备。尚未重新打开 App 的设备可能保留旧版信息。

## iOS 和官网

- App 构建时注入 `AHUTONG_NOTICE_SUBSCRIPTIONS=https://实际域名/v1/subscriptions`，在 xcconfig 中使用 `https:/$()/实际域名/v1/subscriptions` 避免双斜杠被解析为注释。先核对成品 Info.plist 和签名权限。没有服务地址时不请求远程推送权限。
- `PUT /v1/subscriptions` 使用随机安装凭证与必选的 APNs 令牌、所选栏目，只在订阅 `testflight` 时带版本与整数构建号。使用同一凭证的 `DELETE` 可以重复执行。不要记录 Authorization 和请求体。
- `GET /v1/testflight.json` 与 `GET /ahutong/testflight.json` 使用同一条公开记录。超过 15 分钟未核实状态或构建过期时返回 404。老版本仅访问官网固定地址，需另外配置精确路径，避免改变整个站点。不能让未实现推送注册的旧包补收 APNs。
- 通知只携带版本信息或白名单内的学校文章地址。App 不采信通知里的 TestFlight 跳转地址，点击后再次核验清单。校园公告首次读取只建立基线。HTTP 412、解析失败和空列表均保留旧记录。保持失败来源关闭，先确认官方可用数据源。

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

投递前重新核对订阅与版本，按事件和安装去重。临时错误退避，失效令牌清理。送达后响应丢失仍可能发生，APNs 接受不保证终端展示。每天清理连续 90 天未同步的登记和过期超过 90 天的事件。

上线前先在隔离账号或测试项目测量 CPU 时间、D1 实际读写、队列积压及 APNs 返回码。验证弱网重试、撤回订阅、前后台和冷启动点击。所有公开登记都需要限流。当前随机凭证只证明对本机订阅的控制权，不能证明 App 来源。暴露大规模公开流量前评估 App Attest 和额外的 Cloudflare 流量防护。未实测前勿将测试环境改作生产。
