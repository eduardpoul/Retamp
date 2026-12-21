import SwiftUI
import RetampCore

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255, opacity: alpha)
    }
}

/// Цвета из утверждённого макета: системные цвета тёмной темы, папки различаются и оттенком, и светлотой.
enum Palette {
    static let folders: [UInt32] = [0x63e6e2, 0x7d7aff, 0xda8fff, 0x64d2ff, 0xff6482, 0xffd60a]
    static let background = Color(hex: 0x111114)
    static let card = Color(hex: 0x28282e, alpha: 0.72)
    static let box = Color.white.opacity(0.06)
    static let hairline = Color.white.opacity(0.08)
    static let ok = Color(hex: 0x30d158)
    static let new = Color(hex: 0xff9f0a)
    static let info = Color(hex: 0x0a84ff)

    static func folder(_ index: Int) -> Color { Color(hex: folders[index % folders.count]) }
    static func folderHex(_ index: Int) -> UInt32 { folders[index % folders.count] }

    /// Тёмный градиент карточки, подкрашенный цветом папки.
    static func cardGradient(_ index: Int) -> LinearGradient {
        let c = folderHex(index)
        func mix(_ k: Double) -> Color {
            let r = Double((c >> 16) & 0xff) / 255 * k + 0.07 * (1 - k)
            let g = Double((c >> 8) & 0xff) / 255 * k + 0.07 * (1 - k)
            let b = Double(c & 0xff) / 255 * k + 0.08 * (1 - k)
            return Color(.sRGB, red: r, green: g, blue: b)
        }
        return LinearGradient(colors: [mix(0.32), mix(0.14)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Числа и единицы по-русски: «38,8 ГБ», «3 154», «10 минут».
enum Fmt {
    static let ru = Locale(identifier: "ru_RU")

    static func bytes(_ n: Int64) -> String {
        let (v, u) = split(n)
        return "\(v) \(u)"
    }

    /// Число и единица отдельно — для крупных цифр.
    static func split(_ n: Int64) -> (String, String) {
        let a = Double(abs(n))
        let sign = n < 0 ? "−" : ""
        let units: [(Double, String)] = [(1e12, "ТБ"), (1e9, "ГБ"), (1e6, "МБ"), (1e3, "КБ")]
        for (k, u) in units where a >= k {
            let v = a / k
            return (sign + decimal(v, digits: v < 10 ? 1 : (v < 100 ? 1 : 0)), u)
        }
        return (sign + "\(Int(a))", "Б")
    }

    private static let dec: [NumberFormatter] = (0...2).map { d in
        let f = NumberFormatter()
        f.locale = ru
        f.minimumFractionDigits = d
        f.maximumFractionDigits = d
        f.numberStyle = .decimal
        return f
    }

    static func decimal(_ v: Double, digits: Int) -> String {
        dec[min(max(digits, 0), 2)].string(from: NSNumber(value: v)) ?? "\(v)"
    }

    static func count(_ n: Int) -> String { dec[0].string(from: NSNumber(value: n)) ?? "\(n)" }

    static func thousands(_ n: Int) -> String {
        n >= 10_000 ? "\(count(n / 1000)) тыс." : count(n)
    }

    static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let m10 = n % 10, m100 = n % 100
        if m10 == 1 && m100 != 11 { return one }
        if (2...4).contains(m10) && !(12...14).contains(m100) { return few }
        return many
    }

    /// «1 файл», «3 файла», «138 тыс. файлов» (после «тыс.» — всегда «файлов»).
    static func files(_ n: Int) -> String { n >= 10_000 ? "\(thousands(n)) файлов" : "\(count(n)) \(plural(n, "файл", "файла", "файлов"))" }

    static let settleChoices: [Double] = [60, 300, 600, 1800, 3600, 6 * 3600, 86400]
    static let rescanChoices: [Double] = [86400, 7 * 86400, 30 * 86400, 0]

    static func duration(_ s: Double) -> String {
        switch s {
        case ..<120: "1 минуту"
        case ..<3600: "\(Int(s / 60)) \(plural(Int(s / 60), "минуту", "минуты", "минут"))"
        case ..<86400: "\(Int(s / 3600)) \(plural(Int(s / 3600), "час", "часа", "часов"))"
        default: "\(Int(s / 86400)) \(plural(Int(s / 86400), "день", "дня", "дней"))"
        }
    }

    static func settle(_ s: Double) -> String {
        switch s {
        case ..<120: "1 минута"
        case ..<3600: "\(Int(s / 60)) \(plural(Int(s / 60), "минута", "минуты", "минут"))"
        case ..<86400: "\(Int(s / 3600)) \(plural(Int(s / 3600), "час", "часа", "часов"))"
        default: "1 день"
        }
    }

    static func rescan(_ s: Double) -> String {
        switch s {
        case 0: "Вручную"
        case ..<(2 * 86400): "Каждый день"
        case ..<(14 * 86400): "Раз в неделю"
        default: "Раз в месяц"
        }
    }

    private static let weekday: DateFormatter = { let f = DateFormatter(); f.locale = ru; return f }()

    static func weekdayTime(_ d: Date) -> String {
        let f = weekday
        let cal = Calendar.current
        if cal.isDateInToday(d) { f.dateFormat = "'сегодня', HH:mm" } else if cal.isDateInTomorrow(d) { f.dateFormat = "'завтра', HH:mm" } else { f.dateFormat = "EEEE, HH:mm" }
        return f.string(from: d)
    }
}

/// Тёмный фон с мягким цветным свечением сверху, как в окне Apple TV.
struct AmbientBackground: View {
    var tint: Color = Color(hex: 0x40c8be)
    var second: Color = Color(hex: 0x0a84ff)

    var body: some View {
        ZStack {
            Palette.background
            RadialGradient(colors: [tint.opacity(0.26), .clear], center: UnitPoint(x: 0.72, y: -0.05), startRadius: 0, endRadius: 620)
            RadialGradient(colors: [second.opacity(0.16), .clear], center: UnitPoint(x: 0.35, y: 0), startRadius: 0, endRadius: 520)
        }
        .ignoresSafeArea()
    }
}

/// Подложка содержимого: обычный материал с тонкой рамкой (стекло — только у панелей и кнопок поверх).
struct BoxStyle: ViewModifier {
    var radius: CGFloat = 14
    var fill: Color = Palette.box

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
    }
}

extension View {
    func box(radius: CGFloat = 14, fill: Color = Palette.box) -> some View { modifier(BoxStyle(radius: radius, fill: fill)) }
}

/// Строка формы: подпись с пояснением слева, элемент управления справа.
struct FormRow<Trailing: View>: View {
    let title: String
    var note: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(minHeight: 44)
    }
}

/// Карточка с подъёмом и тенью при наведении и фокусе, как на Apple TV.
struct LiftButtonStyle: ButtonStyle {
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 1.02 : (hover ? 1.05 : 1))
            .offset(y: hover ? -3 : 0)
            .shadow(color: .black.opacity(hover ? 0.55 : 0.3), radius: hover ? 18 : 9, y: hover ? 14 : 6)
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: hover)
            .onHover { hover = $0 }
    }
}
