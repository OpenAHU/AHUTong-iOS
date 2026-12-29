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
            "了解个人信息的使用与存储方式，以及如何管理授权。"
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
            您可以通过安大通查询课表、查看考试安排和使用校园卡服务。已同步的课表保存在本机，供您离线查看。本政策说明安大通如何处理您的个人信息，以及您可以如何管理授权和本机数据。

            一、校园账号与服务
            经您同意，安大通使用您在应用或校方登录页输入的学号和密码向安徽大学统一身份认证系统登录。登录成功后，凭据及会话 Cookie 保存在仅限本机访问的 iOS 钥匙串中。登录密码仅用于校方认证，不会发送至开发者服务器。
            在您打开应用、返回前台或使用相关功能时，安大通可自动连接安徽大学相关系统，更新登录状态、同步课表、预加载付款码或查询余额。
            校园卡登录如需识别验证码，安大通仅向 openahu.org 发送本次验证码图片，不附带学号、密码或 Cookie。支付须经您确认，六位支付密码仅在本次操作中短暂使用。教务考勤支持查询记录、提交申诉及撤销未审核申诉，仅与校方考勤系统通信，不请求抓拍照片。评教问卷仅在您确认提交时发送给校方。洗衣房在本机读取本账号的电费预设，匹配楼栋与楼层。查询龙河洗衣房时，仅向设备平台发送门店、机型和机房编号；磬苑洗衣房从 openahu.org 增量更新公开机位表，您主动从微信导入乐摇摇短期凭据后（仅存本机钥匙串，不上传至安大通服务器），安大通直接向 m.leyaoyao.com 查询设备空闲状态。
            研究生账号通过校方研究生教务系统验证身份，课表与成绩按账号保存在本机。研究生教学周根据 inchangejiang.cn 的公开校历计算，校历查询不附带校园凭据。
            使用校园邮箱时，安大通连接校方系统及网易企业邮箱。邮箱会话单独保存在钥匙串中，邮件和联系人信息在内存中处理，下载的附件临时保存在本机。

            二、课表与常用工具
            课表和考试时间预测结果按账号保存在本机。安大通从 inchangejiang.cn 获取公开考试时段表，在本机匹配课程号。如缺少相应年份的节假日数据，安大通从 jsDelivr 或 GitHub 获取公开日历。考试时间预测及放假、调休提示仅供参考，具体安排以学校通知为准。
            TestFlight 版从 openahu.org 获取公开的更新信息，在本机比较版本号和构建号。检查更新无需发送账号、设备标识或已安装版本。
            校园通知读取校方公开公告。同意接收推送后，通知服务会收到设备推送令牌、随机订阅标识和所选栏目。仅订阅 TestFlight 更新时附带应用版本和构建号。关闭推送会请求删除登记，不会发送学号或登录凭据。
            打开年度报告后，学籍、校园卡消费、课表、考试与考勤数据在本机汇总，按账号缓存当天的统计结果。应用向 openahu.org 查询入口，从 ahutongassests.muxyang.com 获取签名页面资源，不向这些服务发送报告内容。您可以自行保存或分享报告图片。
            查询天气时，安大通向 uapis.cn 发送城市名称。您可手动输入城市或授权定位。定位失败时，可根据 IP 地址查询。
            自定义背景仅在本机保存处理后的照片副本，视差数据仅在本机使用。扫码识别在本机完成，支持的链接由相应应用打开。淘身份码由淘宝展示，多身份码由拼多多展示。
            查询必吃榜时，安大通向 inchangejiang.cn 发送筛选条件，并在本机分析账单。仅在您预览并确认贡献后，才向该服务发送近 30 天正餐的终端号、时间、金额、食堂及楼层，或您补充的窗口名称、位置和样本笔数。时间和地点可能反映您的活动规律，去标识化后的记录无法按个人撤回。
            使用外卖取餐时，您可选择「自己填写」模式（个人 15 位取餐号仅保存在本机钥匙串，请求直连递易接口，不经过安大通服务器），或在阅读并明确同意《外卖取餐隐私说明》后使用「云端代开」模式（向 inchangejiang.cn 请求临时取餐凭据并上报最小化开柜流水：学号、柜机编号、格口、时间与结果，用于争议追溯与安全审计，保存 30 天后自动删除，不含取餐码、手机号、密码或连接 IP）。扫码反馈缺失柜机时，仅在本机识别并向配置服务提交小煌柜编号。
            使用上述网络服务时，相应服务方可获取您的连接 IP 地址。

            三、运行诊断与意见反馈
            您同意本政策后，安大通会自动向 Sentry（sentry.io，德国接收节点）发送脱敏后的崩溃与异常退出记录、设备及版本信息、应用运行与自动登录故障记录和抽样性能数据，用于排查故障和改善性能。安大通还会向 Sentry 发送随机安装标识和本机日期，用于统计活跃安装数。
            自动报告不含账号、密码、Cookie、Token、课程、邮件或付款码，也不包含截屏或录屏。Sentry 可能在本机缓存待发送的报告，服务端按项目设置的期限保存报告。
            诊断日志仅在内存中保留最近 10 分钟的内容，最多 5 MiB。提交反馈时，安大通会将您填写的说明和选定的日志发送至 Sentry。网络详情默认关闭，开启后可能包含学号、Cookie、Token 和查询结果，请在提交前预览。日志不记录登录密码、支付报文正文或邮件正文。导出文件经加密处理，是否分享由您决定。

            四、授权与本机数据管理
            您可以拒绝授权，也可以在「设置 → 偏好设置」中关闭「保存登录信息并自动续期」以撤回授权。撤回后，安大通将停止新的诊断上报，清理本机诊断缓存并删除当前校园账号的登录凭据。拒绝或撤回授权后，您仍可使用体验课表。
            选择「设置 → 清除本机数据」将退出登录，删除本机课表、缓存、背景副本和偏好设置，并重置授权。相册中的原图不受影响。为避免重复扣款，待确认的支付记录将保留至结果明确。此操作不影响已发送或分享的内容。
            仅在您确认生成分享码后，安大通才把本学期的课程名、时间、地点和随机限额标识发送到 inchangejiang.cn。从共享课表页生成时还会包含教师。持码人可在 30 分钟内领取课表，导入后在本机保留只读副本。
            小组件默认通过本机共享容器读取个人课表。填写分享码后，小组件会向同一服务领取并在本机保存课表。手动配置在退出登录后保留，清空课表码或移除小组件可停止显示。

            五、信息保护与联系方式
            您的学号、密码、课表、账单、邮件及背景照片不会自动上传至开发者服务器。安大通仅为本政策所述目的处理您的个人信息，不向第三方出售，也不用于广告投放或跨应用跟踪。
            如您对本政策有疑问或希望申请删除相关信息，可通过「设置 → 意见反馈」联系维护者。请勿在反馈中填写密码。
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
