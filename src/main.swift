import SwiftUI
import AppKit
import Combine
import ServiceManagement

// MARK: - Data

struct Usage: Codable {
    var used: Double
    var limit: Double
    var fetchedAt: Date
}

let cacheURL: URL = {
    let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ClaudeBudgetBar")
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d.appendingPathComponent("last.json")
}()

func readToken() -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    p.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = Pipe()
    do { try p.run() } catch { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0,
          let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let c = o["claudeAiOauth"] as? [String: Any],
          let t = c["accessToken"] as? String else { return nil }
    return t
}

func fetchUsage() async throws -> Usage {
    guard let token = readToken() else { throw NSError(domain: "budget", code: 1, userInfo: [NSLocalizedDescriptionKey: "Not signed in to Claude Code"]) }
    var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
    req.timeoutInterval = 15
    let (data, resp) = try await URLSession.shared.data(for: req)
    guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
        throw NSError(domain: "budget", code: 2, userInfo: [NSLocalizedDescriptionKey: "Usage request failed"])
    }
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let spend = o["spend"] as? [String: Any],
          let used = spend["used"] as? [String: Any], let limit = spend["limit"] as? [String: Any],
          let um = used["amount_minor"] as? Double, let lm = limit["amount_minor"] as? Double else {
        throw NSError(domain: "budget", code: 3, userInfo: [NSLocalizedDescriptionKey: "No spend limit on this account"])
    }
    let exp = pow(10.0, Double(used["exponent"] as? Int ?? 2))
    return Usage(used: um / exp, limit: lm / exp, fetchedAt: Date())
}

// MARK: - Budget maths

struct Config {
    var monthlyAuto = true
    var monthlyCustom = 400.0
    var mode = 0          // 0 even split over the month, 1 custom number of days, 2 fixed daily amount
    var customDays = 20
    var fixedDaily = 25.0
    var everyDay = false
}

enum Level {
    case good, low, over
    var color: Color {
        switch self {
        case .good: return Color(red: 0.19, green: 0.64, blue: 0.42)
        case .low: return Color(red: 0.96, green: 0.65, blue: 0.14)
        case .over: return Color(red: 0.90, green: 0.28, blue: 0.30)
        }
    }
    var nsColor: NSColor { NSColor(color) }
}

struct Avail {
    var budget: Double, daily: Double, earned: Double, spent: Double, available: Double, banked: Double
    var todayShare: Double, carried: Double
    var todayNote: String?
    var done: Int, total: Int
    var warn: String?
    var level: Level
    var reset: Date
}

func workdays(_ a: Date, _ b: Date) -> Int {
    let cal = Calendar.current
    var n = 0, d = cal.startOfDay(for: a)
    let e = cal.startOfDay(for: b)
    while d <= e {
        let wd = cal.component(.weekday, from: d)
        if wd != 1 && wd != 7 { n += 1 }
        d = cal.date(byAdding: .day, value: 1, to: d)!
    }
    return n
}

func countDays(_ a: Date, _ b: Date, everyDay: Bool) -> Int {
    if !everyDay { return workdays(a, b) }
    let cal = Calendar.current
    return max(0, (cal.dateComponents([.day], from: cal.startOfDay(for: a), to: cal.startOfDay(for: b)).day ?? -1) + 1)
}

var clockOverride: Date? = nil
func clockNow() -> Date { clockOverride ?? Date() }

func compute(used: Double, apiLimit: Double, cfg: Config, now: Date = clockNow()) -> Avail {
    let cal = Calendar.current
    let start = cal.date(from: cal.dateComponents([.year, .month], from: now))!
    let reset = cal.date(byAdding: .month, value: 1, to: start)!
    let last = cal.date(byAdding: .day, value: -1, to: reset)!
    let total = max(1, countDays(start, last, everyDay: cfg.everyDay))
    let done = countDays(start, min(now, last), everyDay: cfg.everyDay)
    let budget = max(1, cfg.monthlyAuto ? apiLimit : cfg.monthlyCustom)
    var daily: Double
    var warn: String? = nil
    func earnedFor(_ d: Int) -> Double {
        switch cfg.mode {
        case 1: return budget / Double(max(1, cfg.customDays)) * Double(min(d, max(1, cfg.customDays)))
        case 2: return min(budget, max(0.01, cfg.fixedDaily) * Double(d))
        default: return budget / Double(total) * Double(d)
        }
    }
    switch cfg.mode {
    case 1: daily = budget / Double(max(1, cfg.customDays))
    case 2:
        daily = max(0.01, cfg.fixedDaily)
        if daily * Double(total) > budget { warn = "Allows \(money(daily * Double(total))), over your \(money(budget)) budget" }
    default: daily = budget / Double(total)
    }
    let earned = earnedFor(done)
    let wd = cal.component(.weekday, from: now)
    let earnsToday = cfg.everyDay || (wd != 1 && wd != 7)
    let todayShare = (earnsToday && done > 0) ? earned - earnedFor(done - 1) : 0
    let todayNote: String? = todayShare > 0 ? nil : (earnsToday ? "fully earned" : "weekend")
    let available = earned - used
    let level: Level = available < 0 ? .over : (available < daily ? .low : .good)
    return Avail(budget: budget, daily: daily, earned: earned, spent: used, available: available,
                 banked: available / daily, todayShare: todayShare, carried: available - todayShare, todayNote: todayNote, done: done, total: total, warn: warn, level: level, reset: reset)
}

