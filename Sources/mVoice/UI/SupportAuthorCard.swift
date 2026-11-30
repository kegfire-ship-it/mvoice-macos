import AppKit
import SwiftUI

/// Where «Поддержать автора» sends people. The product page on maxkegfire.com uses
/// the same link, so change it in both places together.
enum MVSupportLink {
    /// PayPal payment to Max's account with an open amount: the person types any sum.
    /// The money moves on PayPal's site; mVoice only opens the page in the browser.
    /// (PayPal's /donate page refuses personal accounts, so this is the classic payment link.)
    static let paypal: URL = {
        // The account address is joined at run time so the public source does not carry it
        // whole (address harvesters grep repositories). The URL is the same as before.
        let account = ["kegfire", "gmail.com"].joined(separator: "@")
        var components = URLComponents(string: "https://www.paypal.com/cgi-bin/webscr")!
        components.queryItems = [
            URLQueryItem(name: "cmd", value: "_xclick"),
            URLQueryItem(name: "business", value: account),
            URLQueryItem(name: "item_name", value: "Support mVoice"),
            URLQueryItem(name: "currency_code", value: "USD"),
        ]
        // URLComponents leaves "@" as is in a query; PayPal expects it encoded.
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "@", with: "%40")
        return components.url!
    }()
}

/// Max's photo from maxkegfire.com, a cut-out on a soft violet circle.
struct AuthorPhoto: View {
    var size: CGFloat = 48
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Image("AuthorPhoto")
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fill)
            .frame(width: self.size, height: self.size)
            .background(Color(nsColor: .mvViolet).opacity(self.colorScheme == .dark ? 0.28 : 0.12))
            .clipShape(Circle())
            .accessibilityHidden(true)
    }
}

/// Last card of «Основные»: a quiet way to thank the author with money via PayPal.
struct SupportAuthorCard: View {
    let secondaryText: Color
    @Environment(\.theme) private var theme

    var body: some View {
        ThemedCard(style: .standard) {
            HStack(alignment: .top, spacing: 14) {
                AuthorPhoto(size: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Поддержать автора")
                        .font(.mvSystem(.headline))
                        .foregroundStyle(.primary)
                    Text("Привет, я Макс. Делаю mVoice сам и отдаю бесплатно. Если он экономит вам время, можно сказать спасибо через PayPal. Сумму выбираете вы.")
                        .font(self.theme.typography.bodySmall)
                        .foregroundStyle(self.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        NSWorkspace.shared.open(MVSupportLink.paypal)
                    } label: {
                        Label("Поддержать через PayPal", systemImage: "heart")
                    }
                    .mvOutlinedButton()
                    .controlSize(.small)
                    .focusEffectDisabled()
                    .help("Откроется PayPal в браузере")
                    .padding(.top, 8)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
        }
    }
}
