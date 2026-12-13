import Foundation

/// One provider record, decoded leniently from <usage dir>/<id>.json.
/// Every field the app reads is optional so other collectors (agy, ...) can omit what they lack.
struct LimitWindow: Decodable, Identifiable {
    var label: String?
    var title: String?
    var percent: Double?     // 0...1 fraction used
    var resetsAt: String?    // ISO-8601
    var group: String?       // optional pool name (e.g. "Claude & GPT models"); nil = the provider's headline limits
    var id: String { (group ?? "") + "|" + (title ?? "") + "|" + (label ?? "") }
    var isGrouped: Bool { !(group ?? "").isEmpty }

    var displayTitle: String {
        if let t = title, !t.isEmpty { return t }
        let l = (label ?? "").lowercased()
        if l.contains("week") || l.contains("7-day") { return "Weekly" }
        if l.contains("month") { return "Monthly" }
        if l.contains("session") || l.contains("hour") { return "Session" }
        return (label ?? "").isEmpty ? "Limit" : label!
    }
    var resetDate: Date? { Dates.parse(resetsAt) }

    /// A window whose reset has passed has rolled over: show empty (as the Linux panel does).
    /// With `stale` data a rolled-over window is unknown (the collector hasn't confirmed the reset): nil, not 0.
    func effectivePercent(now: Date, stale: Bool = false) -> Double? {
        guard let p = percent, p >= 0 else { return nil }
        if let r = resetDate, r <= now { return stale ? nil : 0 }
        return p
    }
}

struct Balance: Decodable {
    var remaining: Double?
    var funded: Double?
    var spent: Double?
    var currency: String?
    var estimated: Bool?
    var ratio: Double? {
        guard let f = funded, f > 0, let r = remaining else { return nil }
        return min(1, max(0, r / f))
    }
    var alarming: Bool { (ratio ?? 1) <= 0.1 && (funded ?? 0) > 0 }
}

struct DayUsage: Decodable, Identifiable {
    var date: String
    var messageCount: Double?
    var id: String { date }
}

struct ModelBucket: Decodable {
    var inputTokens: Double?
    var outputTokens: Double?
    var cacheReadInputTokens: Double?
    var cacheCreationInputTokens: Double?
    var total: Double { (inputTokens ?? 0) + (outputTokens ?? 0) + (cacheReadInputTokens ?? 0) + (cacheCreationInputTokens ?? 0) }
}

struct Provider: Decodable, Identifiable {
    var id: String
    var name: String?
    var ready: Bool?
    var tierLabel: String?
    var usageStatusText: String?
    var authHelpText: String?
    var limits: [LimitWindow]?
    var limitsStale: Bool?
    var limitsFetchedAt: Double?
    var retryAdvised: Bool?
    var totalPrompts: Double?
    var totalSessions: Double?
    var activeDays: Double?
    var activeDates: [String]?
    var todayTokensByModel: [String: Double]?
    var balance: Balance?
    var updatedAt: String?
    var hasLocalStats: Bool?
    var hasPromptStats: Bool?
    var todayPrompts: Double?
    var todaySessions: Double?
    var todayTotalTokens: Double?
    var recentDays: [DayUsage]?
    var modelUsage: [String: ModelBucket]?
    /// Set by the Store, never in the JSON: the latest collector run failed, and when the data was last written.
    var refreshFailed: Bool?
    var dataAsOf: Date?

    /// Normal refresh is every 15 min; data older than twice that, or a failed run, counts as stale.
    static let staleAfter: TimeInterval = 30 * 60
    func isStale(now: Date) -> Bool {
        if refreshFailed == true { return true }
        guard let t = dataAsOf else { return false }
        return now.timeIntervalSince(t) > Provider.staleAfter
    }

