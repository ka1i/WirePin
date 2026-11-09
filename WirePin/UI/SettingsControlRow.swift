import SwiftUI

struct SettingsControlRow<Control: View, Status: View>: View {
    let title: String
    let detail: String
    @ViewBuilder var status: () -> Status
    @ViewBuilder var control: () -> Control

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(title).fixedSize()
                    status()
                }
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .contain)
            Spacer(minLength: 16)
            control().controlSize(.large).buttonBorderShape(.roundedRectangle(radius: 6))
                .fixedSize(horizontal: true, vertical: false)
        }
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
    }
}

extension SettingsControlRow where Status == EmptyView {
    init(title: String, detail: String, @ViewBuilder control: @escaping () -> Control) {
        self.init(title: title, detail: detail, status: { EmptyView() }, control: control)
    }
}
