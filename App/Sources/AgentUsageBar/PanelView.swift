import SwiftUI
import Charts

struct PanelView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var updater: UpdateManager

    private var selected: Provider? {
        let ready = store.tabProviders
        if let id = store.selectedId, let p = ready.first(where: { $0.id == id }) { return p }
        return store.readyProviders.first(where: { $0.id == store.topProviderId }) ?? ready.first(where: { $0.id == store.topProviderId }) ?? ready.first
    }

    var body: some View {
        Group {
            if store.showingSettings { SettingsView() } else { main }
        }
        .padding(16)
        .frame(width: 380)
    }

    private var main: some View {
        VStack(alignment: .leading, spacing: 14) {
            let tabs = store.tabProviders
            if store.providers.isEmpty {
                HStack(alignment: .top) {
                    Text("No usage data yet.\nCollectors write JSON to\n\(Store.usageDir.path)")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    GearButton(size: 24, radius: 7) { store.showingSettings = true }
                }
            } else if store.allBarsHidden {
                // Every bar is switched off in Settings: say so, don't show sign-in help.
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("All usage bars are hidden.").font(.callout).foregroundStyle(.secondary)
                        Button("Open Settings") { store.showingSettings = true }
                    }
                    Spacer()
                    GearButton(size: 24, radius: 7) { store.showingSettings = true }
                }
            } else {
                if tabs.count > 1 {
                    HStack(spacing: 6) {
                        ProviderSwitcher(selected: selected?.id)
                        GearButton(size: 32, radius: 9) { store.showingSettings = true }
                    }
                }
                if let p = selected {
                    ProviderSection(provider: p, showGear: tabs.count <= 1).id(p.id)
                } else {
                    // Nothing ready: show every provider's sign-in help.
                    ForEach(Array(store.visibleProviders.enumerated()), id: \.element.id) { i, p in
                        ProviderSection(provider: p, showGear: i == 0).id(p.id)
                    }
                }
            }
            if updater.bannerVisible { UpdateBanner() }
            Divider()
            HStack {
                Text("v\(updater.current)").font(.caption).foregroundStyle(.tertiary)
                Spacer()
                Button { store.refresh(force: true) } label: {
                    if store.refreshing { ProgressView().controlSize(.small) } else { Text("Refresh") }
                }
                .disabled(store.refreshing)
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
    }
}

/// Quiet rounded icon button used for the cog and the Settings back chevron.
struct GearButton: View {
    var symbol = "gearshape"
    let size: CGFloat
    let radius: CGFloat
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size > 28 ? 14 : 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .background(Color.primary.opacity(hover ? 0.12 : 0.06), in: RoundedRectangle(cornerRadius: radius))
                .contentShape(RoundedRectangle(cornerRadius: radius))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(symbol == "gearshape" ? "Settings" : "Back")
    }
}

struct ProviderSwitcher: View {
    let selected: String?
    @EnvironmentObject var store: Store

