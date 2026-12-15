import Foundation

enum PrivacyConsentDecision: String, Codable, Equatable, Sendable {
    case unset
    case accepted
    case declined
}

enum AgreementDocument: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case disclaimer
    case privacy
    case community

    var id: String { rawValue }

    static let communityQQGroupURL = URL(
        string: "mqqapi://card/show_pslcard?src_type=internal&version=1&uin=1006203134&card_type=group&source=qrcode"
    )!

    var title: String {
        switch self {
        case .disclaimer:
            "温馨提示与免责声明"
        case .privacy:
            "隐私政策"
        case .community:
            "商业合作"
        }
    }

    var isRequired: Bool {
        self != .community
    }

    var summary: String {
        switch self {
        case .disclaimer:
            "了解开源版本、非官方分发和使用风险。"
        case .privacy:
            "了解校园服务、本机存储、诊断统计和撤回授权的方式。"
        case .community:
            "可选阅读，不影响使用应用。"
        }
    }

    var body: String {
        switch self {
        case .disclaimer:
            """
            1. 本项目完全开源，任何人均可基于本项目进行二次开发或分发。
            2. 由于开源特性，非官方渠道下载或安装的应用可能存在安全风险，请务必确保应用来源可信。
            3. 本应用仅为实现登录、教务、校园卡、天气、失物招领等用户主动使用的功能处理必要数据；处理范围和去向以隐私政策为准。
            4. 用户在使用本项目或其二次开发版本时，应自行判断安全性并承担相应风险。因非官方或非正版应用造成的财产损失，开发者不承担任何责任。
            5. 使用本应用即表示您已阅读并理解本免责声明，并同意自行承担使用风险。
            """
        case .privacy:
            """
            安大通重视你的隐私。学号、密码、课表、账单、邮件和背景照片不会自动上传给开发者。我们不出售个人信息，也不会将其用于广告或跨 App 跟踪。

            登录与校园服务
            同意后，App 从校方登录页读取你输入的学号、密码，将登录凭据和会话 Cookie 存入仅本机可用的 iOS 钥匙串。打开 App、回到前台或使用相关功能时，App 可自动向安徽大学系统续登、同步课表、预加载付款码和查询余额。登录密码不会发送到开发者服务器。
            校园卡登录需要识别验证码时，仅将本次验证码图片发给 openahu.org 识别，不附带学号、密码或 Cookie。考勤查询不请求抓拍照片。支付须由你确认，六位支付密码仅在本次操作中短暂使用。
            打开校园邮箱时，App 连接校方及网易企业邮箱。邮箱会话单独保存在钥匙串，邮件和联系人在内存中处理，下载的附件临时保存在本机。

            课表与工具
            课表和考试预测按账号在本机保存。预测从 inchangejiang.cn 下载公开时段表，在本机匹配课程号。缺少年度节假日数据时，从 jsDelivr 或 GitHub 获取公开日历。预测、放假和调休仅供参考，以学校通知为准。
            天气查询向 uapis.cn 发送城市名，城市可由你输入或经授权定位后取得。定位失败时可按 IP 查询。背景照片仅保存处理后的副本，视差数据不上传。扫码在本机识别，支持的链接交给相应 App 打开。菜鸟身份码通过淘宝页面展示。
            必吃榜向 inchangejiang.cn 发送筛选条件，账单在本机分析。仅在你预览并确认贡献后，才发送近 30 天正餐的终端号、时间、金额、食堂及楼层，或补充窗口的名称、位置和样本笔数。时间和地点可能反映活动规律，去标识记录无法按个人撤回。网络服务可见连接 IP。

            诊断与反馈
            同意本政策后，App 会自动向 Sentry（sentry.io，德国接收节点）发送脱敏的崩溃、异常退出、设备和版本信息、运行及续登故障记录、抽样性能数据，并使用随机安装标识和本机日期统计活跃安装。自动报告不含账号密码、Cookie、Token、课程、邮件或付款码，不截屏、不录屏。
            诊断日志在内存中保留最近 10 分钟，最多 5 MiB。主动反馈会发送你的描述和所选日志。网络详情默认关闭，开启后可能包含学号、Cookie、Token 和查询结果，请先预览。登录密码、支付及邮箱正文不采集。导出文件加密，由你决定是否分享。Sentry 可能在本机缓存待发送的报告，服务端按项目留存设置保存。

            你的选择
            拒绝或在「设置 → 偏好设置」关闭「保存登录信息并自动续期」，仍可使用体验课表。撤回后停止新诊断、清理本机诊断缓存并删除当前校园凭据，保留体验课表。
            「设置 → 清除本机数据」会退出登录，删除本机课表、缓存、背景副本和偏好，重置授权。相册原图不受影响。为避免重复扣款，待确认的支付记录保留至结果明确。
            小组件通过本机共享容器读取课表。手动复制的课表码含课程、时间和地点，在剪贴板保留 5 分钟。已粘贴的课表码由系统保存，请编辑或移除小组件清除。已分享或发送的内容不会随本机清除。隐私问题或删除请求可通过「设置 → 意见反馈」联系维护者，请勿提供密码。
            """
        case .community:
            """
            目前安大通的商业价值处于探索阶段，为了持久化发展、优化广大同学的体验，急需几名大一/大二的同学做发展规划。
            如果您有兴趣，欢迎联系我们！QQ群1006203134
            另外，如果您对安大通有任何想法或建议，也欢迎加群反馈！
            """
        }
    }
}

