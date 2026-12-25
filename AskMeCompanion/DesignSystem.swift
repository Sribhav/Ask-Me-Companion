import SwiftUI

enum CompanionDesign {
    static let residentBrand = Color(red: 0.68, green: 0.28, blue: 0.04)
    static let residentBrandSoft = Color(red: 0.98, green: 0.91, blue: 0.80)
    static let residentSurface = Color.white.opacity(0.88)

    static let startBackground = Color(red: 0.984, green: 0.969, blue: 0.941)
    static let startAccent = Color(red: 0.62, green: 0.30, blue: 0.06)
    static let startText = Color(red: 0.23, green: 0.18, blue: 0.16)

    static let listeningBackground = Color(red: 0.953, green: 0.941, blue: 0.98)
    static let listeningAccent = Color(red: 0.40, green: 0.32, blue: 0.58)
    static let listeningText = Color(red: 0.18, green: 0.15, blue: 0.25)

    static let answerBackground = Color(red: 0.933, green: 0.957, blue: 0.933)
    static let answerAccent = Color(red: 0.24, green: 0.42, blue: 0.28)
    static let answerText = Color(red: 0.14, green: 0.19, blue: 0.15)

    static let todayBackground = Color(red: 0.969, green: 0.949, blue: 0.91)
    static let todayAccent = Color(red: 0.60, green: 0.30, blue: 0.12)
    static let todayText = Color(red: 0.20, green: 0.16, blue: 0.12)

    static let supportBackground = Color(red: 0.933, green: 0.957, blue: 0.976)
    static let supportAccent = Color(red: 0.24, green: 0.40, blue: 0.56)
    static let supportText = Color(red: 0.12, green: 0.18, blue: 0.24)
    static let warningAccent = Color(red: 0.62, green: 0.24, blue: 0.02)

    static let caregiverAccent = Color(red: 0.25, green: 0.31, blue: 0.55)
    static let cornerRadius: CGFloat = 24
    static let contentWidth: CGFloat = 720
}

struct CompanionCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.82), in: RoundedRectangle(cornerRadius: CompanionDesign.cornerRadius))
    }
}

struct ResidentCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                CompanionDesign.residentSurface,
                in: RoundedRectangle(cornerRadius: CompanionDesign.cornerRadius)
            )
            .overlay {
                RoundedRectangle(cornerRadius: CompanionDesign.cornerRadius)
                    .stroke(CompanionDesign.residentBrand.opacity(0.12), lineWidth: 1)
            }
    }
}

struct PrimaryActionStyle: ButtonStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 54)
            .padding(.horizontal)
            .foregroundStyle(.white)
            .background(color.opacity(configuration.isPressed ? 0.75 : 1), in: RoundedRectangle(cornerRadius: 16))
    }
}