func baseLabel(_ a: Avail, _ c: Config) -> String {
    switch c.mode {
    case 1: return "Custom · \(min(a.done, max(1, c.customDays))) of \(max(1, c.customDays)) days · \(money(a.daily, cents: true))/day"
    case 2: return "Fixed \(money(a.daily, cents: true))/day · \(a.done) \(c.everyDay ? "days" : "working days") done"
    default: return "\(c.everyDay ? "Every day" : "By weekday") · \(a.done) of \(a.total) days · \(money(a.daily, cents: true))/day"
    }
}

func money(_ v: Double, cents: Bool = false) -> String {
    let f = NumberFormatter()
    f.numberStyle = .currency; f.currencyCode = "USD"; f.locale = Locale(identifier: "en_US")
    f.maximumFractionDigits = cents ? 2 : 0; f.minimumFractionDigits = cents ? 2 : 0
    return f.string(from: NSNumber(value: v)) ?? "$\(Int(v))"
}

func ago(_ d: Date) -> String {
    let m = Int(Date().timeIntervalSince(d) / 60)
    return m < 1 ? "just now" : (m < 60 ? "\(m)m ago" : "\(m / 60)h ago")
}

// MARK: - Settings + model

final class Settings: ObservableObject {
    private let persist: Bool
    private let d = UserDefaults.standard
    @Published var monthlyAuto: Bool { didSet { save("monthlyAuto", monthlyAuto) } }
    @Published var monthlyCustom: Double { didSet { save("monthlyCustom", monthlyCustom) } }
    @Published var mode: Int { didSet { save("mode", mode) } }
    @Published var customDays: Int { didSet { save("customDays", customDays) } }
    @Published var fixedDaily: Double { didSet { save("fixedDaily", fixedDaily) } }
    @Published var everyDay: Bool { didSet { save("everyDay", everyDay) } }

    init(persist: Bool = true, config: Config? = nil) {
        self.persist = persist
        if let c = config {
            monthlyAuto = c.monthlyAuto; monthlyCustom = c.monthlyCustom; mode = c.mode; customDays = c.customDays; fixedDaily = c.fixedDaily; everyDay = c.everyDay
        } else {
            monthlyAuto = d.object(forKey: "monthlyAuto") as? Bool ?? true
            monthlyCustom = d.object(forKey: "monthlyCustom") as? Double ?? 400
            mode = d.object(forKey: "mode") as? Int ?? 0
            customDays = d.object(forKey: "customDays") as? Int ?? 20
            fixedDaily = d.object(forKey: "fixedDaily") as? Double ?? 25
            everyDay = d.object(forKey: "everyDay") as? Bool ?? false
        }
    }
    private func save(_ k: String, _ v: Any) { if persist { d.set(v, forKey: k) } }
    var config: Config { Config(monthlyAuto: monthlyAuto, monthlyCustom: monthlyCustom, mode: mode, customDays: customDays, fixedDaily: fixedDaily, everyDay: everyDay) }
}

final class Model: ObservableObject {
    @Published var usage: Usage?
    @Published var error: String?
    @Published var loading = false

    init() {
        if let d = try? Data(contentsOf: cacheURL) {
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
            usage = try? dec.decode(Usage.self, from: d)
        }
    }

