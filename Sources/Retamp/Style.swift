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

/// Числа и единицы на языке программы: «38.8 GB», «3,154», «10 minutes» или «38,8 ГБ», «3 154», «10 минут».
enum Fmt {
    static func bytes(_ n: Int64) -> String {
        let (v, u) = split(n)
        return "\(v) \(u)"
    }

    /// Число и единица отдельно — для крупных цифр.
    static func split(_ n: Int64) -> (String, String) {
        let a = Double(abs(n))
        let sign = n < 0 ? "−" : ""
        let units: [(Double, String)] = [(1e12, tr("TB", "ТБ")), (1e9, tr("GB", "ГБ")), (1e6, tr("MB", "МБ")), (1e3, tr("KB", "КБ"))]
        for (k, u) in units where a >= k {
            let v = a / k
            return (sign + decimal(v, digits: v < 10 ? 1 : (v < 100 ? 1 : 0)), u)
        }
        return (sign + "\(Int(a))", tr("B", "Б"))
    }

    /// По одному набору на язык: создавать NumberFormatter на каждое число дорого.
    private static let dec: [Language: [NumberFormatter]] = Dictionary(uniqueKeysWithValues: Language.allCases.map { l in
        (l, (0...2).map { d in
            let f = NumberFormatter()
            f.locale = l.locale
            f.minimumFractionDigits = d
            f.maximumFractionDigits = d
            f.numberStyle = .decimal
            return f
        })
    })

    static func decimal(_ v: Double, digits: Int) -> String {
        dec[L10n.language]![min(max(digits, 0), 2)].string(from: NSNumber(value: v)) ?? "\(v)"
    }

    static func count(_ n: Int) -> String { decimal(Double(n), digits: 0) }

    static func thousands(_ n: Int) -> String {
        n >= 10_000 ? tr("\(count(n / 1000))K", "\(count(n / 1000)) тыс.") : count(n)
    }

    /// Русская форма слова при числе.
    static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let m10 = n % 10, m100 = n % 100
        if m10 == 1 && m100 != 11 { return one }
        if (2...4).contains(m10) && !(12...14).contains(m100) { return few }
        return many
    }

    /// Число со словом на действующем языке: «3 files», «3 файла».
    private static func some(_ n: Int, _ en: String, _ one: String, _ few: String, _ many: String) -> String {
        tr("\(count(n)) \(en)\(n == 1 ? "" : "s")", "\(count(n)) \(plural(n, one, few, many))")
    }

    /// «1 файл», «3 файла», «138 тыс. файлов» (после «тыс.» — всегда «файлов»).
    static func files(_ n: Int) -> String {
        n >= 10_000 ? tr("\(thousands(n)) files", "\(thousands(n)) файлов") : some(n, "file", "файл", "файла", "файлов")
    }

    static func folders(_ n: Int) -> String { some(n, "folder", "папка", "папки", "папок") }

    static let settleChoices: [Double] = [60, 300, 600, 1800, 3600, 6 * 3600, 86400]
    static let rescanChoices: [Double] = [86400, 7 * 86400, 30 * 86400, 0]

    /// После «через»: «1 минуту», «10 минут».
    static func duration(_ s: Double) -> String {
        switch s {
        case ..<3600: some(max(Int(s / 60), 1), "minute", "минуту", "минуты", "минут")
        case ..<86400: some(Int(s / 3600), "hour", "час", "часа", "часов")
        default: some(Int(s / 86400), "day", "день", "дня", "дней")
        }
    }

    static func settle(_ s: Double) -> String {
        s < 3600 ? some(max(Int(s / 60), 1), "minute", "минута", "минуты", "минут") : duration(s)
    }

    static func rescan(_ s: Double) -> String {
        switch s {
        case 0: tr("By Hand", "Вручную")
        case ..<(2 * 86400): tr("Every Day", "Каждый день")
        case ..<(14 * 86400): tr("Once a Week", "Раз в неделю")
        default: tr("Once a Month", "Раз в месяц")
        }
    }

    static func weekdayTime(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = L10n.language.locale
        let cal = Calendar.current
        f.dateFormat = cal.isDateInToday(d) ? tr("'today', HH:mm", "'сегодня', HH:mm")
            : cal.isDateInTomorrow(d) ? tr("'tomorrow', HH:mm", "'завтра', HH:mm") : "EEEE, HH:mm"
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
