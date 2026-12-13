import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @EnvironmentObject private var model: AppModel

    @State private var showImporter = false
    @State private var showOnboarding = false
    @State private var showHelp = false
    @State private var showDiagnostics = false
    @State private var randomizeIdentity = true
    @State private var advanced = false
    @State private var importMessage: String?
    @State private var confirmDelete = false
    @State private var showDisclaimer = false

    var body: some View {
        NavigationStack {
            // A native grouped list instead of stacked custom cards: section headers, row insets and
            // separators all follow the system. Version and usage information live at the bottom.
            List {

                Section(L10n.text("配件")) {
                    NavigationLink {
                        SettingsDetailForm(model: model) { identitySection }.navigationTitle(L10n.text("配件身份"))
                    } label: {
                        SettingsLinkLabel(title: L10n.text("配件身份"), detail: L10n.text("\(model.profile.name) · 序列号与轮换策略"), symbol: "cpu")
                    }
                    .accessibilityIdentifier("settings.identity")

                    NavigationLink {
                        SettingsDetailForm(model: model) { mfiSection; identityRemovalSection }.navigationTitle(L10n.text("MFi 身份"))
                    } label: {
                        SettingsLinkLabel(title: L10n.text("MFi 身份"), detail: L10n.text("私钥、证书与匹配检查"), symbol: "checkmark.shield",
                                          status: mfiStatus, statusColor: mfiColor)
                    }
                    .accessibilityIdentifier("settings.mfi")
                }

                Section(L10n.text("运行")) {
                    NavigationLink {
                        SettingsDetailForm(model: model) { endpointSection }.navigationTitle(L10n.text("虚拟配件端点"))
                    } label: {
                        SettingsLinkLabel(title: L10n.text("虚拟配件端点"), detail: L10n.text("接口校验、探测与诊断"), symbol: "cable.connector",
                                          status: model.endpointAvailable ? L10n.text("可用") : L10n.text("不可用"),
                                          statusColor: model.endpointAvailable ? AppTheme.success : AppTheme.warning)
                    }
                    .accessibilityIdentifier("settings.endpoint")

                    NavigationLink {
                        RuntimeSettings(settings: model.settings).navigationTitle(L10n.text("运行偏好"))
                    } label: {
                        SettingsLinkLabel(title: L10n.text("运行偏好"), detail: L10n.text("后台保活、日志与默认周期"), symbol: "slider.horizontal.3")
                    }
                    .accessibilityIdentifier("settings.runtime")
                }

                Section(L10n.text("配置")) {
                    NavigationLink { ConfigTransferView(model: model) } label: {
                        SettingsLinkLabel(title: L10n.text("配置文件"), detail: L10n.text("导入或导出桌面版兼容 JSON"), symbol: "doc.badge.gearshape")
                    }
                    .accessibilityIdentifier("settings.config")
                }

                Section(L10n.text("外观")) {
                    NavigationLink {
                        AppearanceSettings(settings: model.settings)
                    } label: {
                        SettingsLinkLabel(title: L10n.text("外观"), detail: model.settings.appearance.title, symbol: "circle.lefthalf.filled")
                    }
                    .accessibilityIdentifier("settings.appearance")
                    NavigationLink { LanguageSettings() } label: {
                        SettingsLinkLabel(title: L10n.text("语言"), detail: appLanguage.selection.title,
                                          symbol: "globe")
                    }
                    .accessibilityIdentifier("settings.language")
                }

                Section(L10n.text("支持")) {
                    Button { showOnboarding = true } label: {
                        SettingsLinkLabel(title: L10n.text("新手引导"), detail: L10n.text("从导入身份到验证定位"), symbol: "sparkles")
                    }
                    .accessibilityIdentifier("settings.onboarding")
                    Button { showHelp = true } label: {
                        SettingsLinkLabel(title: L10n.text("使用说明"), detail: L10n.text("连接流程与常见问题"), symbol: "book")
                    }
                    LogExportButton {
                        SettingsLinkLabel(title: L10n.text("导出日志"), detail: L10n.text("分享完整事件记录"), symbol: "square.and.arrow.up")
                    }
                    .id(appLanguage.code)
                    .accessibilityIdentifier("settings.exportLogs")
                }
                Section {
                    BrandFooter(onDisclaimer: { showDisclaimer = true })
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(AppTheme.background)
            .buttonStyle(.plain)
            .navigationTitle(L10n.text("设置"))
            .navigationBarTitleDisplayMode(.large)
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.data, .item],
                          allowsMultipleSelection: true) { result in
                switch result {
                case let .success(urls):
                    let outcome = model.identity.importFiles(urls)
                    var parts: [String] = []
                    if outcome.keyImported { parts.append(L10n.text("私钥已导入")) }
                    if outcome.certificateImported { parts.append(L10n.text("证书已导入")) }
                    parts.append(contentsOf: outcome.problems)
                    importMessage = parts.isEmpty ? L10n.text("没有可导入的文件") : parts.joined(separator: "\n")
                    if outcome.keyImported || outcome.certificateImported {
                        model.applyImportedIdentity()
                    }
                    model.showToast(importMessage ?? L10n.text("导入完成"))
                case let .failure(error):
                    importMessage = error.localizedDescription
                }
            }
            .sheet(isPresented: $showOnboarding) {
                OnboardingView(onFinish: {
                    model.settings.onboardingDone = true
                    showOnboarding = false
                })
            }
            .sheet(isPresented: $showHelp) { HelpView() }
            .sheet(isPresented: $showDisclaimer) {
                DisclaimerView { model.settings.disclaimerReadDigest = DisclaimerDocument.revision }
            }
            .sheet(isPresented: $showDiagnostics) {
                NavigationStack {
                    ScrollView {
                        Text(model.endpointDiagnostics)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                    .background(AppTheme.background)
                    .navigationTitle(L10n.text("端点诊断"))
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(L10n.text("关闭")) { showDiagnostics = false }
                        }
                    }
                }
            }
            .onAppear(perform: sync)
            .confirmationDialog(L10n.text("删除已导入的 MFi 身份？"), isPresented: $confirmDelete, titleVisibility: .visible) {
                Button(L10n.text("删除私钥与证书"), role: .destructive) {
                    model.identity.delete()
                    importMessage = L10n.text("已删除导入的私钥与证书")
                    model.showToast(L10n.text("已删除 MFi 身份"))
                }
            } message: {
                Text(model.identity.hasProvisionedIdentity ? L10n.text("删除后将恢复使用内置身份，也可以随时重新导入。")
                     : L10n.text("删除后，新建会话将无法进行 MFi 认证。你可以随时重新导入。"))
            }
        }
    }

    /// Settings live on a `let` property of the model, so bindings are built explicitly.
    private func setting<T>(_ keyPath: ReferenceWritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(
            get: { model.settings[keyPath: keyPath] },
            set: { model.settings[keyPath: keyPath] = $0 }
        )
    }

    private func sync() {
        randomizeIdentity = model.config.randomizeIdentity
        model.refreshIdentity()
    }

    // MARK: - Identity

    private var mfiStatus: String {
        if model.identity.usingProvisioned && model.identity.hasValidCredentials() { return L10n.text("使用内置身份") }
        if model.identity.report?.keyMatchesCertificate == false { return L10n.text("不匹配") }
        if model.identity.reportError != nil { return L10n.text("需检查") }
        if model.identity.report?.keyMatchesCertificate == true { return L10n.text("已匹配") }
        if model.identity.isComplete { return L10n.text("文件齐全") }
        return model.identity.hasKey || model.identity.hasCertificate ? L10n.text("待补全") : L10n.text("待导入")
    }

    private var mfiColor: Color {
        if model.identity.report?.keyMatchesCertificate == false || model.identity.reportError != nil { return AppTheme.error }
        return model.identity.report?.keyMatchesCertificate == true ? AppTheme.success : AppTheme.warning
    }

    @ViewBuilder private var identitySection: some View {
        Section {
            ValueRow(label: L10n.text("序列号"), value: model.profile.serial, mono: true)
            ValueRow(label: L10n.text("名称"), value: model.profile.name)
            ValueRow(label: L10n.text("型号"), value: model.profile.model)
            ValueRow(label: L10n.text("厂商"), value: model.profile.manufacturer)

        } header: {
            Text(L10n.text("当前配件"))
        }
        .listRowBackground(AppTheme.surface)
        Section {
            Toggle(L10n.text("每次启动更换配件身份"), isOn: $randomizeIdentity)
                .onChange(of: randomizeIdentity) { value in
                    model.config.update(randomizeIdentity: value)
                }

            Button {
                model.rotateIdentity()
            } label: {
                Label(L10n.text("立即更换配件身份"), systemImage: "arrow.triangle.2.circlepath")
            }
        } header: {
            Text(L10n.text("身份轮换"))
        } footer: {
            Text(L10n.text("iOS 会按配件记住上次的位置，换一个序列号能避免它沿用旧定位。定位启动期间更换身份会自动重建连接。iOS 只创建虚拟端点，不声明蓝牙地址。"))
        }
        .listRowBackground(AppTheme.surface)
    }

    // MARK: - MFi

    @ViewBuilder private var mfiSection: some View {
        if model.identity.usingProvisioned {
            Section {
                LabeledContent(L10n.text("当前身份"), value: L10n.text("使用内置身份"))
                if let description = model.identity.provisionedDescription {
                    Text(description).font(.subheadline).foregroundStyle(AppTheme.secondary)
                }
            }
            .font(.subheadline)
        }
        Section {
            HStack {
                Text(L10n.text("认证材料"))
                Spacer()
                StatusPill(text: mfiStatus, color: mfiColor, font: .subheadline.weight(.medium))
            }
            ValueRow(label: L10n.text("私钥文件"), value: model.identity.hasKey ? L10n.text("已导入") : L10n.text("未导入"))
            ValueRow(label: L10n.text("证书文件"), value: model.identity.hasCertificate ? L10n.text("已导入") : L10n.text("未导入"))
            if let warning = model.identity.warning {
                Text(warning)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.warning)
            }

            if let report = model.identity.report {
                ValueRow(label: L10n.text("密钥"), value: "P-256 · \(report.keyBits) bit", mono: true)
                ValueRow(label: L10n.text("证书"), value: L10n.text("\(report.certificates.count) 张"))
                HStack {
                    Text(L10n.text("私钥匹配")).foregroundStyle(AppTheme.secondary)
                    Spacer()
                    StatusPill(text: matchText(report.keyMatchesCertificate), color: mfiColor,
                               font: .subheadline.weight(.medium))
                }
                ForEach(report.certificates.indices, id: \.self) { index in
                    let info = report.certificates[index]
                    DisclosureGroup {
                        Text(info.subject).font(.system(.subheadline, design: .monospaced))
                            .textSelection(.enabled)
                        Text(L10n.text("签发者 \(info.issuer)"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text(validityText(info))
                            .font(.subheadline)
                            .foregroundStyle(info.isValid() ? Color.secondary : Color.red)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(L10n.text("证书 \(index + 1)")).font(.subheadline.weight(.medium))
                            Text(info.subject).font(.subheadline).foregroundStyle(AppTheme.secondary).lineLimit(2)
                        }
                    }
                }
            } else if let error = model.identity.reportError {
                Text(error).font(.subheadline).foregroundStyle(.red)
            }

            Button {
                showImporter = true
            } label: {
                Label(L10n.text("导入私钥与证书"), systemImage: "square.and.arrow.down")
            }
            .accessibilityIdentifier("settings.importIdentity")

            if let importMessage {
                Text(importMessage)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(L10n.text("MFi 身份"))
        } footer: {
            Text(L10n.text("选择 identity.pk8（私钥）与 certificate.p7b（证书链），或放入「文件」App → 我的 iPhone → iap2loc → identity。材料仅保存在本机，需使用合法取得的身份。"))
                .font(.subheadline)
        }
        .font(.subheadline)
        .listRowBackground(AppTheme.surface)
    }

    @ViewBuilder private var identityRemovalSection: some View {
        if model.identity.hasKey || model.identity.hasCertificate {
            Section {
                Button(role: .destructive) { confirmDelete = true } label: {
                    Label(L10n.text("删除已导入的身份"), systemImage: "trash")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.error)
                }
            } header: {
                Text(L10n.text("移除材料"))
            } footer: {
                Text(L10n.text("删除本机保存的导入文件，之后可重新导入。"))
                    .font(.subheadline)
            }
            .listRowBackground(AppTheme.error.opacity(0.07))
        }
    }

    private func matchText(_ value: Bool?) -> String {
        switch value {
        case .some(true): return L10n.text("匹配")
        case .some(false): return L10n.text("不匹配")
        case .none: return L10n.text("无法判断")
        }
    }

    private func validityText(_ info: CertificateInfo) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let from = info.notBefore.map { formatter.string(from: $0) } ?? "?"
        let to = info.notAfter.map { formatter.string(from: $0) } ?? "?"
        return "\(from) → \(to)" + (info.isValid() ? "" : L10n.text("（已过期或未生效）"))
    }

    // MARK: - Endpoint

    private var endpointSection: some View {
        Section {
            HStack {
                Text(L10n.text("虚拟配件端点"))
                Spacer()
                StatusPill(text: model.endpointAvailable ? L10n.text("可用") : L10n.text("不可用"),
                           color: model.endpointAvailable ? AppTheme.success : AppTheme.error)
            }

            Toggle(L10n.text("严格 ABI 校验"), isOn: setting(\.strictABI))
            Toggle(L10n.text("端点探测（仅诊断，需关闭会话）"), isOn: setting(\.endpointProbe))
            Toggle(L10n.text("探测失败即中止"), isOn: setting(\.probeRequired))

            DisclosureGroup(L10n.text("高级：私有接口枚举值"), isExpanded: $advanced) {
                Stepper(L10n.text("连接类型 \(model.settings.connectionType)"), value: setting(\.connectionType), in: 0...8)
                Stepper(L10n.text("传输类型 \(model.settings.transportType)"), value: setting(\.transportType), in: 0...16)
                Stepper(L10n.text("协议类型 \(model.settings.protocolType)"), value: setting(\.protocolType), in: 0...8)
                Text(L10n.text("连接 0 / 传输 5（Generic）/ 协议 4（iAP2）是虚拟端点唯一的组合，没有公开文档且随系统版本变化。createConnection 返回空时先核对这三个数。"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Button {
                model.refreshIdentity()
                showDiagnostics = true
            } label: {
                Label(L10n.text("查看端点诊断"), systemImage: "stethoscope")
            }
        } header: {
            Text(L10n.text("虚拟配件端点"))
        } footer: {
            Text(L10n.text("端点通过 CoreAccessories 的私有接口在进程内注册，走 Generic 传输，不经过 USB 或蓝牙，也不需要系统配对。识别里声明的 USB 组件（16）只是 iOS 的必填项。\n\n标记交换只做一次：默认交给 iAP2 链路的 detect（15 秒窗口，每秒重发），端点的独立探测保持关闭。两个都开会把回显读走，链路的 Detect 就等不到 marker。"))
        }
        .listRowBackground(AppTheme.surface)
    }


}

/// Bottom brand signature: the formal icon beside the name, running version and disclaimer.
private struct BrandFooter: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    var onDisclaimer: () -> Void
    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image("BrandMark")
                .resizable()
                .scaledToFit()
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .accessibilityLabel(L10n.text("iap2loc 标志"))

            VStack(alignment: .leading, spacing: 3) {
                Text("iap2loc")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(AppTheme.text)
                Text(L10n.text("版本 \(AppModel.version)"))
                    .font(.footnote.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(AppTheme.secondary)
                    .accessibilityIdentifier("settings.version")
                Button(action: onDisclaimer) {
                    (Text(L10n.text("使用本软件表示您已阅读并接受 ")).foregroundColor(AppTheme.secondary) +
                     Text(L10n.text("免责声明")).foregroundColor(AppTheme.accent).underline())
                        .fixedSize(horizontal: false, vertical: true)
                }
                    .font(.caption2)
                    .foregroundStyle(AppTheme.accent)
                    .accessibilityIdentifier("settings.disclaimer")
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
    }
}

/// Navigation destinations must observe the nested stores themselves: AppModel owns them as `let`
/// references, so a settings or identity publication does not propagate through its publisher.
private struct SettingsDetailForm<Content: View>: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @ObservedObject private var model: AppModel
    @ObservedObject private var settings: AppSettings
    @ObservedObject private var identity: IdentityStore
    private let content: () -> Content

    init(model: AppModel, @ViewBuilder content: @escaping () -> Content) {
        self.model = model
        self.settings = model.settings
        self.identity = model.identity
        self.content = content
    }

    var body: some View {
        Form { content() }.settingsCanvas()
    }
}

private struct SettingsLinkLabel: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    let title: String
    let detail: String
    let symbol: String
    var status: String? = nil
    var statusColor: Color = AppTheme.cyan

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(AppTheme.cyan)
                .frame(width: 36, height: 36)
                .background(AppTheme.cyan.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.text)
                Text(detail).font(.caption).foregroundStyle(AppTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let status { StatusPill(text: status, color: statusColor) }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Own the bindings in the destination so SwiftUI observes the store at each control.
private struct RuntimeSettings: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form { runtimeSection }.settingsCanvas()
    }

    private var runtimeSection: some View {
        Section {
            Toggle(L10n.text("后台保活（定位后台模式）"), isOn: $settings.keepAlive)
            Toggle(L10n.text("详细协议日志"), isOn: $settings.verboseLog)
                .toggleStyle(.switch)
                .accessibilityIdentifier("settings.verbose")
            Toggle(L10n.text("实时活动"), isOn: $settings.liveActivities)
            Stepper(L10n.text("默认周期 \(settings.defaultRate) ms"),
                    value: $settings.defaultRate, in: 10...5000, step: 10)
        } header: {
            Text(L10n.text("运行"))
        } footer: {
            Text(L10n.text("后台保活需要「定位」权限：没有它，App 进入后台几分钟后会被挂起，端点随之失效。地图遵循系统 MapKit 坐标约定，内部与手动输入均使用 WGS-84。实时活动需要 iOS 16.2 或以上，并在系统设置中允许。"))
        }
        .listRowBackground(AppTheme.surface)
    }
}