    var body: some View {
        HStack(spacing: 6) {
            ForEach(store.tabProviders) { p in
                let on = p.id == selected
                let pct = p.sessionPercent(now: store.now)   // same number as the menu bar
                let hot = p.isAlarming(now: store.now)   // red: session >= 90% or weekly used up (same rule as the menu bar)
                Button { store.selectedId = p.id } label: {
                    HStack(spacing: 5) {
                        ProviderIcon.image(for: p.id, fallback: "sparkles").frame(width: 14, height: 14)
                        if p.ready == false {
                            Text("–").font(.subheadline).foregroundStyle(.secondary)
                        } else if let pct {
                            Text("\(Int((pct * 100).rounded()))%").font(.subheadline.monospacedDigit())
                                .foregroundStyle(hot ? Color.red : (on ? Color.primary : Color.secondary))
                        } else if p.isStale(now: store.now) {
                            Text("–").font(.subheadline).foregroundStyle(.secondary)   // stale and already reset: unknown
                        }
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                    .background(on ? Color.primary.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help(p.displayName)
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
    }
}

struct ProviderSection: View {
    let provider: Provider
    /// Show the subtle cog at the trailing edge (when there is no switcher row to hold it).
    var showGear = false
    @EnvironmentObject var store: Store

    var body: some View {
        // TimelineView re-evaluates every 30s so countdowns stay live while open.
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            content(now: ctx.date)
        }
    }

    private var notReadyText: String {
        for t in [provider.authHelpText, provider.usageStatusText] {
            if let t, !t.trimmingCharacters(in: .whitespaces).isEmpty { return t }
        }
        return "Couldn't read usage yet. Press Refresh; if it persists, run the collector with --print in Terminal to see why."
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                ProviderIcon.image(for: provider.id, fallback: "sparkles")
                    .frame(width: 16, height: 16)
                Text(provider.displayName).font(.headline)
                Spacer()
                if !provider.plan.isEmpty {
                    Text(provider.plan).font(.caption).foregroundStyle(.secondary)
                }
                if showGear { GearButton(size: 24, radius: 7) { store.showingSettings = true } }
            }

            if let banner = Provider.banner(provider, notReady: notReadyText, now: store.now) {
                Note(text: banner.text, tint: banner.tint == .red ? .red : banner.tint == .orange ? .orange : .secondary)
            }

            if let b = provider.balance, let remaining = b.remaining {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Balance").font(.subheadline)
                        Spacer()
                        Text(Fmt.money(remaining, b.currency))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(b.alarming ? Color.red : Color.primary)
                    }
                    if let ratio = b.ratio {
                        Meter(value: ratio, alarming: b.alarming)
                        if let funded = b.funded, funded > 0 {
                            Text(Fmt.money(b.spent ?? 0, b.currency) + " spent of " + Fmt.money(funded, b.currency) + " funded" + (b.estimated == true ? " · estimated" : ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            let mainWindows = provider.panelRows(now: now)
            if let heading = provider.mainPoolHeading, !mainWindows.isEmpty {
                Text(heading).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 2)
            }
            ForEach(mainWindows, id: \.0.id) { w, pct in
                LimitRow(window: w, percent: pct, now: now, projection: pct.flatMap { store.projection(provider: provider.id, window: w, percent: $0, now: now) },
                         prediction: pct.flatMap { store.predictionNote(window: w, percent: $0, now: now) })
            }
            ForEach(provider.panelGroups(now: now), id: \.name) { group in
                VStack(alignment: .leading, spacing: 8) {
                    Text(group.name).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 2)
                    ForEach(group.windows, id: \.0.id) { w, pct in
                        LimitRow(window: w, percent: pct, now: now, projection: pct.flatMap { store.projection(provider: provider.id, window: w, percent: $0, now: now) },
                                 prediction: pct.flatMap { store.predictionNote(window: w, percent: $0, now: now) })
                    }
                }
            }

            if let days = provider.recentDays, days.contains(where: { ($0.messageCount ?? 0) > 0 }) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Tokens, last 7 days").font(.caption).foregroundStyle(.secondary)
                    Chart(days) { d in
                        BarMark(x: .value("Day", d.id), y: .value("Tokens", d.messageCount ?? 0))
                            .foregroundStyle(d.date == Fmt.todayString() ? Color.accentColor : Color.accentColor.opacity(0.45))
                            .cornerRadius(2)
                    }
                    .chartXAxis {
                        AxisMarks(values: days.map(\.id)) { v in
                            AxisValueLabel {
                                if let s = v.as(String.self) { Text(s == Fmt.todayString() ? "Today" : Fmt.weekday(s)).font(.system(size: 9)) }
                            }
                        }
                    }
                    .chartYAxis { AxisMarks(position: .leading) { v in
                        AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.tokens(d)).font(.system(size: 9)) } }
                    } }
                    .frame(height: 90)
                    if provider.hasPromptStats != false, let tp = provider.todayPrompts {
                        Text("Today: \(Fmt.tokens(provider.todayTotalTokens ?? 0)) tokens · \(Int(tp)) prompts · \(Int(provider.todaySessions ?? 0)) sessions")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            let models = provider.topModels
            if !models.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Top models").font(.caption).foregroundStyle(.secondary)
                    ForEach(models, id: \.name) { m in
                        HStack {
                            Text(m.name).font(.callout)
                            Spacer()
                            Text(Fmt.tokens(m.bucket.total)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        .help("In \(Fmt.tokens(m.bucket.inputTokens ?? 0)) · out \(Fmt.tokens(m.bucket.outputTokens ?? 0)) · cache read \(Fmt.tokens(m.bucket.cacheReadInputTokens ?? 0)) · cache write \(Fmt.tokens(m.bucket.cacheCreationInputTokens ?? 0))")
                    }
                }
            }
        }
    }
}

struct LimitRow: View {
    let window: LimitWindow
    let percent: Double?   // nil: stale and rolled over, unknown
    let now: Date
    /// Weekly pace, when this bar has one; drawn inside the meter and on the reset row (no extra height).
    var projection: Projection.Result?
    /// Shown in the pace's place while the week is too young to predict.
    var prediction: String?

    var body: some View {
        let alarming = (percent ?? 0) >= 0.9
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(window.displayTitle).font(.subheadline)
                Spacer()
                if let percent {
                    Text("\(Int((percent * 100).rounded()))%")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(alarming ? Color.red : Color.primary)
                } else {
                    Text("–").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Meter(value: min(1, percent ?? 0), alarming: alarming, projected: percent == nil ? nil : projection?.projected)
            if percent == nil {
                EmptyView()
            } else if let r = window.resetDate, r > now {
                HStack {
                    Text("Resets in " + Fmt.duration(r.timeIntervalSince(now)))
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).fixedSize()
                    Spacer()
                    if let pr = projection {
                        Text(Projection.label(pr, now: now)).font(.caption)
                            .foregroundStyle(pr.over ? Color.orange : Color.secondary)
                    } else if let prediction {
                        Text(prediction).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            } else if window.isGrouped, (window.resetsAt ?? "").isEmpty, percent == 0 {
                Text("Not used yet").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct Meter: View {
    let value: Double
    let alarming: Bool
    /// Projected fraction at reset (unclamped); draws a ghost continuation from `value` and a tick.
    var projected: Double?
    @Environment(\.colorScheme) var scheme
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                if let pj = projected, pj > value {
                    Capsule().fill(pj > 1.0 ? Color.orange.opacity(scheme == .dark ? 0.58 : 0.45)
                                       : (alarming ? Color.red : Color.accentColor).opacity(scheme == .dark ? 0.34 : 0.28))
                        .frame(width: g.size.width * min(1, pj))
                }
                Capsule().fill(alarming ? Color.red : Color.accentColor)
                    .frame(width: max(value > 0 ? 4 : 0, g.size.width * value))
                if let pj = projected, pj > value, pj < 0.99 {
                    RoundedRectangle(cornerRadius: 0.75).fill(Color.primary.opacity(0.45))
                        .frame(width: 1.5, height: 8)
                        .offset(x: g.size.width * pj - 0.75)
                }
            }
        }
        .frame(height: 6)
    }
}

struct Note: View {
    let text: String
    let tint: Color
    var body: some View {
        Text(text).font(.caption).foregroundStyle(tint == .secondary ? Color.secondary : tint)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
    }
}
