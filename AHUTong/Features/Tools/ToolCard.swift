import SwiftUI

struct ToolCard<Icon: View>: View {
    let title: String
    @ViewBuilder let icon: Icon

    var body: some View {
        HStack(spacing: 10) {
            icon
                .font(.system(size: 22))
                .frame(width: 28)
            Text(title)
                .font(.body.weight(.medium))
                .foregroundStyle(Color.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .componentSurface(18, fill: Color(uiColor: .secondarySystemGroupedBackground), border: true)
        .contentShape(.rect(cornerRadius: 18))
    }
}