    @MainActor func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let u = try await fetchUsage()
            usage = u; error = nil
            let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
            if let d = try? enc.encode(u) { try? d.write(to: cacheURL) }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Menu bar indicator

func dotColor(fraction: Double, over: Bool) -> NSColor {
    let red = NSColor(red: 0.90, green: 0.28, blue: 0.30, alpha: 1)
    let amber = NSColor(red: 0.96, green: 0.65, blue: 0.14, alpha: 1)
    let green = NSColor(red: 0.19, green: 0.64, blue: 0.42, alpha: 1)
    if over || fraction <= 0 { return red }
    if fraction >= 0.5 { return green }
    if fraction >= 0.2 { return amber.blended(withFraction: CGFloat((fraction - 0.2) / 0.3), of: green) ?? amber }
    return red.blended(withFraction: CGFloat(fraction / 0.2), of: amber) ?? red
}

func dotImage(fraction: Double, over: Bool) -> NSImage {
    let size = NSSize(width: 12, height: 12)
    return NSImage(size: size, flipped: false) { rect in
        let r = rect.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(ovalIn: r)
        let base = dotColor(fraction: fraction, over: over)
        NSGradient(starting: base.blended(withFraction: 0.4, of: .white) ?? base, ending: base.blended(withFraction: 0.2, of: .black) ?? base)?
            .draw(in: path, angle: -50)
        NSColor.labelColor.withAlphaComponent(0.35).setStroke()
        path.lineWidth = 0.75
        path.stroke()
        if over {
            let t = NSAttributedString(string: "!", attributes: [.font: NSFont.systemFont(ofSize: 8, weight: .heavy), .foregroundColor: NSColor.white])
            let ts = t.size()
            t.draw(at: NSPoint(x: rect.midX - ts.width / 2, y: rect.midY - ts.height / 2))
        }
        return true
    }
}

func menuTitle(_ a: Avail) -> NSAttributedString {
    let font = NSFont.menuBarFont(ofSize: 0)
    let text = a.available >= 0 ? "\(money(a.available)) left" : "\(money(-a.available)) over"
    let att = NSTextAttachment()
    att.image = dotImage(fraction: a.earned > 0 ? a.available / a.earned : 0, over: a.available < 0)
    att.bounds = CGRect(x: 0, y: -2, width: 12, height: 12)
    let t = NSMutableAttributedString(attachment: att)
    t.append(NSAttributedString(string: " \(text)", attributes: [.font: font]))
    return t
}

// MARK: - Views

func loginEnabled() -> Bool { SMAppService.mainApp.status == .enabled }

@discardableResult
func setLogin(_ on: Bool) -> Bool {
    do {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    } catch {
        return false
    }
    return loginEnabled() == on
}

let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"

final class UIFlags: ObservableObject {
    @Published var login = loginEnabled()
    @Published var loginFailed = false
    @Published var page = 0
    @Published var showInfo = false
    @Published var infoMode = false
}

struct InfoView: View {
    var av: Avail?
    var cfg: Config
    var body: some View {
        let budget = av.map { money($0.budget) } ?? "Your monthly budget"
        let share = av.map { "about \(money($0.daily, cents: true)) a day" } ?? "equal daily shares"
        VStack(alignment: .leading, spacing: 8) {
            Text("How this works").font(.system(size: 13, weight: .semibold))
            Text("\(budget) is split into equal \(cfg.everyDay ? "daily" : "working-day") shares, \(share).")
            Text("Each \(cfg.everyDay ? "day" : "working day") adds one share to your allowance. What you've spent comes straight from Claude.")
            Text("**Available today = today's budget + what's left from earlier days.**")
            Text("Unused days roll forward. Overspent days take from later ones. \(cfg.everyDay ? "Every calendar day earns a share." : "Weekends earn nothing.")")
            Divider()
            Text("Example: $200 budget, 20 \(cfg.everyDay ? "days" : "working days")").font(.system(size: 12, weight: .semibold))
            Text("That's **$10 a day**.")
            Text("• After 5 days you've earned $50 and spent $30: **$20 available** ($10 today + $10 left over).")
            Text("• Day 6, spend nothing: **$30 available** ($10 today + $20 left over).")
            Text("• Day 6, spend $45 instead: $75 spent against $60 earned, so you're **$15 over**. Ease off for about 1.5 \(cfg.everyDay ? "days" : "working days").")
        }
        .font(.system(size: 12)).foregroundColor(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 252, alignment: .leading)
        .padding(14)
    }
}

struct ModeInfo: View {
    var mode: Int
    var everyDay: Bool
    var body: some View {
        let unit = everyDay ? "day" : "working day"
        let t = mode == 1 ? "Custom days: budget ÷ N. Allowance stops accruing after day N."
            : mode == 2 ? "Fixed daily budget: the amount you enter is earned each \(unit), whatever the monthly budget is."
            : "Even split: budget ÷ the number of \(everyDay ? "days" : "weekdays") this month."
        Text(t).font(.system(size: 12)).foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true).frame(width: 220, alignment: .leading).padding(12)
    }
}

