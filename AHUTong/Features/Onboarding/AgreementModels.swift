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
            "了解账号密码、Cookie、课表等数据的用途、本地存储和撤回方式。"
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
            1. 在您同意后，安大通会从安徽大学官方登录页读取您主动输入的学号和密码，并使用仅本设备可用的 iOS ThisDeviceOnly Keychain 保存。校园系统 Cookie 同样只保存在本机 Keychain。
            2. 正常情况下，您只需在首次使用 App 的安徽大学官方登录页手动输入账号、密码及页面要求的验证码。完成登录并同意保存凭据后，前台使用教务及校园服务时，即使此前没有校园卡 Cookie，App 也可使用本机 Keychain 凭据在隐藏 WebView 中建立或恢复 one.ahu.edu.cn、jw.ahu.edu.cn 和必要的 adwmh.ahu.edu.cn 校园会话。校园服务图形验证码从第一次连接起即可由 App 获取当次校方图片，发送到 openahu.org 的远程验证码识别接口，并将识别结果提交给校方；不再要求您为校园服务单独手动填写验证码。
            3. 远程验证码识别请求只包含当次验证码图片，不附带学号、密码、Cookie、Token 或其他校园业务数据。App 不将验证码图片或识别结果保存到本机文件、日志或诊断中；远程接口仅得将该数据用于本次验证码识别。识别失败、结果不可靠、出现设备验证或校方页面变化时，App 会提示原因并允许稍后重试，不会自动弹出第二个登录页要求您手动填验证码；在校方要求额外验证且无法自动完成时，相关校园服务可能暂时不可用。
            4. 密码不进入日志、诊断、剪贴板、iCloud 备份或开发者服务器。校园账号、Token 和 Cookie 的业务存储仅在本机，不发送给验证码识别、统计或广告服务；仅当您按第9条主动勾选并预览网络详情后，这些信息才可能随反馈提交。
            5. 登录、教务、校园卡、失物招领等请求会直接发送到安徽大学对应业务系统。您主动查询教务考勤时，记录和临时考勤 Token 仅在当前页面内存中处理，不请求抓拍照片。必吃榜从 inchangejiang.cn 读取公开聚合榜单，只发送周期、校区和食堂筛选。我的用餐记录仅在本机分析。您另行预览并确认贡献时，才向该服务发送近30天正餐的终端号、消费时间、金额、食堂和楼层；补充窗口名称仅发送终端号、位置、建议名称和样本笔数。不发送学号、订单号、卡号或校园凭据，不自动上传。网络连接会向服务暴露 IP 地址，时间和地点可能反映活动规律；已贡献的去标识记录无法按个人身份撤回。天气查询会按您的授权向天气服务发送必要的位置或城市信息。
            扫码仅在您主动打开并授权相机时，通过系统在本机识别；画面和二维码不保存、不上报。识别到支持的二维码后，将原文交给对应的美团或学习通 App；雨课堂需在微信中重新扫描。菜鸟身份码仅打开淘宝公开入口，不读取身份码或淘宝账号。您选择的背景照片仅在本机缩图、保存与显示，不上传照片或传感器数据。
            6. 您主动打开校园邮箱后，App 通过学校门户及学校使用的网易企业邮箱服务（entryhz.qiye.163.com、mail.stu.ahu.edu.cn）连接您的邮箱。邮箱会话单独保存在本机 ThisDeviceOnly Keychain；邮件、联系人和编辑内容仅在当前页面内存中处理。发送、保存草稿、移动邮件和上传附件只在您主动操作时提交到学校邮箱服务；下载的附件仅在本机临时保存，分享时由您选择接收方。开发者不接收邮件内容或邮箱凭据，退出校园账号时删除本机邮箱会话。
            7. 支付功能仅在您主动确认后通过学校 HTTPS 接口提交。校园卡六位密码只在当前操作的内存中短暂存在，完成后立即清除。
            8. 课表、缓存、偏好和小组件快照保存在本机或 App Group。您拒绝或在设置中撤回同意后，App 会删除账号密码和校园 Cookie，并切换为“安大通体验用户”。之前缓存或手动导入的课表会保留，直到您清除缓存或重新导入。主动复制的课表码含课程名、时间和地点，在本机剪贴板保留 5 分钟。粘贴到小组件后，退出登录或清除 App 缓存不会删除这份课表，请在「编辑小组件」中清空课表码或移除小组件。
            9. 您确认本版隐私政策后，App 使用 Sentry（sentry.io，德国接收节点）处理崩溃、系统卡顿及异常退出诊断、版本与设备信息、经过脱敏的运行记录、小组件和会话续期故障，以及抽样页面/请求性能。每天首次恢复前台发送随机安装标识和本机日期，用于按安装统计日活；该标识不含学号，卸载 App 后重建，不用于跨 App 跟踪。不会自动上传密码、Cookie、Token、课程、邮件或二维码，不启用截图和屏幕回放。诊断记录仅在进程内存保留最近10分钟、最多5MiB，退出或切换账号时清空。您主动提交问题反馈时，会发送问题描述及本次勾选的日志；网络详情默认关闭，可能包含学号、Cookie、Token及查询结果，提交前可预览，密码、支付及邮箱正文仍不采集。加密日志导出仅生成维护者可解密的文件，由您决定分享对象。Sentry可能缓存已授权事件用于离线重试；撤回同意后停止新采集并清理本机诊断缓存。
            10. 拒绝本政策仍可使用体验账户的课表和设置；其他需要真实校园身份的功能不可用。您可随时在设置中重新同意或撤回同意。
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
