import SwiftUI

struct ThirdPartyLicensesView: View {
    @Environment(\.dismiss) private var dismiss
    private var notices: String {
        guard let url = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "txt"), let text = try? String(contentsOf: url, encoding: .utf8) else { return "Лицензии не найдены в сборке" }
        return text
    }
    var body: some View {
        NavigationView {
            ScrollView { Text(notices).font(.footnote).textSelection(.enabled).padding() }
                .navigationTitle("Лицензии компонентов")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
        }
    }
}