struct Card: View {
    @ObservedObject var model: Model
    @ObservedObject var settings: Settings
    var startOnSettings = false
    var onQuit: () -> Void = {}
    @StateObject private var ui = UIFlags()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if ui.page == 0 { mainPage } else { SettingsPage(settings: settings, ui: ui, apiLimit: model.usage?.limit ?? 500, back: { ui.page = 0 }) }
        }
        .padding(18)
        .frame(width: 300)
        .onAppear { if startOnSettings { ui.page = 1 } }
    }

    var mainPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Claude spend").font(.system(size: 12, weight: .medium)).foregroundColor(.secondary)
                Spacer()
                if let u = model.usage {
                    Text(model.error == nil ? "Updated \(ago(u.fetchedAt))" : "Stale · \(ago(u.fetchedAt))")
                        .font(.system(size: 11)).foregroundColor(model.error == nil ? .secondary : .orange)
                }
            }
            if let u = model.usage {
                content(compute(used: u.used, apiLimit: u.limit, cfg: settings.config))
            } else {
                Text(model.error ?? "Loading…").font(.system(size: 13)).foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            }
            Divider()
            HStack {
                Button(action: { Task { await model.refresh() } }) {
                    Label(model.loading ? "Refreshing…" : "Refresh", systemImage: "arrow.clockwise")
                }.buttonStyle(.plain)
                Spacer()
                Button(action: { ui.page = 1 }) { Image(systemName: "gearshape") }.buttonStyle(.plain)
                Spacer().frame(width: 14)
                Button("Quit", action: onQuit).buttonStyle(.plain)
            }.foregroundColor(.secondary).font(.system(size: 12))
        }
    }

    @ViewBuilder func content(_ a: Avail) -> some View {
        let scale = max(a.budget, a.earned, a.spent, 1)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                Text("Available today").font(.system(size: 12, weight: .medium)).foregroundColor(.secondary)
                Button(action: { ui.showInfo.toggle() }) { Image(systemName: "info.circle").font(.system(size: 12)) }
                    .buttonStyle(.plain).foregroundColor(.secondary)
                    .popover(isPresented: $ui.showInfo, arrowEdge: .bottom) { InfoView(av: a, cfg: settings.config) }
                Spacer()
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(money(abs(a.available))).font(.system(size: 38, weight: .semibold, design: .rounded)).foregroundColor(a.level == .over ? a.level.color : .primary)
                Text(a.available >= 0 ? "to spend" : "over budget").font(.system(size: 14)).foregroundColor(.secondary)
            }
            VStack(spacing: 7) {
                row(a.todayNote.map { "Today's budget (\($0))" } ?? "Today's budget", signed(a.todayShare))
                row(a.carried >= 0 ? "Left from earlier days" : "Overspent earlier", signed(a.carried))
                Divider()
                row("Available today", (a.available < 0 ? "−" : "") + money(abs(a.available), cents: true), bold: true)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
            GeometryReader { g in
                let w = g.size.width
                let spentW = w * min(1, a.spent / scale)
                let earnedW = w * min(1, a.earned / scale)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    if a.available > 0 {
                        Capsule().fill(a.level.color.opacity(0.3)).frame(width: max(12, earnedW))
                    }
                    Capsule().fill(a.level == .over ? a.level.color : Color.primary.opacity(0.55)).frame(width: max(12, spentW))
                    RoundedRectangle(cornerRadius: 1).fill(Color.primary.opacity(0.8))
                        .frame(width: 2, height: 20).offset(x: earnedW - 1)
                }
            }.frame(height: 20)
            HStack {
                legend(a.level == .over ? a.level.color : Color.primary.opacity(0.55), "Spent \(money(a.spent))")
                Spacer()
                HStack(spacing: 4) {
                    Rectangle().fill(Color.primary.opacity(0.8)).frame(width: 2, height: 10)
                    Text("Allowance so far \(money(a.earned))")
                }
            }.font(.system(size: 11)).foregroundColor(.secondary)
            HStack(spacing: 8) {
                Circle().fill(a.level.color).frame(width: 8, height: 8)
                Text(statusText(a)).font(.system(size: 12, weight: .medium))
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(a.level.color.opacity(0.14)))
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("This month").font(.system(size: 12, weight: .medium)).foregroundColor(.secondary)
                    Spacer()
                    Text("Resets \({ let f = DateFormatter(); f.dateFormat = "MMM d"; return f.string(from: a.reset) }())").font(.system(size: 12)).foregroundColor(.secondary)
                }
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(money(a.spent, cents: true)).font(.system(size: 20, weight: .semibold, design: .rounded))
                    Text("of \(money(a.budget))").font(.system(size: 14)).foregroundColor(.secondary)
                    Text("spent").font(.system(size: 14)).foregroundColor(.secondary)
                }
                HStack(spacing: 6) {
                    Text(baseLabel(a, settings.config))
                    Button(action: { ui.page = 1 }) { Image(systemName: "pencil").font(.system(size: 11)) }.buttonStyle(.plain)
                    Spacer()
                }.font(.system(size: 12)).foregroundColor(.secondary)
            }
            if let w = a.warn { Text(w).font(.system(size: 11)).foregroundColor(.orange) }
        }
    }

    func row(_ label: String, _ value: String, bold: Bool = false) -> some View {
        HStack {
            Text(label).foregroundColor(bold ? .primary : .secondary)
            Spacer()
            Text(value).fontWeight(bold ? .semibold : .regular)
        }.font(.system(size: 13, weight: bold ? .semibold : .regular, design: .rounded))
    }

    func signed(_ v: Double) -> String { (v < 0 ? "−" : "+") + money(abs(v), cents: true) }

    func legend(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 4) { Circle().fill(c).frame(width: 7, height: 7); Text(t) }
    }

    func statusText(_ a: Avail) -> String {
        if a.available < 0 { return String(format: "%@ ahead of budget · about %.1f working days to recover", money(-a.available), -a.banked) }
        if a.level == .low { return "Running low · under one day of budget left" }
        return String(format: "≈ %.1f days of budget banked", a.banked)
    }
}

struct SettingsPage: View {
    @ObservedObject var settings: Settings
    @ObservedObject var ui: UIFlags
    var apiLimit: Double
    var back: () -> Void