    var displayName: String { (name?.isEmpty == false) ? name! : id }
    var plan: String {
        guard let t = tierLabel, !t.isEmpty else { return "" }
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    /// Headline windows only: grouped (secondary pool) limits never feed the bar, tabs or alarms.
    func windows(now: Date) -> [(LimitWindow, Double)] {
        let stale = isStale(now: now)
        return (limits ?? []).filter { !$0.isGrouped }.compactMap { w in w.effectivePercent(now: now, stale: stale).map { (w, $0) } }
    }
    /// Panel rows: like `windows`, but a stale rolled-over window stays as an unknown (nil) row instead of vanishing.
    func panelRows(now: Date) -> [(LimitWindow, Double?)] {
        let stale = isStale(now: now)
        return (limits ?? []).filter { !$0.isGrouped }.compactMap { w in Provider.row(w, now: now, stale: stale) }
    }
    func panelGroups(now: Date) -> [(name: String, windows: [(LimitWindow, Double?)])] {
        let stale = isStale(now: now)
        var order: [String] = []
        for w in limits ?? [] where w.isGrouped && !order.contains(w.group!) { order.append(w.group!) }
        return order.map { name in
            (name: name, windows: (limits ?? []).filter { $0.group == name }.compactMap { w in Provider.row(w, now: now, stale: stale) })
        }.filter { !$0.windows.isEmpty }
    }
    private static func row(_ w: LimitWindow, now: Date, stale: Bool) -> (LimitWindow, Double?)? {
        guard let p = w.percent, p >= 0 else { return nil }
        return (w, w.effectivePercent(now: now, stale: stale))
    }
    /// Secondary pools in first-seen order, each with its meters (empty groups omitted).
    func groupedWindows(now: Date) -> [(name: String, windows: [(LimitWindow, Double)])] {
        let stale = isStale(now: now)
        var order: [String] = []
        for w in limits ?? [] where w.isGrouped && !order.contains(w.group!) { order.append(w.group!) }
        return order.map { name in
            (name: name, windows: (limits ?? []).filter { $0.group == name }.compactMap { w in w.effectivePercent(now: now, stale: stale).map { (w, $0) } })
        }.filter { !$0.windows.isEmpty }
    }
    /// Subheading above the ungrouped limits, only when the provider also has grouped pools.
    var mainPoolHeading: String? {
        guard (limits ?? []).contains(where: { $0.isGrouped }) else { return nil }
        return id == "agy" ? "Gemini models" : "Main plan"
    }
    /// Fullest headline window; when none is left (e.g. all headline bars hidden) the fullest grouped one.
    func maxPercent(now: Date) -> Double? {
        windows(now: now).map { $0.1 }.max() ?? groupedWindows(now: now).flatMap { $0.windows }.map { $0.1 }.max()
    }

    /// Windows the menu bar and tab look at: headline ones, or the grouped ones when no headline is left.
    private func scoredWindows(now: Date) -> [(LimitWindow, Double)] {
        let ws = windows(now: now)
        return ws.isEmpty ? groupedWindows(now: now).flatMap { $0.windows } : ws
    }
    private static func isSession(_ w: LimitWindow) -> Bool {
        let t = ((w.title ?? "") + " " + (w.label ?? "")).lowercased()
        return t.contains("session") || t.contains("5-hour") || t.contains("5 hour") || t.contains("five hour") || t.contains("five-hour")
    }

    /// Menu bar value: the 5-hour session window. Picks the limit whose title/label says
    /// session / 5-hour / five hour; otherwise the shortest window (soonest reset).
    func sessionPercent(now: Date) -> Double? {
        if isStale(now: now) {
            // Pick the window the same way from the raw list; if stale data says it already reset, it is unknown ("–").
            let all = (limits ?? []).filter { $0.percent.map { $0 >= 0 } == true }
            let head = all.filter { !$0.isGrouped }
            let raw = head.isEmpty ? all.filter { $0.isGrouped } : head
            let pick = raw.first(where: { Provider.isSession($0) }) ?? raw.min { ($0.resetDate ?? .distantFuture) < ($1.resetDate ?? .distantFuture) }
            return pick?.effectivePercent(now: now, stale: true)
        }
        let ws = scoredWindows(now: now)
        if let m = ws.first(where: { Provider.isSession($0.0) }) { return m.1 }
        return ws.min { ($0.0.resetDate ?? .distantFuture) < ($1.0.resetDate ?? .distantFuture) }?.1
    }

    /// Red rule, shared by the menu bar and the popover tab: the session is at 90% or more,
    /// or any other headline limit (weekly etc.) is completely used up (100%).
    func isAlarming(now: Date) -> Bool {
        if (sessionPercent(now: now) ?? 0) >= 0.9 { return true }
        return scoredWindows(now: now).contains { !Provider.isSession($0.0) && $0.1 >= 1.0 }
    }

    /// Top-4 models by total tokens.
    var topModels: [(name: String, bucket: ModelBucket)] {
        (modelUsage ?? [:]).map { (Provider.friendly($0.key), $0.value) }
            .sorted { $0.1.total > $1.1.total }.prefix(4).map { (name: $0.0, bucket: $0.1) }
    }

    static func friendly(_ id: String) -> String {
        var s = id
        if s.hasPrefix("claude-") { s.removeFirst("claude-".count) }
        if let r = s.range(of: #"-\d{8}$"#, options: .regularExpression) { s.removeSubrange(r) }
        let tokens = s.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        if tokens.isEmpty { return id }
        func numeric(_ t: String) -> Bool { t.range(of: #"^\d+(\.\d+)*$"#, options: .regularExpression) != nil }
        var out = ""
        var prevNumeric = false
        for t in tokens {
            let isNum = numeric(t)
            let word = isNum ? t : t.prefix(1).uppercased() + t.dropFirst()
            if out.isEmpty { out = word } else { out += (isNum && prevNumeric ? "." : " ") + word }
            prevNumeric = isNum
        }
        return out
    }

    /// Returns failure descriptions (empty = all pass). Run via `AgentUsageBar --selftest`.
    static func selfTest() -> [String] {
        let cases: [(String, String)] = [
            ("claude-opus-5", "Opus 5"), ("claude-opus-5-5", "Opus 5.5"),
            ("claude-sonnet-5", "Sonnet 5"), ("claude-sonnet-5-5-20260101", "Sonnet 5.5"),
            ("claude-haiku-4-5-20251001", "Haiku 4.5"),
            ("gemini-2.5-pro-preview", "Gemini 2.5 Pro Preview"),
            ("gemini-3.8-flash-medium", "Gemini 3.8 Flash Medium"),
            ("gemini-4-hydrogen-tiered-high", "Gemini 4 Hydrogen Tiered High"),
        ]
        var fails = cases.compactMap { id, want -> String? in
            let got = friendly(id)
            return got == want ? nil : "\(id): got '\(got)', want '\(want)'"
        }
        fails += sessionSelfTest()
        fails += demoShiftSelfTest()
        fails += LabelItem.selfTest()
        fails += expiredSelfTest()
        fails += bannerSelfTest()
        fails += staleSelfTest()
        fails += Visibility.selfTest()
        fails += Projection.selfTest()
        fails += Updater.selfTest()
        return fails
    }

    static let selfTestCount = 8 + 12 + 5 + 3 + 6 + 3 + 3 + 5 + 14 + Visibility.selfTestCount + Projection.selfTestCount + Updater.selfTestCount

    /// Not ready because the sign-in expired (user has the plan): kept as a popover tab, never in the bar label.
    var signInExpired: Bool {
        guard ready == false else { return false }
        return [authHelpText, usageStatusText].contains { $0?.localizedCaseInsensitiveContains("expired") == true }
    }

    enum BannerTint { case secondary, orange, red }

    /// The single status banner for a provider panel: (text, tint), or nil when nothing needs saying.
    /// Pure so the selftest can reach it. `notReady` is the fallback text when ready == false.
    static func banner(_ p: Provider, notReady: String, now: Date = Date()) -> (text: String, tint: BannerTint)? {
        if p.ready == false { return (notReady, .secondary) }
        let hasLimits = !(p.limits ?? []).isEmpty
        let stale = p.limitsStale == true && hasLimits
        let failed = p.refreshFailed == true
        let couldnt = "Couldn't refresh" + (p.dataAsOf.map { " — showing data from \(timeText($0, now: now))." } ?? ".")
        if failed { return (couldnt, .orange) }
        let aged = p.isStale(now: now)
        if let status = p.usageStatusText, !status.isEmpty {
            var text = [status, p.authHelpText ?? ""].filter { !$0.isEmpty }.joined(separator: " — ")
            if aged, let t = p.dataAsOf { text += " Last updated \(timeText(t, now: now))." }
            else if stale { text += " Showing last known limits." }
            return (text, status == "Limits paused" || p.retryAdvised == true ? .orange : .red)
        }
        if aged { return (couldnt, .orange) }
        if stale { return ("Showing the last known limits; couldn't refresh just now.", .orange) }
        return nil
    }

    /// "HH:mm" for today, "EEE HH:mm" otherwise (local time).
    static func timeText(_ d: Date, now: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = Calendar.current.isDate(d, inSameDayAs: now) ? "HH:mm" : "EEE HH:mm"
        return f.string(from: d)
    }

    private static func staleSelfTest() -> [String] {
        func p(_ reset: String, failed: Bool = false, ageMin: Double = 5) -> Provider {
            var v = try! JSONDecoder().decode(Provider.self, from: Data(#"{"id":"agy","ready":true,"limits":[{"label":"Session (5-hour)","title":"Session","percent":0.42,"resetsAt":"\#(reset)"},{"label":"Weekly (7-day)","title":"Weekly","percent":0.6,"resetsAt":"2099-01-01T00:00:00Z"}]}"#.utf8))
            v.refreshFailed = failed
            v.dataAsOf = Date().addingTimeInterval(-ageMin * 60)
            return v
        }
        let now = Date()
        let past = "2020-01-01T00:00:00Z", future = "2099-01-01T00:00:00Z"
        var fails: [String] = []
        if p(past, ageMin: 120).sessionPercent(now: now) != nil { fails.append("stale: rolled-over session should be unknown") }
        if p(future, ageMin: 120).sessionPercent(now: now) != 0.42 { fails.append("stale: not rolled over should keep last percent") }
        if p(past, failed: true).sessionPercent(now: now) != nil { fails.append("stale: failed run + rolled over should be unknown") }
        if p(past).sessionPercent(now: now) != 0 { fails.append("stale: fresh rolled-over should stay 0") }
        let t = p(future, failed: true, ageMin: 90)
        let want = "Couldn't refresh — showing data from \(timeText(t.dataAsOf!, now: now))."
        if banner(t, notReady: "", now: now)?.text != want || banner(t, notReady: "", now: now)?.tint != .orange { fails.append("stale: banner text") }
        // Panel rows: stale rolled-over window stays as an unknown row; fresh one shows 0.
        let rs = p(past, ageMin: 120).panelRows(now: now)
        if rs.count != 2 || rs[0].1 != nil || rs[1].1 != 0.6 { fails.append("stale: rolled-over row should stay with nil percent") }
        let rf = p(past).panelRows(now: now)
        if rf.count != 2 || rf[0].1 != 0 { fails.append("stale: fresh rolled-over row should be 0") }
        if p(past, ageMin: 120).windows(now: now).count != 1 { fails.append("stale: windows() should still skip unknown") }
        // Banner rules with a status present.
        func ps(_ status: String, failed: Bool, ageMin: Double, asOf: Bool = true) -> Provider {
            var v = try! JSONDecoder().decode(Provider.self, from: Data(#"{"id":"agy","ready":true,"usageStatusText":"\#(status)","authHelpText":"Open agy.","limits":[{"label":"Session","title":"Session","percent":0.4}]}"#.utf8))
            v.refreshFailed = failed
            v.dataAsOf = asOf ? now.addingTimeInterval(-ageMin * 60) : nil
            return v
        }
        let hm = timeText(now.addingTimeInterval(-3600), now: now)
        let b1 = banner(ps("Limits paused", failed: true, ageMin: 60), notReady: "", now: now)
        if b1?.text != "Couldn't refresh — showing data from \(hm)." || b1?.tint != .orange { fails.append("banner: failed ignores status") }
        let b2 = banner(ps("Limits paused", failed: false, ageMin: 60), notReady: "", now: now)
        if b2?.text != "Limits paused — Open agy. Last updated \(hm)." || b2?.tint != .orange { fails.append("banner: aged+status appends Last updated") }
        let b3 = banner(ps("Sign-in expired", failed: false, ageMin: 60), notReady: "", now: now)
        if b3?.tint != .red || b3?.text.contains("Couldn't") == true { fails.append("banner: aged+error status stays red") }
        let b4 = banner(ps("Limits paused", failed: true, ageMin: 0, asOf: false), notReady: "", now: now)
        if b4?.text != "Couldn't refresh." { fails.append("banner: nil dataAsOf") }
        let old = now.addingTimeInterval(-3 * 86400)
        if timeText(old, now: now).count != 9 || timeText(now, now: now).count != 5 { fails.append("banner: time format today vs other day") }
        if banner(p(future), notReady: "", now: now) != nil { fails.append("stale: fresh data should have no banner") }
        return fails
    }

    private static func bannerSelfTest() -> [String] {
        func p(_ json: String) -> Provider {
            try! JSONDecoder().decode(Provider.self, from: Data(json.utf8))
        }
        let lim = #""limits":[{"label":"Session (5-hour)","title":"Session","percent":0.1}]"#
        var fails: [String] = []
        let paused = Provider.banner(p(#"{"id":"agy","ready":true,"usageStatusText":"Limits paused","authHelpText":"Open agy to refresh its expired token (no sign-in needed).","limitsStale":true,\#(lim)}"#), notReady: "")
        if paused?.tint != .orange || paused?.text.components(separatedBy: "ast known").count != 2 { fails.append("banner: paused+stale should be orange with one 'last known'") }
        let err = Provider.banner(p(#"{"id":"claude","ready":true,"usageStatusText":"Sign-in expired","authHelpText":"Open claude."}"#), notReady: "")
        if err?.tint != .red { fails.append("banner: non-paused error should be red") }
        let retry = Provider.banner(p(#"{"id":"claude","ready":true,"usageStatusText":"Limits unavailable","retryAdvised":true}"#), notReady: "")
        if retry?.tint != .orange { fails.append("banner: retryAdvised should be orange") }
        let stale = Provider.banner(p(#"{"id":"x","ready":true,"limitsStale":true,\#(lim)}"#), notReady: "")
        if stale?.tint != .orange || stale?.text != "Showing the last known limits; couldn't refresh just now." { fails.append("banner: stale-only note wrong") }
        let nr = Provider.banner(p(#"{"id":"x","ready":false}"#), notReady: "nope")
        if nr?.tint != .secondary || nr?.text != "nope" { fails.append("banner: not ready should be secondary") }
        return fails
    }

    private static func expiredSelfTest() -> [String] {
        func p(_ extra: String) -> Provider {
            try! JSONDecoder().decode(Provider.self, from: Data(#"{"id":"agy","ready":false\#(extra)}"#.utf8))
        }
        var fails: [String] = []
        if !p(#","authHelpText":"Your sign-in has Expired. Run agy.\#""#).signInExpired { fails.append("expired: help text not detected") }
        if !p(#","usageStatusText":"token expired\#""#).signInExpired { fails.append("expired: status text not detected") }
        if p("").signInExpired { fails.append("expired: never-set-up provider treated as expired") }
        return fails
    }

    private static func sessionSelfTest() -> [String] {
        func prov(_ limits: String) -> Provider? {
            try? JSONDecoder().decode(Provider.self, from: Data(#"{"id":"x","limits":\#(limits)}"#.utf8))
        }
        let far = "2099-01-01T00:00:00Z", later = "2099-02-01T00:00:00Z"
        let cases: [(String, String, Double?)] = [
            ("claude-style", #"[{"label":"Session (5-hour)","title":"Session","percent":0.34,"resetsAt":"\#(far)"},{"label":"Weekly (7-day)","title":"Weekly","percent":0.58,"resetsAt":"\#(far)"}]"#, 0.34),
            ("agy-style", #"[{"label":"Weekly (7-day)","title":"Weekly","percent":0.71,"resetsAt":"\#(far)"},{"label":"Session (5-hour)","title":"Session","percent":0.12,"resetsAt":"\#(far)"}]"#, 0.12),
            ("five-hour label", #"[{"label":"Weekly","percent":0.9},{"label":"Five Hour","percent":0.2}]"#, 0.2),
            ("fallback shortest", #"[{"label":"A","percent":0.8,"resetsAt":"\#(later)"},{"label":"B","percent":0.3,"resetsAt":"\#(far)"}]"#, 0.3),
            ("no limits", "[]", nil),
            ("grouped pool ignored", #"[{"label":"Session (5-hour)","title":"Session","percent":0.12,"resetsAt":"\#(far)"},{"label":"Weekly (7-day)","title":"Weekly","percent":0.71,"resetsAt":"\#(far)"},{"label":"Session (5-hour)","title":"Session","group":"Claude & GPT models","percent":0.95,"resetsAt":"\#(far)"},{"label":"Weekly (7-day)","title":"Weekly","group":"Claude & GPT models","percent":0.99,"resetsAt":"\#(far)"}]"#, 0.12),
            ("grouped listed first", #"[{"label":"Session (5-hour)","title":"Session","group":"Claude & GPT models","percent":0.95,"resetsAt":"\#(far)"},{"label":"Session (5-hour)","title":"Session","percent":0.12,"resetsAt":"\#(far)"}]"#, 0.12),
            ("only grouped falls back", #"[{"label":"Session (5-hour)","title":"Session","group":"G","percent":0.5,"resetsAt":"\#(far)"}]"#, 0.5),
        ]
        var fails = groupSelfTest()
        for (name, sess, week, want) in [("session 95 week 40", 0.95, 0.4, true), ("session 50 week 95", 0.5, 0.95, false), ("session 50 week used up", 0.5, 1.0, true), ("session 89 week 99", 0.89, 0.99, false)] {
            let j = #"[{"label":"Session (5-hour)","title":"Session","percent":\#(sess),"resetsAt":"\#(far)"},{"label":"Weekly (7-day)","title":"Weekly","percent":\#(week),"resetsAt":"\#(far)"}]"#
            if prov(j)?.isAlarming(now: Date()) != want { fails.append("red \(name): want \(want)") }
        }
        fails += cases.compactMap { name, json, want in
            let got = prov(json)?.sessionPercent(now: Date())
            return got == want ? nil : "session \(name): got \(String(describing: got)), want \(String(describing: want))"
        }
        return fails
    }

    private static func groupSelfTest() -> [String] {
        let far = "2099-01-01T00:00:00Z"
        let json = #"{"id":"agy","limits":[{"label":"Session (5-hour)","title":"Session","percent":0.12,"resetsAt":"\#(far)"},{"label":"Weekly (7-day)","title":"Weekly","percent":0.25,"resetsAt":"\#(far)"},{"label":"Session (5-hour)","title":"Session","group":"Claude & GPT models","percent":0.95,"resetsAt":"\#(far)"},{"label":"Weekly (7-day)","title":"Weekly","group":"Claude & GPT models","percent":0,"resetsAt":""}]}"#
        guard let p = try? JSONDecoder().decode(Provider.self, from: Data(json.utf8)) else { return ["group: decode failed"] }
        let now = Date()
        var fails: [String] = []
        if p.maxPercent(now: now) != 0.25 { fails.append("group: maxPercent \(String(describing: p.maxPercent(now: now))), want 0.25") }
        if p.windows(now: now).count != 2 { fails.append("group: headline windows not ungrouped-only") }
        let g = p.groupedWindows(now: now)
        if g.count != 1 || g[0].name != "Claude & GPT models" || g[0].windows.count != 2 { fails.append("group: grouped windows wrong") }
        if p.mainPoolHeading != "Gemini models" { fails.append("group: agy main heading") }
        if (try! JSONDecoder().decode(Provider.self, from: Data(#"{"id":"x","limits":[{"label":"a","group":"G","percent":0.1}]}"#.utf8))).mainPoolHeading != "Main plan" { fails.append("group: default main heading") }
        if Set((p.limits ?? []).map(\.id)).count != 4 { fails.append("group: duplicate limit ids") }
        // Hottest provider and alarm use the headline pool only.
        let hot = try! JSONDecoder().decode(Provider.self, from: Data(#"{"id":"b","limits":[{"label":"Session (5-hour)","title":"Session","percent":0.5,"resetsAt":"\#(far)"}]}"#.utf8))
        if hot.mainPoolHeading != nil { fails.append("group: heading without groups") }
        let candidates = [p, hot]
        if candidates.max(by: { ($0.maxPercent(now: now) ?? -1) < ($1.maxPercent(now: now) ?? -1) })?.id != "b" { fails.append("group: hottest provider influenced by grouped limit") }
        if (candidates.compactMap { $0.maxPercent(now: now) }.max() ?? 0) >= 0.9 { fails.append("group: alarm influenced by grouped limit") }
        return fails
    }
}

/// Which usage bars the user turned off. Keys are "<provider id>|<window id>"; empty = everything shown,
/// so windows that appear later are on by default.
enum Visibility {
    static func key(_ providerId: String, _ w: LimitWindow) -> String { providerId + "|" + w.id }

    /// Providers as the main panel and menu bar see them: hidden bars removed, and a provider whose bars
    /// are ALL hidden dropped. Providers that never had any limits are kept (they show balance/help text).
    static func visible(_ providers: [Provider], hidden: Set<String>) -> [Provider] {
        providers.compactMap { p in
            guard !hidden.isEmpty, let all = p.limits, !all.isEmpty else { return p }
            var c = p
            c.limits = all.filter { !hidden.contains(key(p.id, $0)) }
            return c.limits!.isEmpty ? nil : c
        }
    }

    /// Providers the Settings page lists: raw, unfiltered, so a provider can always be switched back on.
    static func configurable(_ providers: [Provider]) -> [Provider] {
        providers.filter { !($0.limits ?? []).isEmpty }
    }

    /// All hidden: nothing is left to show, yet a provider that is ready (or expired-but-tabbed) existed.
    /// Barless not-installed stubs must not keep the panel on sign-in help.
    static func allHidden(_ providers: [Provider], visible: [Provider]) -> Bool {
        let tabs = visible.filter { $0.ready != false || $0.signInExpired }
        return tabs.isEmpty && providers.contains { $0.ready != false || $0.signInExpired }
    }

    static let selfTestCount = 14

    static func selfTest() -> [String] {
        let far = "2099-01-01T00:00:00Z"
        func prov(_ id: String, _ limits: String) -> Provider {
            try! JSONDecoder().decode(Provider.self, from: Data(#"{"id":"\#(id)","limits":\#(limits)}"#.utf8))
        }
        let sess = #"{"label":"Session (5-hour)","title":"Session","percent":0.2,"resetsAt":"\#(far)"}"#
        let week = #"{"label":"Weekly (7-day)","title":"Weekly","percent":0.6,"resetsAt":"\#(far)"}"#
        let pool = #"{"label":"Session (5-hour)","title":"Session","group":"Claude & GPT models","percent":0.4,"resetsAt":"\#(far)"}"#
        let a = prov("a", "[\(sess),\(week)]")
        let b = prov("b", "[\(sess)]")
        let c = prov("c", "[\(sess),\(week),\(pool)]")
        let now = Date()
        let sessKey = key("a", a.limits![0]), weekKey = key("a", a.limits![1])
        var fails: [String] = []
        func check(_ ok: Bool, _ what: String) { if !ok { fails.append("visibility: " + what) } }

        check(visible([a, b], hidden: []).map(\.id) == ["a", "b"], "empty hidden set shows everything")
        let v1 = visible([a, b], hidden: [sessKey])
        check(v1.first?.limits?.count == 1 && v1.first?.windows(now: now).first?.0.displayTitle == "Weekly", "hidden key removes only that bar")
        check(key("b", b.limits![0]) != sessKey, "same bar in another provider has a different key")
        check(v1.first?.sessionPercent(now: now) == 0.6, "menu bar falls back to the remaining headline bar")
        check(visible([a, b], hidden: [sessKey, weekKey]).map(\.id) == ["b"], "provider with all bars hidden drops out")
        check(configurable([a, b]).map(\.id) == ["a", "b"] && (configurable([a, b])[0].limits?.count == 2), "settings still lists a fully hidden provider with all bars")
        check(visible([a], hidden: [sessKey, weekKey]).isEmpty, "all hidden gives the empty state")
        let hideHead = [key("c", c.limits![0]), key("c", c.limits![1])]
        let v2 = visible([c], hidden: Set(hideHead))
        check(v2.first?.sessionPercent(now: now) == 0.4, "menu bar falls back to a grouped bar when headline bars are hidden")
        check(v2.first?.windows(now: now).isEmpty == true && v2.first?.groupedWindows(now: now).count == 1, "hidden headline bars leave only the pool (view skips the heading with no rows)")
        let hideGroup = visible([c], hidden: [key("c", c.limits![2])])
        check(hideGroup.first?.mainPoolHeading == nil && hideGroup.first?.groupedWindows(now: now).isEmpty == true, "no heading when the grouped pool is hidden")
        let hotHidden = prov("h", #"[{"label":"Session (5-hour)","title":"Session","percent":0.95,"resetsAt":"\#(far)"},{"label":"Weekly (7-day)","title":"Weekly","percent":0.1,"resetsAt":"\#(far)"}]"#)
        let v3 = visible([hotHidden], hidden: [key("h", hotHidden.limits![0])])
        check(v3.first?.maxPercent(now: now) == 0.1, "alarm and switcher % ignore hidden bars")
        check(visible([prov("n", "[]")], hidden: [sessKey]).map(\.id) == ["n"], "provider with no limits is never dropped")
        let stub = try! JSONDecoder().decode(Provider.self, from: Data(#"{"id":"agy","ready":false,"limits":[]}"#.utf8))
        let hiddenAll = visible([a, stub], hidden: [sessKey, weekKey])
        check(allHidden([a, stub], visible: hiddenAll), "ready provider all hidden + barless stub still gives the all-hidden state")
        check(!allHidden([stub], visible: visible([stub], hidden: [])), "only a not-ready stub is not 'all hidden'")
        return fails
    }
}

extension Provider {
    /// Demo mode only: fixtures carry fixed dates, so make them follow today.
    /// The last recentDays entry becomes today (earlier ones keep their spacing),
    /// and reset times / updatedAt become relative to now. Real collectors are untouched.
    mutating func shiftForDemo(now: Date) {
        let offsets: [TimeInterval] = [2 * 3600 + 13 * 60, 3 * 86400 + 5 * 3600]
        let iso = ISO8601DateFormatter()
        limits = limits?.map { w in
            var w = w
            guard !(w.resetsAt ?? "").isEmpty else { return w }  // keep "Not used yet" rows empty
            let weekly = (w.title ?? w.label ?? "").lowercased().contains("week")
            w.resetsAt = iso.string(from: now.addingTimeInterval(offsets[weekly ? 1 : 0]))
            return w
        }
        updatedAt = iso.string(from: now)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        let cal = Calendar.current
        if let days = recentDays, let last = days.last, let lastDate = f.date(from: last.date) {
            let delta = cal.dateComponents([.day], from: cal.startOfDay(for: lastDate), to: cal.startOfDay(for: now)).day ?? 0
            recentDays = days.map { d in
                var d = d
                if let dt = f.date(from: d.date), let n = cal.date(byAdding: .day, value: delta, to: dt) { d.date = f.string(from: n) }
                return d
            }
        }
    }

    static func demoShiftSelfTest() -> [String] {
        let json = #"{"id":"x","limits":[{"label":"Session (5-hour)","percent":0.3,"resetsAt":"2020-01-01T00:00:00Z"}],"recentDays":[{"date":"2020-01-01","messageCount":1},{"date":"2020-01-02","messageCount":2}]}"#
        guard var p = try? JSONDecoder().decode(Provider.self, from: Data(json.utf8)) else { return ["demo shift: decode failed"] }
        let now = Date()
        p.shiftForDemo(now: now)
        var fails: [String] = []
        if p.recentDays?.last?.date != Fmt.todayString() { fails.append("demo shift: last day \(p.recentDays?.last?.date ?? "nil"), want today") }
        let y = Calendar.current.date(byAdding: .day, value: -1, to: now).map { f -> String in
            let d = DateFormatter(); d.dateFormat = "yyyy-MM-dd"; return d.string(from: f) }
        if p.recentDays?.first?.date != y { fails.append("demo shift: first day not yesterday") }
        if let r = p.limits?.first?.resetDate, r <= now { fails.append("demo shift: reset not in future") } else if p.limits?.first?.resetDate == nil { fails.append("demo shift: reset missing") }
        return fails
    }
}

enum Dates {
    static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    static let plain = ISO8601DateFormatter()
    static func parse(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        if let d = withFraction.date(from: s) ?? plain.date(from: s) { return d }
        // Python emits microseconds; trim to milliseconds for the formatter.
        if let r = s.range(of: #"\.\d+"#, options: .regularExpression) {
            let frac = String(s[r].prefix(4))
            return withFraction.date(from: s.replacingCharacters(in: r, with: frac))
        }
        return nil
    }
}

enum Fmt {
    static func duration(_ interval: TimeInterval) -> String {
        guard interval > 0 else { return "now" }
        let minutes = Int(interval / 60), hours = minutes / 60, days = hours / 24
        if days > 0 { return "\(days)d \(hours % 24)h" }
        if hours > 0 { return "\(hours)h \(minutes % 60)m" }
        return "\(max(1, minutes))m"
    }
    static func tokens(_ v: Double) -> String {
        switch v {
        case 1e9...: return String(format: "%.1fB", v / 1e9)
        case 1e6...: return String(format: "%.1fM", v / 1e6)
        case 1e3...: return String(format: "%.1fK", v / 1e3)
        default: return String(Int(v))
        }
    }
    static func money(_ v: Double, _ currency: String?) -> String {
        let prefix: String
        switch (currency ?? "USD").uppercased() {
        case "USD": prefix = "$"; case "EUR": prefix = "€"; case "GBP": prefix = "£"
        default: prefix = (currency ?? "") + " "
        }
        return prefix + String(format: "%.2f", v)
    }
    static func weekday(_ date: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: date) else { return date }
        let o = DateFormatter(); o.dateFormat = "EEE"; return o.string(from: d)
    }
    static func todayString() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: Date())
    }
}