struct AgreementConsent: Codable, Equatable, Sendable {
    static let currentVersion = 7
    static let currentPrivacyPolicyVersion = 7

    var acceptedDocumentIDs: Set<String> = []
    var confirmedVersion: Int? = nil
    var privacyDecision: PrivacyConsentDecision = .unset
    var privacyPolicyVersion: Int? = nil

    static let empty = AgreementConsent()

    var hasAcceptedRequiredDocuments: Bool {
        acceptedDocumentIDs.contains(AgreementDocument.disclaimer.id)
            && privacyDecision == .accepted
    }

    var hasResolvedRequiredDocuments: Bool {
        acceptedDocumentIDs.contains(AgreementDocument.disclaimer.id)
            && privacyDecision != .unset
    }

    var isComplete: Bool {
        hasResolvedRequiredDocuments
            && privacyPolicyVersion == Self.currentPrivacyPolicyVersion
            && confirmedVersion == Self.currentVersion
    }

    func isAccepted(_ document: AgreementDocument) -> Bool {
        if document == .privacy {
            return privacyDecision == .accepted
        }
        return acceptedDocumentIDs.contains(document.id)
    }

    enum CodingKeys: String, CodingKey {
        case acceptedDocumentIDs
        case confirmedVersion
        case privacyDecision
        case privacyPolicyVersion
    }

    init(
        acceptedDocumentIDs: Set<String> = [],
        confirmedVersion: Int? = nil,
        privacyDecision: PrivacyConsentDecision = .unset,
        privacyPolicyVersion: Int? = nil
    ) {
        self.acceptedDocumentIDs = acceptedDocumentIDs
        self.confirmedVersion = confirmedVersion
        self.privacyDecision = privacyDecision
        self.privacyPolicyVersion = privacyPolicyVersion
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        acceptedDocumentIDs = try container.decodeIfPresent(
            Set<String>.self,
            forKey: .acceptedDocumentIDs
        ) ?? []
        confirmedVersion = try container.decodeIfPresent(Int.self, forKey: .confirmedVersion)
        privacyDecision = try container.decodeIfPresent(
            PrivacyConsentDecision.self,
            forKey: .privacyDecision
        ) ?? .unset
        privacyPolicyVersion = try container.decodeIfPresent(Int.self, forKey: .privacyPolicyVersion)
    }
}