    var body: some View {
        let a = compute(used: 0, apiLimit: apiLimit, cfg: settings.config)
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button(action: back) { Label("Back", systemImage: "chevron.left") }.buttonStyle(.plain).foregroundColor(.secondary)
                Spacer()
                Text("Settings").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("Back").opacity(0)
            }.font(.system(size: 12))
            VStack(alignment: .leading, spacing: 8) {
                Text("Monthly budget").font(.system(size: 12, weight: .medium))
                Picker("", selection: $settings.monthlyAuto) {
                    Text("Auto (\(money(apiLimit)))").tag(true)
                    Text("Custom").tag(false)
                }.pickerStyle(.segmented).labelsHidden()
                if !settings.monthlyAuto {
                    HStack { Text("$"); TextField("", value: $settings.monthlyCustom, format: .number).textFieldStyle(.roundedBorder) }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Days that earn budget").font(.system(size: 12, weight: .medium))
                Picker("", selection: $settings.everyDay) {
                    Text("Weekdays only").tag(false)
                    Text("Every day").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    Text("Daily base").font(.system(size: 12, weight: .medium))
                    Button(action: { ui.infoMode.toggle() }) { Image(systemName: "info.circle").font(.system(size: 12)) }
                        .buttonStyle(.plain).foregroundColor(.secondary)
                        .popover(isPresented: $ui.infoMode, arrowEdge: .bottom) { ModeInfo(mode: settings.mode, everyDay: settings.everyDay) }
                }
                Picker("", selection: $settings.mode) {
                    Text("Even split").tag(0)
                    Text("Custom days").tag(1)
                    Text("Fixed $/day").tag(2)
                }.pickerStyle(.segmented).labelsHidden()
                if settings.mode == 1 {
                    HStack { Text("Days"); TextField("", value: $settings.customDays, format: .number).textFieldStyle(.roundedBorder) }
                }
                if settings.mode == 2 {
                    HStack { Text("$ per day"); TextField("", value: $settings.fixedDaily, format: .number).textFieldStyle(.roundedBorder) }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("= \(money(a.daily, cents: true)) per \(settings.everyDay ? "day" : "working day")").font(.system(size: 13, weight: .semibold, design: .rounded))
                Text("Earned so far \(money(a.earned)) · \(a.done) of \(a.total) \(settings.everyDay ? "days" : "weekdays") done").font(.system(size: 11)).foregroundColor(.secondary)
                if let w = a.warn { Text(w).font(.system(size: 11)).foregroundColor(.orange) }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Launch at login", isOn: Binding(get: { ui.login }, set: { v in
                    ui.loginFailed = !setLogin(v)
                    ui.login = loginEnabled()
                }))
                if ui.loginFailed { Text("Couldn't change this. Move the app to Applications and try again.").font(.system(size: 11)).foregroundColor(.orange) }
                Text("Claude Budget Bar v\(appVersion)").font(.system(size: 11)).foregroundColor(.secondary)
            }
        }.font(.system(size: 12))
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = Model()
    let settings = Settings()
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let popover = NSPopover()
    var host: NSHostingController<Card>!
    var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ n: Notification) {
        popover.behavior = .transient
        host = NSHostingController(rootView: Card(model: model, settings: settings, onQuit: { NSApp.terminate(nil) }))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        item.button?.target = self
        item.button?.action = #selector(toggle)
        model.$usage.receive(on: RunLoop.main).sink { [weak self] _ in self?.updateTitle() }.store(in: &bag)
        settings.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in DispatchQueue.main.async { self?.updateTitle() } }.store(in: &bag)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let m = self?.model else { return }
            Task { try? await Task.sleep(nanoseconds: 5_000_000_000); await m.refresh() }
        }
        updateTitle()
        Task { await model.refresh() }
        Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { [weak self] _ in
            guard let m = self?.model else { return }
            Task { await m.refresh() }
        }
    }

    func updateTitle() {
        guard let b = item.button else { return }
        if let u = model.usage {
            b.attributedTitle = menuTitle(compute(used: u.used, apiLimit: u.limit, cfg: settings.config))
        } else {
            b.attributedTitle = NSAttributedString(string: "Claude —", attributes: [.font: NSFont.menuBarFont(ofSize: 0)])
        }
    }

    @objc func toggle() {
        guard let b = item.button else { return }
        if popover.isShown { popover.performClose(nil) } else {
            host.view.layoutSubtreeIfNeeded()
            popover.contentSize = host.view.fittingSize
            popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            Task { if let u = model.usage, Date().timeIntervalSince(u.fetchedAt) < 60 { return }; await model.refresh() }
        }
    }
}

// MARK: - Entry

