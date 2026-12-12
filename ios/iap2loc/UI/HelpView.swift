import SwiftUI

struct HelpView: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    section(L10n.text("一分钟上手"), [
                        L10n.text("在地图上点选目标，或用顶部搜索栏搜索地点、输入经纬度。"),
                        L10n.text("点「启动定位」，虚拟配件会自动注册并连接，不需要手动管理。"),
                        L10n.text("按引导里「让 iPhone 采用它」的顺序切换定位源。"),
                        L10n.text("日志里看到 rx 0xFFFA 与 tx 0xFFFB，说明链路已经通了。"),
                    ])

                    section(L10n.text("状态含义"), [
                        L10n.text("左上角只显示定位状态：未启动 / 启动中 / 定位中 / 连接异常。"),
                        L10n.text("点状态胶囊可以看到配件连接阶段：链路协商、识别、认证、等待订阅、推流。"),
                        L10n.text("连接失败会自动重试三次；之后的失败需要手动点「重新连接」。"),
                        L10n.text("等待订阅：认证通过，等 0xFFFA。此时打开地图或导航会触发订阅。"),
                        L10n.text("推流中：0xFFFB 已按周期下发。"),
                    ])

                    section(L10n.text("常见问题"), [
                        L10n.text("端点未就绪：端点没被系统接上。先看设置里的「端点诊断」，确认六个选择器都是 OK；再核对连接/传输/协议枚举值。端点探测只用于单独诊断，不要和会话同时开。"),
                        L10n.text("识别被拒 0x1D03：日志会列出参数 ID。6/7 是消息列表，16 是 USB 传输组件（iOS 必填），22 是定位组件。"),
                        L10n.text("认证失败 0xAA04：私钥与证书不配套，或证书链不被接受。"),
                        L10n.text("一直不是本配件：iOS 26 之后需要关闭再打开定位服务刷新缓存；必要时重启设备。"),
                        L10n.text("后台几分钟后断开：确认「后台保活」开启，并允许「始终」或「使用期间」定位。"),
                    ])

                    section(L10n.text("安全与边界"), [
                        L10n.text("仓库不包含任何 MFi 私钥或证书，导入的材料只保存在本机。"),
                        L10n.text("私有接口的类名、方法签名与枚举值可能随系统更新变化，本 App 会先校验再调用，失败时给出诊断。"),
                        L10n.text("定位是否生效取决于系统融合策略，本项目不保证绕过任何检测。"),
                    ])
                }
                .padding(20)
            }
            .background(AppTheme.background)
            .navigationTitle(L10n.text("使用说明"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.text("关闭")) { dismiss() }
                }
            }
        }
    }

    private func section(_ title: String, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            ForEach(items, id: \.self) { item in
                HStack(alignment: .top, spacing: 8) {
                    Text("•").foregroundStyle(.secondary)
                    Text(item).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
