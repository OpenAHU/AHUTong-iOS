import SwiftUI

enum ParcelIdentity {
    case taobao, pinduoduo

    var title: String { self == .taobao ? "淘身份码" : "多身份码" }
    var page: URL {
        switch self {
        case .taobao: URL(string: "https://pages-fast.m.taobao.com/wow/z/uniapp/1011717/last-mile-fe/end-collect-platform/identity-code")!
        case .pinduoduo: URL(string: "https://mdkd.pinduoduo.com/weixin/package")!
        }
    }

    var appURL: URL {
        var url = URLComponents(string: self == .taobao ? "tbopen://m.taobao.com/tbopen/index.html" : "pddopen://com.xunmeng.pinduoduo/")!
        var items: [URLQueryItem] = []
        if self == .taobao {
            items = [.init(name: "action", value: "ali.open.nav"), .init(name: "module", value: "h5"), .init(name: "bootImage", value: "0")]
        }
        items.append(.init(name: "h5Url", value: page.absoluteString))
        url.queryItems = items
        return url.url!
    }
}

struct IdentityCodeView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var attempted = false
    @State private var failed = false
    var provider = ParcelIdentity.taobao

    var body: some View {
        Group {
            if failed {
                ContentUnavailableView {
                    Label("无法打开\(provider.title)", systemImage: "qrcode")
                } description: {
                    Text(provider == .taobao ? "请在淘宝中打开菜鸟驿站身份码。" : "请确认已安装拼多多，并在包裹页查看身份码。")
                } actions: { Button("重试") { Task { await open() } }.componentButton(prominent: true) }
            } else { ProgressView("正在打开\(provider.title)...") }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            guard !attempted else { return }
            attempted = true
            await open()
        }
    }

    private func open() async {
        failed = false
        if await UIApplication.shared.open(provider.appURL) { dismiss(); return }
        if provider == .taobao, await UIApplication.shared.open(provider.page) { dismiss(); return }
        failed = true
    }
}