func selftest() -> Int32 {
    var cal = DateComponents(); cal.year = 2026; cal.month = 12; cal.day = 19; cal.hour = 12
    let now = Calendar.current.date(from: cal)!   // Saturday: 14 of 23 weekdays done
    var fails = 0
    func check(_ name: String, _ got: Double, _ want: Double) {
        let ok = abs(got - want) < 0.01
        if !ok { fails += 1 }
        print("\(ok ? "PASS" : "FAIL") \(name): got \(String(format: "%.2f", got)) want \(String(format: "%.2f", want))")
    }
    var c = Config()
    var a = compute(used: 121.43, apiLimit: 500, cfg: c, now: now)
    check("weekdays daily", a.daily, 500.0 / 23); check("weekdays earned", a.earned, 500.0 / 23 * 14); check("weekdays available", a.available, 500.0 / 23 * 14 - 121.43)
    check("days done", Double(a.done), 14); check("days total", Double(a.total), 23)
    c.mode = 1; c.customDays = 20
    a = compute(used: 121.43, apiLimit: 500, cfg: c, now: now)
    check("custom20 daily", a.daily, 25); check("custom20 available", a.available, 350 - 121.43)
    c.customDays = 10
    a = compute(used: 121.43, apiLimit: 500, cfg: c, now: now)
    check("custom10 earned capped", a.earned, 500)
    c.mode = 2; c.fixedDaily = 25
    a = compute(used: 121.43, apiLimit: 500, cfg: c, now: now)
    check("fixed earned", a.earned, 350); check("fixed warn (575>500)", a.warn == nil ? 0 : 1, 1)
    c = Config(); c.monthlyAuto = false; c.monthlyCustom = 400
    a = compute(used: 121.43, apiLimit: 500, cfg: c, now: now)
    check("custom monthly daily", a.daily, 400.0 / 23); check("custom monthly available", a.available, 400.0 / 23 * 14 - 121.43)
    a = compute(used: 400, apiLimit: 500, cfg: Config(), now: now)
    check("overspent negative", a.available, 500.0 / 23 * 14 - 400); check("overspent level over", a.level == .over ? 1 : 0, 1)
    var dc = DateComponents(); dc.year = 2026; dc.month = 12; dc.day = 1; dc.hour = 9
    a = compute(used: 0, apiLimit: 500, cfg: Config(), now: Calendar.current.date(from: dc)!)
    check("day 1 (Tue) earns one share", a.earned, 500.0 / 23)
    func checkS(_ name: String, _ got: String, _ want: String) {
        let ok = got == want
        if !ok { fails += 1 }
        print("\(ok ? "PASS" : "FAIL") \(name): \(got)")
    }
    let wa = compute(used: 121.43, apiLimit: 500, cfg: Config(), now: now)
    checkS("label weekday", baseLabel(wa, Config()), "By weekday · 14 of 23 days · $21.74/day")
    var c2 = Config(); c2.mode = 1; c2.customDays = 20
    checkS("label custom", baseLabel(compute(used: 0, apiLimit: 500, cfg: c2, now: now), c2), "Custom · 14 of 20 days · $25.00/day")
    var c3 = Config(); c3.mode = 2
    checkS("label fixed", baseLabel(compute(used: 0, apiLimit: 500, cfg: c3, now: now), c3), "Fixed $25.00/day · 14 working days done")
    let ex = compute(used: 75, apiLimit: 200, cfg: { var c = Config(); c.mode = 1; c.customDays = 20; return c }(), now: Calendar.current.date(from: { var d = DateComponents(); d.year = 2026; d.month = 12; d.day = 19; d.hour = 12; return d }())!)
    check("example arithmetic: 6 days x $10 - 75", ex.daily * 6 - 75, -15)
    var mc = DateComponents(); mc.year = 2026; mc.month = 12; mc.day = 21; mc.hour = 12
    let mon = compute(used: 124, apiLimit: 500, cfg: Config(), now: Calendar.current.date(from: mc)!)
    check("monday done", Double(mon.done), 15); check("monday earned", mon.earned, 500.0 / 23 * 15)
    check("monday today share", mon.todayShare, 500.0 / 23); check("monday carried", mon.carried, 500.0 / 23 * 15 - 124 - 500.0 / 23)
    check("saturday today share is 0", wa.todayShare, 0); check("saturday carried = available", wa.carried, wa.available)
    // ---- regression scenarios (expected values hand-computed) ----
    func at(_ y: Int, _ mo: Int, _ d: Int) -> Date { var c = DateComponents(); c.year = y; c.month = mo; c.day = d; c.hour = 12; return Calendar.current.date(from: c)! }
    func lvl(_ l: Level) -> Double { l == .good ? 0 : (l == .low ? 1 : 2) }
    let dec21 = at(2026, 12, 21), dec19 = at(2026, 12, 19), dec20 = at(2026, 12, 20)
    let w23 = 500.0 / 23
    // under budget
    var r = compute(used: 124, apiLimit: 500, cfg: Config(), now: dec21)
    check("R under: available", r.available, w23 * 15 - 124); check("R under: level good", lvl(r.level), 0)
    check("R under: today+carried = available", r.todayShare + r.carried, r.available)
    // low (less than one day left)
    r = compute(used: 322, apiLimit: 500, cfg: Config(), now: dec21)
    check("R low: available", r.available, w23 * 15 - 322); check("R low: level amber", lvl(r.level), 1)
    // over budget
    r = compute(used: 400, apiLimit: 500, cfg: Config(), now: dec21)
    check("R over: available", r.available, w23 * 15 - 400); check("R over: level red", lvl(r.level), 2)
    check("R over: carried negative", r.carried < 0 ? 1 : 0, 1)
    // spent beyond whole budget
    r = compute(used: 600, apiLimit: 500, cfg: Config(), now: dec21)
    check("R spent>budget: available", r.available, w23 * 15 - 600); check("R spent>budget: level red", lvl(r.level), 2)
    // limit change: 200 -> 500, same spend
    let lo = compute(used: 123.79, apiLimit: 200, cfg: Config(), now: dec21)
    let hi = compute(used: 123.79, apiLimit: 500, cfg: Config(), now: dec21)
    check("R limit200: daily", lo.daily, 200.0 / 23); check("R limit200: available", lo.available, 200.0 / 23 * 15 - 123.79)
    check("R limit200: level amber", lvl(lo.level), 1); check("R limit500: level good", lvl(hi.level), 0)
    check("R limit raise is retroactive over elapsed days", hi.available - lo.available, 300.0 / 23 * 15)
    // custom monthly overrides the API limit
    var cm = Config(); cm.monthlyAuto = false; cm.monthlyCustom = 500
    r = compute(used: 123.79, apiLimit: 200, cfg: cm, now: dec21)
    check("R custom monthly ignores api limit", r.budget, 500)
    // fixed daily, with cap and warning
    var fx = Config(); fx.mode = 2; fx.fixedDaily = 25
    r = compute(used: 123.79, apiLimit: 500, cfg: fx, now: dec21)
    check("R fixed25: earned", r.earned, 375); check("R fixed25: today share", r.todayShare, 25); check("R fixed25: warn", r.warn == nil ? 0 : 1, 1)
    fx.fixedDaily = 40
    r = compute(used: 0, apiLimit: 500, cfg: fx, now: dec21)
    check("R fixed40: earned capped at budget", r.earned, 500); check("R fixed40: today share = 500-14*40 capped", r.todayShare, 0)
    // custom working days
    var cd = Config(); cd.mode = 1; cd.customDays = 10
    r = compute(used: 100, apiLimit: 500, cfg: cd, now: dec21)
    check("R custom10: earned capped", r.earned, 500); check("R custom10: today share 0 after day 10", r.todayShare, 0)
    cd.customDays = 20
    r = compute(used: 100, apiLimit: 500, cfg: cd, now: dec21)
    check("R custom20: earned", r.earned, 375); check("R custom20: today share", r.todayShare, 25)
    // weekend
    for (n, dt) in [("sat", dec19), ("sun", dec20)] {
        r = compute(used: 124, apiLimit: 500, cfg: Config(), now: dt)
        check("R weekend \(n): done", Double(r.done), 14); check("R weekend \(n): today share", r.todayShare, 0)
        check("R weekend \(n): carried=available", r.carried, r.available)
    }
    // month edges
    r = compute(used: 0, apiLimit: 500, cfg: Config(), now: at(2026, 12, 1))
    check("R day1: available = one share", r.available, w23); check("R day1: carried 0", r.carried, 0)
    r = compute(used: 480, apiLimit: 500, cfg: Config(), now: at(2026, 12, 31))
    check("R last day: earned = budget", r.earned, 500); check("R last day: available", r.available, 20); check("R last day: level amber", lvl(r.level), 1)
    r = compute(used: 0, apiLimit: 500, cfg: Config(), now: at(2027, 1, 1))
    check("R Jan 1: weekdays in Jan 2027", Double(r.total), 21); check("R Jan 1: today share", r.todayShare, 500.0 / 21)
    r = compute(used: 0, apiLimit: 500, cfg: Config(), now: at(2026, 12, 4))
    check("R Fri Dec 4 zero spend", r.available, w23 * 4)
    // settings persistence round trip (restores previous values)
    let ud = UserDefaults.standard
    let keys = ["monthlyAuto", "monthlyCustom", "mode", "customDays", "fixedDaily", "everyDay"]
    let saved = keys.map { ud.object(forKey: $0) }
    let t = Settings(); t.monthlyAuto = false; t.monthlyCustom = 321; t.mode = 2; t.customDays = 17; t.fixedDaily = 33; t.everyDay = true
    let t2 = Settings()
    check("R persist: monthlyCustom", t2.monthlyCustom, 321); check("R persist: mode", Double(t2.mode), 2)
    check("R persist: customDays", Double(t2.customDays), 17); check("R persist: fixedDaily", t2.fixedDaily, 33); check("R persist: monthlyAuto", t2.monthlyAuto ? 1 : 0, 0); check("R persist: everyDay", t2.everyDay ? 1 : 0, 1)
    for (k, v) in zip(keys, saved) { if let v = v { ud.set(v, forKey: k) } else { ud.removeObject(forKey: k) } }
    // ---- every-day accrual ----
    var ed = Config(); ed.everyDay = true
    r = compute(used: 124, apiLimit: 500, cfg: ed, now: dec19)
    check("E sat: total days in Dec", Double(r.total), 31); check("E sat: done", Double(r.done), 19)
    check("E sat: daily", r.daily, 500.0 / 31); check("E sat: earned", r.earned, 500.0 / 31 * 19)
    check("E sat: today share", r.todayShare, 500.0 / 31); check("E sat: no note", r.todayNote == nil ? 1 : 0, 1)
    r = compute(used: 0, apiLimit: 500, cfg: ed, now: at(2026, 12, 31))
    check("E last day: earned = budget", r.earned, 500); check("E last day: today share", r.todayShare, 500.0 / 31)
    r = compute(used: 0, apiLimit: 500, cfg: ed, now: at(2026, 12, 1))
    check("E day1: available", r.available, 500.0 / 31); check("E day1: carried", r.carried, 0)
    r = compute(used: 0, apiLimit: 500, cfg: ed, now: at(2027, 2, 15))
    check("E Feb 2027: 28 days", Double(r.total), 28); check("E Feb 15: earned", r.earned, 500.0 / 28 * 15)
    var edf = ed; edf.mode = 2; edf.fixedDaily = 40
    r = compute(used: 0, apiLimit: 500, cfg: edf, now: dec21)
    check("E fixed40 day 21: capped", r.earned, 500); check("E fixed40: capped note", r.todayNote == "fully earned" ? 1 : 0, 1)
    r = compute(used: 0, apiLimit: 500, cfg: Config(), now: dec19)
    check("E weekday-only sat note", r.todayNote == "weekend" ? 1 : 0, 1)
    checkS("E label every day", baseLabel(compute(used: 0, apiLimit: 500, cfg: ed, now: dec21), ed), "Every day · 21 of 31 days · $16.13/day")
    print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
    return fails == 0 ? 0 : 1
}

