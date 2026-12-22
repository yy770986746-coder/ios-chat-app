import SwiftUI

enum Brand {
    static let bg = Color(red: 0.04, green: 0.06, blue: 0.10)
    static let bg2 = Color(red: 0.07, green: 0.10, blue: 0.17)
    static let surface = Color(red: 0.09, green: 0.12, blue: 0.19)
    static let surface2 = Color(red: 0.13, green: 0.17, blue: 0.26)
    static let accent = Color(red: 0.25, green: 0.52, blue: 0.98)
    static let accent2 = Color(red: 0.50, green: 0.34, blue: 0.96)
    static let textSecondary = Color(red: 0.62, green: 0.69, blue: 0.80)
    static let stroke = Color.white.opacity(0.07)
    static let online = Color(red: 0.25, green: 0.86, blue: 0.55)
}

struct AvatarView: View {
    let name: String
    var size: CGFloat = 48
    var avatar: String? = nil
    var online: Bool? = nil

    private var initial: String {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return "?" }
        return String(t.prefix(1)).uppercased()
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                if let url = APIClient.shared.fileURLForAvatar(avatar) {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            fallback
                        }
                    }
                } else {
                    fallback
                }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(Circle().stroke(Color.white.opacity(0.12), lineWidth: 1))

            if let online {
                Circle()
                    .fill(online ? Brand.online : Color.gray.opacity(0.55))
                    .frame(width: size * 0.26, height: size * 0.26)
                    .overlay(Circle().stroke(Brand.bg, lineWidth: 2))
                    .offset(x: 1, y: 1)
            }
        }
    }

    private var fallback: some View {
        ZStack {
            LinearGradient(colors: [Brand.accent, Brand.accent2], startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(initial)
                .font(.system(size: size * 0.4, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
    }
}

func formatChatTime(_ ms: Int) -> String {
    guard ms > 0 else { return "" }
    let d = Date(timeIntervalSince1970: Double(ms) / 1000)
    let cal = Calendar.current
    if cal.isDateInToday(d) {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d)
    }
    if cal.isDateInYesterday(d) { return "昨天" }
    let f = DateFormatter()
    f.dateFormat = cal.isDate(d, equalTo: Date(), toGranularity: .year) ? "M/d" : "yyyy/M/d"
    return f.string(from: d)
}

struct SoftCardModifier: ViewModifier {
    var radius: CGFloat = 18
    func body(content: Content) -> some View {
        content
            .background(Brand.surface)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Brand.stroke, lineWidth: 1))
    }
}

extension View {
    func softCard(radius: CGFloat = 18) -> some View { modifier(SoftCardModifier(radius: radius)) }
}
