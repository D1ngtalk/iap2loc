import SwiftUI

private enum LogFilter: String, CaseIterable {
    case all, errors, protocolEvents
    var title: String {
        switch self {
        case .all: return L10n.text("全部")
        case .errors: return L10n.text("异常")
        case .protocolEvents: return L10n.text("协议")
        }
    }
}

struct LogView: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @State private var lines: [LogLine] = []
    @State private var lastId = 0
    @State private var follow = true
    @State private var timer: Timer?
    @State private var query = ""
    @State private var filter = LogFilter.all
    @State private var showActions = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private var visibleLines: [LogLine] {
        lines.filter { line in
            let matchesLevel = filter == .all ||
                (filter == .errors && ["warn", "error"].contains(line.level)) ||
                (filter == .protocolEvents && ["trace", "step"].contains(line.level))
            return matchesLevel && (query.isEmpty || line.text.localizedCaseInsensitiveContains(query) ||
                                    line.level.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                controls
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if visibleLines.isEmpty { emptyState }
                            ForEach(visibleLines) { line in
                                LogEntryView(line: line)
                                    .id(line.id)
                                    .accessibilityIdentifier("log.entry.\(line.id)")
                            }
                            Color.clear.frame(height: 1).id("log.end")
                        }
                        .padding(.horizontal, AppTheme.inset)
                        .padding(.vertical, 12)
                    }
                    .accessibilityIdentifier("logs.entries")
                    .scrollDismissesKeyboard(.interactively)
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 12).onChanged { _ in
                            if follow { follow = false }
                        }
                    )
                    // The buffer stays at 800 entries. The last ID changes after count stops growing.
                    .onChange(of: visibleLines.last?.id) { _ in
                        if follow { proxy.scrollTo("log.end", anchor: .bottom) }
                    }
                    .onChange(of: follow) { enabled in
                        if enabled { proxy.scrollTo("log.end", anchor: .bottom) }
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { footerStatus; Spacer(); retentionText }
                    VStack(alignment: .leading, spacing: 6) { footerStatus; retentionText }
                }
                .font(.caption2)
                .foregroundStyle(AppTheme.secondary)
                .padding(.horizontal, AppTheme.inset)
                .padding(.vertical, 10)
                .overlay(alignment: .top) { Rectangle().fill(AppTheme.separator).frame(height: 1) }
            }
            .background(AppTheme.background)
            .navigationTitle(L10n.text("日志"))
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $query, prompt: L10n.text("搜索内容、路径或等级"))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { follow.toggle() } label: {
                        Label(follow ? L10n.text("暂停滚动") : L10n.text("恢复跟随"), systemImage: follow ? "pause" : "play")
                    }
                    .accessibilityIdentifier("logs.follow")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showActions = true } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel(L10n.text("日志操作"))
                }
            }
            .sheet(isPresented: $showActions) { logActions }
            .onAppear(perform: start)
            .onDisappear {
                timer?.invalidate()
                timer = nil
            }
        }
    }

    private var logActions: some View {
        NavigationStack {
            Form {
                Section {
                    LogExportButton {
                        Label(L10n.text("导出全部日志"), systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button(role: .destructive) {
                        lines.removeAll()
                        lastId = Log.snapshot().last?.id ?? 0
                        showActions = false
                    } label: {
                        Label(L10n.text("清空显示"), systemImage: "trash")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } header: {
                    Text(L10n.text("导出与清理"))
                } footer: {
                    Text(L10n.text("清空仅移除当前显示。导出会保留缓冲区内的完整日志，包含筛选之外的记录。"))
                }
            }
            .settingsCanvas()
            .navigationTitle(L10n.text("日志操作"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.text("完成")) { showActions = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var footerStatus: some View {
        Label(follow ? L10n.text("自动跟随最新记录") : L10n.text("已暂停滚动 · 日志仍在记录"), systemImage: follow ? "arrow.down.to.line" : "pause")
    }

    private var retentionText: some View { Text(L10n.text("最多显示 800 条")) }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                if typeSize.isAccessibilitySize {
                    levelPicker.pickerStyle(.menu)
                } else {
                    levelPicker.pickerStyle(.segmented)
                }
            }
            HStack {
                Text(L10n.text("\(visibleLines.count) / \(lines.count) 条"))
                    .font(.caption2.monospacedDigit())
                Spacer()
                Label(follow ? L10n.text("实时跟随") : L10n.text("已暂停"),
                      systemImage: follow ? "waveform" : "pause.fill")
                    .font(.caption2)
                    .foregroundStyle(follow ? AppTheme.success : AppTheme.warning)
            }
            .foregroundStyle(AppTheme.secondary)
        }
        .padding(.horizontal, AppTheme.inset)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(AppTheme.separator).frame(height: 1) }
    }

    private var levelPicker: some View {
        Picker(L10n.text("日志筛选"), selection: $filter) {
            ForEach(LogFilter.allCases, id: \.self) { filter in
                Text(filter.title).tag(filter)
            }
        }
        .accessibilityIdentifier("logs.filter")
        // Rebuild only the native picker's cached labels; the filter binding and log buffer live above it.
        .id(appLanguage.code)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "terminal").font(.largeTitle).foregroundStyle(AppTheme.cyan)
            Text(query.isEmpty && filter == .all ? L10n.text("等待新的事件") : L10n.text("没有匹配的记录"))
                .font(.headline).foregroundStyle(AppTheme.text)
            Text(L10n.text("配件连接与定位上报的真实事件将显示在这里。导出操作会保留完整缓冲日志。"))
                .font(.subheadline).foregroundStyle(AppTheme.secondary)
        }
        .padding(.vertical, 48)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func start() {
        reload()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { _ in reload() }
    }

    private func reload() {
        let fresh = Log.since(lastId)
        guard !fresh.isEmpty else { return }
        if let last = fresh.last { lastId = last.id }
        lines.append(contentsOf: fresh)
        if lines.count > 800 { lines.removeFirst(lines.count - 800) }
    }
}

private struct LogEntryView: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    let line: LogLine
    @State private var expanded = false

    private var isLong: Bool { line.text.count > 360 || line.text.filter { $0 == "\n" }.count > 5 }

    private var color: Color {
        switch line.level {
        case "error": return AppTheme.error
        case "warn": return AppTheme.warning
        case "ok": return AppTheme.success
        case "step": return AppTheme.cyan
        default: return AppTheme.secondary
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 2).fill(color.opacity(0.7)).frame(width: 2)
            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { metadata }
                    VStack(alignment: .leading, spacing: 6) { metadata }
                }
                Text(line.text)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(AppTheme.text.opacity(line.level == "trace" ? 0.72 : 0.95))
                    .lineSpacing(4)
                    .lineLimit(isLong && !expanded ? 8 : nil)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isLong {
                    Button { expanded.toggle() } label: {
                        Label(expanded ? L10n.text("收起日志") : L10n.text("展开完整日志（\(line.text.count) 字符）"),
                              systemImage: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.cyan)
                            .frame(minHeight: 44, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 14)
        }
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .bottom) { Rectangle().fill(AppTheme.separator.opacity(0.65)).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var metadata: some View {
        Text(line.timeText)
            .font(.system(.caption2, design: .monospaced))
            .foregroundStyle(AppTheme.secondary)
        Text(line.level.uppercased())
            .font(.system(.caption2, design: .monospaced).weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
    }
}