let args = CommandLine.arguments
if args.count > 1, args[1] == "--selftest" { exit(selftest()) }
if args.count > 2, args[1] == "--preview-menubar" {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        let states: [(Double, Bool, String)] = [(0.92, false, "$202 left"), (0.5, false, "$163 left"), (0.3, false, "$98 left"), (0.1, false, "$33 left"), (0, true, "$74 over")]
        let bgs: [(NSColor, NSAppearance.Name)] = [(NSColor(white: 0.93, alpha: 1), .aqua), (NSColor(white: 0.16, alpha: 1), .darkAqua), (NSColor(red: 0.36, green: 0.45, blue: 0.70, alpha: 1), .darkAqua)]
        let scale = 3, w = 5 * 130, h = bgs.count * 26
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w * scale, pixelsHigh: h * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = NSSize(width: w, height: h)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        for (ri, bg) in bgs.enumerated() {
            let y = CGFloat(h - (ri + 1) * 26)
            bg.0.setFill(); NSRect(x: 0, y: y, width: CGFloat(w), height: 26).fill()
            NSAppearance(named: bg.1)!.performAsCurrentDrawingAppearance {
                for (ci, st) in states.enumerated() {
                    let x = CGFloat(ci * 130 + 8)
                    dotImage(fraction: st.0, over: st.1).draw(in: NSRect(x: x, y: y + 7, width: 12, height: 12))
                    NSAttributedString(string: " " + st.2, attributes: [.font: NSFont.menuBarFont(ofSize: 0), .foregroundColor: NSColor.labelColor]).draw(at: NSPoint(x: x + 12, y: y + 5))
                }
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[2]))
        print("wrote \(args[2])")
    }
    exit(0)
}
if args.count > 2, args[1].hasPrefix("--snapshot") {
    // --snapshot[-settings|-info] out.png used limit mode param monthlyCustom
    func arg(_ i: Int, _ d: Double) -> Double { args.count > i ? Double(args[i]) ?? d : d }
    var cfg = Config()
    cfg.everyDay = args.count > 9 && args[9] == "everyday"
    cfg.mode = Int(arg(5, 0)); cfg.customDays = Int(arg(6, 20)); cfg.fixedDaily = arg(6, 25)
    if arg(7, 0) > 0 { cfg.monthlyAuto = false; cfg.monthlyCustom = arg(7, 0) }
    if args.count > 8 {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH"; f.locale = Locale(identifier: "en_US_POSIX")
        clockOverride = f.date(from: args[8] + " 12")
    }
    let used = arg(3, 121.43), limit = arg(4, 500)
    let m = Model()
    m.usage = Usage(used: used, limit: limit, fetchedAt: Date().addingTimeInterval(-180))
    let s = Settings(persist: false, config: cfg)
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        for scheme in [ColorScheme.light, .dark] {
            let av = compute(used: used, apiLimit: limit, cfg: cfg)
            let inner: AnyView = args[1] == "--snapshot-info" ? AnyView(InfoView(av: av, cfg: cfg)) : AnyView(Card(model: m, settings: s, startOnSettings: args[1] == "--snapshot-settings"))
            let v = inner.background(scheme == .dark ? Color(white: 0.16) : Color.white).environment(\.colorScheme, scheme)
            let r = ImageRenderer(content: v)
            r.scale = 2
            if let img = r.nsImage, let t = img.tiffRepresentation, let rep = NSBitmapImageRep(data: t),
               let png = rep.representation(using: .png, properties: [:]) {
                let path = args[2].replacingOccurrences(of: ".png", with: "-\(scheme == .dark ? "dark" : "light").png")
                try? png.write(to: URL(fileURLWithPath: path))
                print("wrote \(path)")
            }
        }
    }
    exit(0)
}
if args.count > 1, args[1] == "--login-status" { print(loginEnabled() ? "enabled" : "disabled"); exit(0) }
if args.count > 1, args[1] == "--login-on" { print(setLogin(true) ? "enabled" : "failed"); exit(0) }
if args.count > 1, args[1] == "--login-off" { print(setLogin(false) ? "disabled" : "failed"); exit(0) }
let app = NSApplication.shared
let del = AppDelegate()
app.delegate = del
app.setActivationPolicy(.accessory)
app.run()
