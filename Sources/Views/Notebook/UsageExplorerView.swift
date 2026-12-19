import SwiftUI

/// Interactive Usage Explorer showing real local meetings, minutes recorded,
/// and approximate on-device token throughput across Margin's meeting library.
struct UsageExplorerView: View {
    let store: NoteStore
    let onSelectMeeting: (URL) -> Void

    @State private var snapshot: UsageSnapshot = .empty
    @State private var loading = true
    @State private var metric: UsageMetricKind = .minutes
    @State private var range: UsageDateRange = .fourteenDays
    @State private var windowOffsetDays: Int = 0
    @State private var projectFilter: UUID? = nil
    @State private var hoveredIndex: Int? = nil
    @State private var showMetricMenu = false
    @State private var showFilterMenu = false

    private static let barAccent = Color(red: 0.94, green: 0.58, blue: 0.30)

    private var windowEndDate: Date {
        Calendar.current.date(byAdding: .day, value: windowOffsetDays, to: .now) ?? .now
    }

    private var buckets: [DailyUsageBucket] {
        snapshot.dailyBuckets(endingOn: windowEndDate, dayCount: range.dayCount, projectFilter: projectFilter)
    }

    private var breakdown: [ProjectUsageRow] {
        snapshot.projectBreakdown(endingOn: windowEndDate, dayCount: range.dayCount, projectFilter: projectFilter)
    }

    private var windowRecords: [MeetingUsageRecord] {
        let cal = Calendar.current
        let endDay = cal.startOfDay(for: windowEndDate)
        guard let startDay = cal.date(byAdding: .day, value: -(range.dayCount - 1), to: endDay) else {
            return []
        }
        return snapshot.records.filter { rec in
            if let projectFilter, rec.projectID != projectFilter { return false }
            let d = cal.startOfDay(for: rec.date)
            return d >= startDay && d <= endDay
        }.sorted { $0.date > $1.date }
    }

    private var totalValue: Double {
        buckets.reduce(0) { $0 + $1.value(for: metric) }
    }

    private var averageValue: Double {
        guard !buckets.isEmpty else { return 0 }
        return totalValue / Double(buckets.count)
    }

    private var peakValue: Double {
        buckets.map { $0.value(for: metric) }.max() ?? 0
    }

    private var dateRangeLabel: String {
        guard let first = buckets.first?.dayStart, let last = buckets.last?.dayStart else {
            return range.rawValue
        }
        let cal = Calendar.current
        let fullFmt = Date.FormatStyle().month(.abbreviated).day().year()
        if cal.component(.year, from: first) == cal.component(.year, from: last) {
            let shortFmt = Date.FormatStyle().month(.abbreviated).day()
            return "\(first.formatted(shortFmt)) – \(last.formatted(fullFmt))"
        }
        return "\(first.formatted(fullFmt)) – \(last.formatted(fullFmt))"
    }

