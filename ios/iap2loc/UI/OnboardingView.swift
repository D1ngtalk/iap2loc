import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct OnboardingView: View {
    @EnvironmentObject private var model: AppModel
    var onFinish: () -> Void
    @State private var page = 0
    @State private var accepted = false
    @State private var showImporter = false
    @State private var importMessage: String?
    @State private var showDisclaimer = false
    @State private var hasReadDisclaimer = false
    @State private var showReadWarning = false
    private let total = 5

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TabView(selection: $page) {
                    welcome.tag(0)
                    identityPage.tag(1)
                    pointPage.tag(2)
                    pathPage.tag(3)
                    devicePage.tag(4)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                footer
            }
            .background(AppTheme.background)
            .navigationTitle("新手引导 \(page + 1)/\(total)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") {
                        guard hasReadDisclaimer else { showReadWarning = true; return }
                        onFinish()
                    }
                    .accessibilityIdentifier("onboarding.close")
                }
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data, .item],
                          allowsMultipleSelection: true) { result in
                switch result {
                case let .success(urls):
                    let outcome = model.identity.importFiles(urls)
                    var parts: [String] = []
                    if outcome.keyImported { parts.append("私钥已导入") }
                    if outcome.certificateImported { parts.append("证书已导入") }
                    parts.append(contentsOf: outcome.problems)
                    importMessage = parts.joined(separator: "\n")
                    if outcome.keyImported || outcome.certificateImported { model.applyImportedIdentity() }
                case let .failure(error): importMessage = error.localizedDescription
                }
            }
        }
        // Sheets have their own navigation environment; don't inherit the static asset tint.
        .tint(AppTheme.accent)
        .interactiveDismissDisabled(!hasReadDisclaimer)
        .alert("请完整阅读免责声明", isPresented: $showReadWarning) { Button("好", role: .cancel) {} }
        .onAppear {
            syncDisclaimerRead()
            accepted = hasReadDisclaimer && model.settings.disclaimerAccepted
        }
        .sheet(isPresented: $showDisclaimer, onDismiss: syncDisclaimerRead) {
            DisclaimerView {
                hasReadDisclaimer = true
                model.settings.disclaimerReadDigest = DisclaimerDocument.revision
            }
        }
    }

    private var welcome: some View {
        pageScaffold(title: "让定位随你所选", subtitle: "在地图上选择地点，或输入经纬度，让 iPhone 使用你设定的位置。") {
            Image("BrandMark").resizable().scaledToFit().frame(width: 88, height: 88)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(.vertical, 8).accessibilityHidden(true)
            bullet("单点定位", detail: "点选地图、搜索地点，也可以收藏常用位置。", symbol: "mappin.and.ellipse")
            bullet("路径回放", detail: "绘制或导入路径，按设定速度移动。", symbol: "point.topleft.down.curvedto.point.bottomright.up")
            bullet("随时调整", detail: "在控制台调整海拔、精度和随机偏移。", symbol: "slider.horizontal.3")
        }
    }

    private var identityPage: some View {
        pageScaffold(title: "导入 MFi 身份", subtitle: model.identity.usingProvisioned
                     ? "未导入自定义身份时使用内置身份，也可以从文件导入配套的私钥和证书。"
                     : "开始前，准备与你的配件相匹配的私钥和证书。iap2loc 不提供身份文件。") {
            if model.identity.usingProvisioned {
                Label("使用内置身份", systemImage: "checkmark.shield")
                    .font(.subheadline).foregroundStyle(AppTheme.accent)
            }
            VStack(spacing: 0) {
                identityRow("私钥", file: "identity.pk8", ready: model.identity.hasKey)
                Divider().padding(.vertical, 12)
                identityRow("证书", file: "certificate.p7b", ready: model.identity.hasCertificate)
            }
            .padding(16).background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 16))
            if let report = model.identity.report {
                Label(report.keyMatchesCertificate == true ? "私钥与证书匹配" : "请检查私钥与证书是否匹配",
                      systemImage: report.keyMatchesCertificate == true ? "checkmark.shield" : "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(report.keyMatchesCertificate == true ? AppTheme.success : AppTheme.warning)
            }
            Button { showImporter = true } label: {
                Label("从文件导入", systemImage: "folder")
                    .foregroundStyle(AppTheme.accent)
                    .frame(maxWidth: .infinity, minHeight: 30)
            }
            .buttonStyle(.bordered).controlSize(.large)
            .tint(AppTheme.accent)
            .buttonBorderShape(.automatic)
            .accessibilityIdentifier("onboarding.import")
            Text("可一次选择私钥和证书，也可以分次导入。导入后会自动检查文件是否匹配。")
                .font(.footnote).foregroundStyle(AppTheme.secondary)
            if let importMessage {
                Text(importMessage).font(.footnote).foregroundStyle(AppTheme.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private var pointPage: some View {
        pageScaffold(title: "使用单点模式", subtitle: "选择一个位置，让 iPhone 停留在你指定的地点。") {
            bullet("选择位置", detail: "轻点地图、搜索地点或选择收藏；爱心可保存常用坐标。", symbol: "mappin.and.ellipse")
            bullet("调整定位", detail: "半屏可调整随机偏移，上滑展开海拔与精度；精度降到最小后再次点减号可进入自动。", symbol: "slider.horizontal.3")
            bullet("启动与停止", detail: "点击「启动定位」开始，点击「停止定位」结束。左上角状态用于确认是否生效。", symbol: "play.fill")
            bullet("回到当前位置", detail: "定位箭头轻点只回中，双击才将当前位置选为目标；地图按钮可切换地图样式。", symbol: "location.fill")
        }
    }

    private var pathPage: some View {
        pageScaffold(title: "使用路径模式", subtitle: "切换到「路径」，沿你设定的轨迹模拟移动。") {
            bullet("创建轨迹", detail: "逐点点击地图，或点手绘按钮后拖动画线；也可导入 GPX。点击起点可闭合路径。", symbol: "pencil.tip")
            bullet("编辑路径", detail: "右上角可撤销整步操作、贴合路网或清空路径。启动定位后路径锁定，停止后才能继续编辑。", symbol: "arrow.uturn.backward")
            bullet("控制移动", detail: "控制台可选择循环方式、调整速度和抖动；拟真模式会在急转弯时减速，进度条可跳转位置。", symbol: "speedometer")
            bullet("暂停或结束", detail: "启动并生效后才开始前进。「暂停移动」保持定位连接，「停止定位」结束本次定位。爱心可收藏整条轨迹。", symbol: "pause.fill")
        }
    }

    private var devicePage: some View {
        pageScaffold(title: "让 iPhone 采信定位", subtitle: "导入有效身份后，选择目标并点击「启动定位」，再确认左上角的定位状态。") {
            step(1, "允许访问定位", "点击「开始使用」后允许定位访问，以查看系统位置并确认定位结果。")
            step(2, "选择目标并启动", "配件会自动连接。点击定位状态可查看连接详情；地图上的系统蓝点用于对照定位。")
            step(3, "如果系统仍显示原位置", "可尝试关闭 Wi-Fi、蜂窝数据和定位服务，等待约十秒，再只打开定位服务并查看系统地图。定位稳定后恢复网络；仍未更新时可重启 iPhone 后再试。")
            Divider().padding(.vertical, 4)
            Text("认识定位状态").font(.headline)
            ForEach(LocationStatus.allCases, id: \.self) { status in
                bullet(status.title, detail: statusExplanation(status), symbol: status.symbol)
            }
        }
    }

    private func statusExplanation(_ status: LocationStatus) -> String {
        switch status {
        case .stopped: return "身份有效，但尚未启动定位，或配件连接已结束。"
        case .unauthenticated: return "尚未导入有效身份，或配件认证未通过；请检查私钥与证书。"
        case .ineffective: return "配件已连接，但系统尚未回报有效的配件定位，或定位数据已过期。"
        case .effective: return "定位正在运行，系统已回报本次连接产生的有效配件定位。"
        }
    }

    private var footer: some View {
        VStack(spacing: 12) {
            if page == 0 {
                HStack(spacing: 8) {
                    HStack(spacing: 0) {
                        Text("我已阅读并知悉")
                        Button("免责声明") { showDisclaimer = true }
                            .buttonStyle(.plain).foregroundStyle(AppTheme.accent)
                            .padding(.vertical, 12)
                            .accessibilityIdentifier("onboarding.disclaimer")
                            .accessibilityValue(hasReadDisclaimer ? "已阅读" : "未读完")
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Toggle("我已阅读并知悉免责声明", isOn: $accepted)
                        .labelsHidden().fixedSize()
                        .accessibilityIdentifier("onboarding.consent")
                        .onChange(of: accepted) { value in
                            if value && !hasReadDisclaimer {
                                accepted = false
                                showReadWarning = true
                            } else { model.settings.disclaimerAccepted = value }
                        }
                }
                .font(.footnote)
            }
        HStack(spacing: 12) {
            if page > 0 {
                Button("上一步") { withAnimation { page -= 1 } }
                    .buttonStyle(.bordered).accessibilityIdentifier("onboarding.back")
            }
            Button {
                guard hasReadDisclaimer else { showReadWarning = true; return }
                guard accepted else { page = 0; model.showToast("请勾选已阅读免责声明"); return }
                if page == total - 1 {
                    onFinish()
                    if model.reporter.status == .notDetermined { model.reporter.requestPermission() }
                } else { withAnimation { page += 1 } }
            } label: {
                Text(page == total - 1 ? "开始使用" : "下一步")
                    .foregroundStyle(page == 0 && (!hasReadDisclaimer || !accepted) ? AppTheme.secondary : AppTheme.onAccent)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(page == 0 && (!hasReadDisclaimer || !accepted))
            .accessibilityIdentifier("onboarding.next")
        }
        .controlSize(.large).buttonBorderShape(.automatic)
        }
        .padding(16).background(AppTheme.background)
        .onChange(of: page) { value in if value > 0 && !accepted { page = 0 } }
    }

    private func syncDisclaimerRead() {
        hasReadDisclaimer = model.settings.disclaimerReadDigest == DisclaimerDocument.revision
    }

    private func pageScaffold<Content: View>(title: String, subtitle: String,
                                             @ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(title).font(.title2.bold()).foregroundStyle(AppTheme.text)
                Text(subtitle).font(.subheadline).foregroundStyle(AppTheme.secondary)
                content()
            }
            .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func identityRow(_ title: String, file: String, ready: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(file).font(.system(.footnote, design: .monospaced)).foregroundStyle(AppTheme.secondary)
            }
            Spacer()
            Label(ready ? "已导入" : "待导入", systemImage: ready ? "checkmark.circle.fill" : "circle")
                .font(.footnote).foregroundStyle(ready ? AppTheme.success : AppTheme.secondary)
        }
    }
    private func bullet(_ title: String, detail: String, symbol: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(AppTheme.accent).frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(AppTheme.secondary)
            }
        }
    }
    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)").font(.caption.bold()).foregroundStyle(AppTheme.accent)
                .frame(width: 26, height: 26).background(AppTheme.accent.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(AppTheme.secondary)
            }
        }
    }
}