    private var activeProjectFilterName: String {
        guard let id = projectFilter, let proj = store.projects.first(where: { $0.id == id }) else {
            return "All projects"
        }
        return proj.name
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    // Header
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Usage explorer")
                                .font(.system(size: 26, weight: .bold))
                                .tracking(-0.4)
                                .foregroundStyle(Theme.ink)
                            Text("On-device meetings, recorded minutes, and estimated local token throughput across your library.")
                                .font(.system(size: 13.5))
                                .foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Button {
                            Task { await loadSnapshot() }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11, weight: .medium))
                                Text("Refresh")
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(Theme.ink)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Theme.surface, in: Capsule())
                            .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .help("Recompute local usage metrics")
                    }

                    // Controls strip (single row when wide; cleanly wraps to two rows when narrow)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            metricSegmentedControl
                            projectFilterControl
                            Spacer(minLength: 8)
                            dateRangeStepperControl
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 10) {
                                metricSegmentedControl
                                Spacer(minLength: 8)
                            }
                            HStack(spacing: 10) {
                                projectFilterControl
                                Spacer(minLength: 8)
                                dateRangeStepperControl
                            }
                        }
                    }

                    Rectangle().fill(Theme.border).frame(height: 1)

                    // Top KPI Summary Strip (Total · Average · Peak · Local cost)
                    HStack(spacing: 36) {
                        kpiBlock(label: "Total", primary: primaryNumber(totalValue), secondary: unitSuffix(totalValue))
                        kpiBlock(label: "Average / day", primary: primaryNumber(averageValue), secondary: unitSuffix(averageValue))
                        kpiBlock(label: "Peak day", primary: primaryNumber(peakValue), secondary: unitSuffix(peakValue))
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text("Cloud API cost")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.muted)
                            HStack(alignment: .firstTextBaseline, spacing: 3) {
                                Text("$0.00")
                                    .font(.system(size: 19, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(Theme.ink)
                                Text("local")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Theme.live)
                            }
                        }
                    }

                    // Interactive Bar Chart
                    usageBarChart
                        .frame(height: 230)

                    // Legend pill
                    HStack(spacing: 6) {
                        Spacer()
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Self.barAccent)
                            .frame(width: 8, height: 8)
                        Text(metric.rawValue)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.muted)
                        Spacer()
                    }
                    .padding(.top, -10)

                    // Usage breakdown section
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Usage breakdown")
                                .font(.system(size: 17, weight: .semibold))
                                .tracking(-0.2)
                                .foregroundStyle(Theme.ink)
                            Text("Breakdown by project for your current selection.")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.muted)
                        }

                        VStack(spacing: 0) {
                            // Header row
                            HStack(spacing: 12) {
                                Text("Project")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text("Meetings")
                                    .frame(width: 84, alignment: .trailing)
                                Text("Minutes")
                                    .frame(width: 96, alignment: .trailing)
                                Text("Approx. tokens")
                                    .frame(width: 112, alignment: .trailing)
                                Text("Cost")
                                    .frame(width: 66, alignment: .trailing)
                            }
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .background(Theme.surface.opacity(0.6))

                            if breakdown.isEmpty {
                                Text(loading ? "Scanning local meetings…" : "No meetings recorded in this date window.")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Theme.subtle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(16)
                            } else {
                                ForEach(breakdown) { row in
                                    Rectangle().fill(Theme.border).frame(height: 1)
                                    HStack(spacing: 12) {
                                        HStack(spacing: 8) {
                                            RoundedRectangle(cornerRadius: 2)
                                                .fill(Self.barAccent)
                                                .frame(width: 7, height: 7)
                                            Text(row.name)
                                                .font(.system(size: 13, weight: .medium))
                                                .foregroundStyle(Theme.ink)
                                                .lineLimit(1)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)

                                        Text("\(row.meetings)")
                                            .font(.system(size: 12.5, design: .monospaced))
                                            .foregroundStyle(Theme.ink)
                                            .frame(width: 84, alignment: .trailing)

                                        Text(formatMinutes(row.minutes))
                                            .font(.system(size: 12.5, design: .monospaced))
                                            .foregroundStyle(Theme.ink)
                                            .frame(width: 96, alignment: .trailing)

                                        Text(formatTokens(row.approxTokens))
                                            .font(.system(size: 12.5, design: .monospaced))
                                            .foregroundStyle(Theme.ink)
                                            .frame(width: 112, alignment: .trailing)

                                        Text("$0.00")
                                            .font(.system(size: 12.5, design: .monospaced))
                                            .foregroundStyle(Theme.subtle)
                                            .frame(width: 66, alignment: .trailing)
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 12)
                                }
                            }
                        }
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.border, lineWidth: 1))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    // Recent meetings quick-jump list
                    if !windowRecords.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Meetings in window")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Theme.ink)

                            VStack(spacing: 0) {
                                ForEach(Array(windowRecords.prefix(8).enumerated()), id: \.element.id) { idx, rec in
                                    if idx > 0 {
                                        Rectangle().fill(Theme.border).frame(height: 1)
                                    }
                                    Button {
                                        onSelectMeeting(rec.id)
                                    } label: {
                                        HStack(spacing: 12) {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(rec.title)
                                                    .font(.system(size: 13, weight: .medium))
                                                    .foregroundStyle(Theme.ink)
                                                    .lineLimit(1)
                                                Text("\(rec.projectName) · \(rec.date.formatted(date: .abbreviated, time: .shortened))")
                                                    .font(.system(size: 11.5))
                                                    .foregroundStyle(Theme.subtle)
                                            }
                                            Spacer()
                                            if rec.audioSeconds > 0 {
                                                Text(AudioPlayerController.formatTime(rec.audioSeconds))
                                                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                                    .foregroundStyle(Theme.muted)
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 3)
                                                    .background(Theme.surface, in: Capsule())
                                            }
                                            Text("\(formatTokens(rec.approxTokens)) tok")
                                                .font(.system(size: 11.5, design: .monospaced))
                                                .foregroundStyle(Theme.subtle)
                                                .frame(width: 78, alignment: .trailing)
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 10)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.border, lineWidth: 1))
                        }
                    }
                }
                .frame(maxWidth: 820, alignment: .leading)
                .padding(.horizontal, 36)
                .padding(.top, 26)
                .padding(.bottom, 48)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .softTopScrollEdgeEffect()
            .task(id: store.folders.count) {
                await loadSnapshot()
            }
    }

    // MARK: - Controls Strip Subviews

    private var metricSegmentedControl: some View {
        HStack(spacing: 2) {
            ForEach(UsageMetricKind.allCases) { kind in
                let selected = metric == kind
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        metric = kind
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: kind.icon)
                            .font(.system(size: 10.5, weight: .medium))
                        Text(kind.shortLabel)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(selected ? Theme.obsidianFg : Theme.muted)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(selected ? Theme.obsidian : .clear, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
            }
        }
        .padding(3)
        .background(Theme.surface, in: Capsule())
        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
        .fixedSize()
    }

    private var projectFilterControl: some View {
        Button { showFilterMenu.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 11, weight: .medium))
                Text(activeProjectFilterName)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(projectFilter == nil ? Theme.muted : Theme.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 6.5)
            .frame(maxWidth: 168)
            .background(Theme.card, in: Capsule())
            .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .popover(isPresented: $showFilterMenu, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                MenuRow(
                    icon: "tray",
                    title: "All projects",
                    trailingIcon: projectFilter == nil ? "checkmark" : nil
                ) {
                    projectFilter = nil
                    showFilterMenu = false
                }
                ForEach(store.projects) { project in
                    MenuRow(
                        icon: project.resolvedIcon(active: projectFilter == project.id),
                        title: project.name,
                        iconColor: project.resolvedColor,
                        trailingIcon: projectFilter == project.id ? "checkmark" : nil
                    ) {
                        projectFilter = project.id
                        showFilterMenu = false
                    }
                }
            }
            .padding(7)
            .frame(width: 220)
            .background(Theme.card)
        }
    }

    private var dateRangeStepperControl: some View {
        HStack(spacing: 4) {
            Button {
                windowOffsetDays -= range.dayCount
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 26, height: 26)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Previous \(range.rawValue)")

            Button { showMetricMenu.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "calendar")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.muted)
                    Text(dateRangeLabel)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5.5)
                .background(Theme.card, in: Capsule())
                .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .popover(isPresented: $showMetricMenu, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(UsageDateRange.allCases) { r in
                        MenuRow(
                            icon: "calendar",
                            title: "Last \(r.rawValue)",
                            trailingIcon: range == r ? "checkmark" : nil
                        ) {
                            range = r
                            windowOffsetDays = 0
                            showMetricMenu = false
                        }
                    }
                }
                .padding(7)
                .frame(width: 185)
                .background(Theme.card)
            }

            Button {
                windowOffsetDays = min(0, windowOffsetDays + range.dayCount)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(windowOffsetDays < 0 ? Theme.muted : Theme.subtle.opacity(0.4))
                    .frame(width: 26, height: 26)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(windowOffsetDays >= 0)
            .help("Next \(range.rawValue)")
        }
        .fixedSize()
    }

    // MARK: - Interactive Bar Chart

    private var usageBarChart: some View {
        let data = buckets
        let rawMax = data.map { $0.value(for: metric) }.max() ?? 0
        let ceiling = niceCeiling(for: rawMax, metric: metric)
        let ticks: [Double] = [ceiling, ceiling * 0.75, ceiling * 0.5, ceiling * 0.25, 0]

        return GeometryReader { geo in
            let yAxisWidth: CGFloat = 54
            let bottomLabelHeight: CGFloat = 24
            let plotWidth = max(1, geo.size.width - yAxisWidth)
            let plotHeight = max(1, geo.size.height - bottomLabelHeight)
            let count = max(1, data.count)
            let slotWidth = plotWidth / CGFloat(count)
            let barWidth = max(6, min(36, slotWidth * 0.62))

            ZStack(alignment: .topLeading) {
                // Horizontal gridlines & Y-axis labels
                ForEach(Array(ticks.enumerated()), id: \.offset) { idx, tick in
                    let y = plotHeight * CGFloat(idx) / CGFloat(ticks.count - 1)
                    HStack(spacing: 8) {
                        Text(formatAxisTick(tick))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(Theme.subtle)
                            .frame(width: yAxisWidth - 10, alignment: .trailing)
                        Rectangle()
                            .fill(Theme.border.opacity(0.75))
                            .frame(height: 1)
                    }
                    .position(x: geo.size.width / 2, y: y)
                }

                // Hover column band + bars
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(Array(data.enumerated()), id: \.element.id) { idx, bucket in
                        let val = bucket.value(for: metric)
                        let frac = ceiling > 0 ? min(1, max(0, val / ceiling)) : 0
                        let barH = val > 0 ? max(4, plotHeight * CGFloat(frac)) : 0
                        let isHovered = hoveredIndex == idx

                        ZStack(alignment: .bottom) {
                            Rectangle()
                                .fill(isHovered ? Theme.hover.opacity(1.8) : Color.clear)
                                .frame(width: slotWidth, height: plotHeight)

                            if barH > 0 {
                                UnevenRoundedRectangle(
                                    topLeadingRadius: 5,
                                    bottomLeadingRadius: 0,
                                    bottomTrailingRadius: 0,
                                    topTrailingRadius: 5
                                )
                                .fill(Self.barAccent.opacity(isHovered ? 1.0 : 0.88))
                                .frame(width: barWidth, height: barH)
                            }
                        }
                        .frame(width: slotWidth, height: plotHeight)
                        .contentShape(Rectangle())
                        .onHover { hovering in
                            hoveredIndex = hovering ? idx : (hoveredIndex == idx ? nil : hoveredIndex)
                        }
                    }
                }
                .offset(x: yAxisWidth)

                // X-axis date labels (evenly spaced ~6 ticks)
                let strideStep = max(1, count / 6)
                ForEach(Array(data.enumerated()), id: \.element.id) { idx, bucket in
                    if idx == 0 || idx == count - 1 || idx % strideStep == 0 {
                        let x = yAxisWidth + (CGFloat(idx) + 0.5) * slotWidth
                        Text(bucket.dayStart.formatted(.dateTime.day().month(.abbreviated)))
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.subtle)
                            .fixedSize()
                            .position(x: min(max(yAxisWidth + 24, x), geo.size.width - 24), y: plotHeight + 14)
                    }
                }

                // Floating hover tooltip card
                if let idx = hoveredIndex, data.indices.contains(idx) {
                    let bucket = data[idx]
                    let anchorX = yAxisWidth + (CGFloat(idx) + 0.5) * slotWidth
                    let placeLeft = anchorX > geo.size.width * 0.65
                    let tooltipX = placeLeft ? max(yAxisWidth + 96, anchorX - 96) : min(geo.size.width - 96, anchorX + 96)

                    HStack(spacing: 8) {
                        Capsule()
                            .fill(Self.barAccent)
                            .frame(width: 3, height: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(bucket.dayStart.formatted(.dateTime.day().month(.abbreviated).year(.twoDigits)))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                            HStack(spacing: 6) {
                                Text(metric.rawValue)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.muted)
                                Text(formatTooltipValue(bucket.value(for: metric)))
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(Theme.ink)
                            }
                        }
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.borderStrong, lineWidth: 1))
                    .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
                    .position(x: tooltipX, y: max(36, plotHeight * 0.32))
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
        }
    }

    // MARK: - Helpers & Formatting

    private func kpiBlock(label: String, primary: String, secondary: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.muted)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(primary)
                    .font(.system(size: 20, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.ink)
                if !secondary.isEmpty {
                    Text(secondary)
                        .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.subtle)
                }
            }
            .monospacedDigit()
        }
    }

    private func loadSnapshot() async {
        loading = true
        let projectLookup = Dictionary(store.projects.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let inputs: [UsageMetricsService.MeetingInput] = store.folders.map { url in
            let projID = store.details[url]?.project
            let projName = projID.flatMap { projectLookup[$0] } ?? "Unfiled"
            let chars = store.details[url]?.writing.count ?? 0
            return UsageMetricsService.MeetingInput(
                folder: url,
                title: store.title(url),
                date: store.date(url),
                projectID: projID,
                projectName: projName,
                notesCharCount: chars
            )
        }
        let result = await Task.detached(priority: .userInitiated) {
            UsageMetricsService.collect(inputs: inputs)
        }.value
        snapshot = result
        loading = false
    }

    private func niceCeiling(for rawMax: Double, metric: UsageMetricKind) -> Double {
        guard rawMax > 0 else {
            switch metric {
            case .minutes: return 10
            case .meetings: return 4
            case .tokens: return 1000
            }
        }
        switch metric {
        case .meetings:
            return max(4, ceil(rawMax / 2) * 2)
        case .minutes:
            if rawMax <= 5 { return 5 }
            if rawMax <= 10 { return 10 }
            if rawMax <= 30 { return ceil(rawMax / 5) * 5 }
            return ceil(rawMax / 15) * 15
        case .tokens:
            if rawMax <= 1000 { return 1000 }
            let magnitude = pow(10.0, floor(log10(rawMax)))
            return ceil(rawMax / magnitude) * magnitude
        }
    }

    private func primaryNumber(_ value: Double) -> String {
        switch metric {
        case .minutes:
            return String(format: "%.1f", value)
        case .meetings:
            return value == floor(value) ? "\(Int(value))" : String(format: "%.1f", value)
        case .tokens:
            return formatTokens(Int(value.rounded()))
        }
    }

    private func unitSuffix(_ value: Double) -> String {
        switch metric {
        case .minutes: return " min"
        case .meetings: return value == 1 ? " note" : " notes"
        case .tokens: return " tok"
        }
    }

    private func formatAxisTick(_ tick: Double) -> String {
        switch metric {
        case .minutes:
            return tick >= 10 ? "\(Int(tick.rounded()))m" : String(format: "%.1fm", tick)
        case .meetings:
            return "\(Int(tick.rounded()))"
        case .tokens:
            return formatTokens(Int(tick.rounded()))
        }
    }

    private func formatTooltipValue(_ value: Double) -> String {
        switch metric {
        case .minutes:
            return formatMinutes(value)
        case .meetings:
            return "\(Int(value.rounded()))"
        case .tokens:
            return "\(formatTokens(Int(value.rounded()))) tok"
        }
    }

    private func formatMinutes(_ mins: Double) -> String {
        if mins >= 60 {
            let h = Int(mins) / 60
            let m = Int(mins) % 60
            return "\(h)h \(m)m"
        }
        return String(format: "%.1f min", mins)
    }

    private func formatTokens(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.2fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1fk", Double(count) / 1_000.0)
        }
        return "\(count)"
    }
}
