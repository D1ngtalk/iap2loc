import AppIntents
import Foundation
import UIKit

// MARK: - Runtime Hooks & Shared Validation

enum LocationRefreshOutcome: Equatable {
    case succeeded
    case active(diagnostic: String?)
    case failed(String)

    @MainActor
    init(controller: LocationRefreshController) {
        let phase = controller.state.phase
        if phase == .succeeded {
            self = .succeeded
        } else if phase.isActive {
            self = .active(diagnostic: controller.diagnostic)
        } else {
            self = .failed(controller.diagnostic ?? "未能启动定位缓存刷新流程。")
        }
    }
}

/// Bridges App Intents to the live AppModel while allowing unit tests to inject isolated state.
@MainActor
enum LocationShortcutRuntime {
    static var modelProvider: () -> AppModel = { AppModel.shared }

    static var waitForRefreshWindow: (AppModel) async -> Bool = { model in
        await AppModel.waitForRefreshWindow {
            model.isSceneActive && UIApplication.shared.applicationState == .active && RefreshVideo.activeWindow != nil
        }
    }

    /// ActivityKit rejects `Activity.request` unless the app has entered the foreground.
    /// Wait briefly for SwiftUI/UIApplication to become active when the user opts into opening the app.
    static var waitForForegroundForLiveActivity: (AppModel) async -> Bool = { model in
        await AppModel.waitForRefreshWindow(attempts: 60) {
            model.isSceneActive || UIApplication.shared.applicationState == .active
        }
    }

    static var openAppInForeground: (@MainActor () async throws -> Void, AppModel) async throws -> Void = { requestForeground, model in
        if !(model.isSceneActive || UIApplication.shared.applicationState == .active) {
            try await requestForeground()
        }
        _ = await waitForForegroundForLiveActivity(model)
        model.ensureLiveActivity()
    }

    static var waitForRunningSession: (AppModel) async -> Bool = { model in
        if model.hasRunningSession { return true }
        guard model.locationState == .preparing else { return false }
        for _ in 0..<20 {
            guard !Task.isCancelled else { return false }
            model.refresh()
            if model.hasRunningSession { return true }
            if model.locationState != .preparing { return false }
            do { try await Task.sleep(nanoseconds: 150_000_000) }
            catch { return false }
        }
        model.refresh()
        return model.hasRunningSession
    }

    static var triggerLocationRefresh: (AppModel) async -> LocationRefreshOutcome = { model in
        if model.locationRefresh.state.phase.isActive {
            await model.locationRefresh.openSettings()
        } else {
            await model.locationRefresh.start()
        }
        return LocationRefreshOutcome(controller: model.locationRefresh)
    }

    static func validateCoordinate(latitude: Double, longitude: Double, altitude: Double? = nil) throws {
        guard latitude.isFinite, (-90.0...90.0).contains(latitude) else {
            throw LocationShortcutError.invalidLatitude(latitude)
        }
        guard longitude.isFinite, (-180.0...180.0).contains(longitude) else {
            throw LocationShortcutError.invalidLongitude(longitude)
        }
        if let altitude, !altitude.isFinite {
            throw LocationShortcutError.invalidAltitude
        }
    }

    static func validateSpeed(_ speedKmh: Double) throws {
        guard speedKmh.isFinite, speedKmh > 0, speedKmh <= 500 else {
            throw LocationShortcutError.invalidSpeed(speedKmh)
        }
    }

    static func pointFavorites(in model: AppModel) -> [Favorite] {
        model.config.favoritesSnapshot.filter { $0.route == nil }
    }

    static func routeFavorites(in model: AppModel) -> [Favorite] {
        model.config.favoritesSnapshot.filter { ($0.route?.count ?? 0) >= 2 }
    }

    static func startPointSimulation(in model: AppModel) throws {
        if model.accessory.isLocationDesired {
            model.manager.target.rerollPointOffset()
            model.target = model.manager.target.snapshot()
            model.updateLocationStatus()
            model.ensureLiveActivity()
        } else {
            model.startLocation()
            model.ensureLiveActivity()
        }
        if case let .failed(reason) = model.locationState {
            throw LocationShortcutError.startFailed(reason)
        }
    }
}

// MARK: - Errors

enum LocationShortcutError: Error, LocalizedError, CustomLocalizedStringResourceConvertible, Equatable {
    case invalidLatitude(Double)
    case invalidLongitude(Double)
    case invalidAltitude
    case invalidSpeed(Double)
    case favoritePointNotFound(String)
    case favoriteRouteNotFound(String)
    case favoriteRouteEmpty(String)
    case favoriteRouteInsufficientPoints(String)
    case locationNotRunning
    case refreshWindowUnavailable
    case startFailed(String)
    case refreshFailed(String)

    var message: String {
        switch self {
        case let .invalidLatitude(value):
            return value.isFinite
                ? "纬度 \(value) 超出有效范围，请输入 -90 到 90 之间的数值。"
                : "纬度数值无效，请输入 -90 到 90 之间的数值。"
        case let .invalidLongitude(value):
            return value.isFinite
                ? "经度 \(value) 超出有效范围，请输入 -180 到 180 之间的数值。"
                : "经度数值无效，请输入 -180 到 180 之间的数值。"
        case .invalidAltitude:
            return "海拔数值无效，请输入有效的数字。"
        case let .invalidSpeed(value):
            return value.isFinite
                ? "速度 \(value) km/h 超出有效范围，请输入大于 0 且不超过 500 的数值。"
                : "速度数值无效，请输入大于 0 且不超过 500 的数值。"
        case let .favoritePointNotFound(name):
            return "找不到收藏点「\(name)」，可能已被删除。"
        case let .favoriteRouteNotFound(name):
            return "找不到收藏路径「\(name)」，可能已被删除。"
        case let .favoriteRouteEmpty(name):
            return "收藏路径「\(name)」为空，无法启动路径定位。"
        case let .favoriteRouteInsufficientPoints(name):
            return "收藏路径「\(name)」的路径点少于 2 个，无法启动路径定位。"
        case .locationNotRunning:
            return "当前没有运行中的定位，请先启动定位并等待连接就绪后再刷新定位缓存。"
        case .refreshWindowUnavailable:
            return "无法打开前台界面以启动定位缓存刷新，请先打开 iap2loc 后重试。"
        case let .startFailed(reason):
            return "启动定位失败：\(reason)"
        case let .refreshFailed(reason):
            return "刷新定位缓存失败：\(reason)"
        }
    }

    var errorDescription: String? { message }

    var localizedStringResource: LocalizedStringResource {
        LocalizedStringResource(stringLiteral: message)
    }

    static func == (lhs: LocationShortcutError, rhs: LocationShortcutError) -> Bool {
        lhs.message == rhs.message
    }
}

// MARK: - Parameters & Entities

enum ShortcutCoordinateSystem: String, AppEnum {
    case wgs84
    case gcj02

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "坐标系"

    static var caseDisplayRepresentations: [ShortcutCoordinateSystem: DisplayRepresentation] = [
        .wgs84: DisplayRepresentation(
            title: "WGS-84（标准 GPS）",
            subtitle: "国际标准经纬度，直接使用"
        ),
        .gcj02: DisplayRepresentation(
            title: "GCJ-02（高德 / 火星坐标）",
            subtitle: "自动转换为 WGS-84 后模拟"
        ),
    ]
}

struct FavoritePointEntity: AppEntity, Identifiable, Hashable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "收藏点"

    static var defaultQuery = FavoritePointEntityQuery()

    let id: String
    let name: String
    let latitude: Double
    let longitude: Double
    let altitude: Double?

    init(id: String, name: String, latitude: Double, longitude: Double, altitude: Double? = nil) {
        self.id = id
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
    }

    init(favorite: Favorite) {
        self.init(
            id: favorite.id,
            name: favorite.name,
            latitude: favorite.latitude,
            longitude: favorite.longitude,
            altitude: favorite.altitude
        )
    }

    var displayRepresentation: DisplayRepresentation {
        let coordinates = String(format: "%.5f, %.5f", latitude, longitude)
        return DisplayRepresentation(
            title: LocalizedStringResource(stringLiteral: name),
            subtitle: LocalizedStringResource(stringLiteral: coordinates),
            image: .init(systemName: "mappin.circle.fill")
        )
    }
}

struct FavoritePointEntityQuery: EntityStringQuery {
    init() {}

    @MainActor
    func entities(for identifiers: [String]) async throws -> [FavoritePointEntity] {
        let model = LocationShortcutRuntime.modelProvider()
        let lookup = Dictionary(uniqueKeysWithValues: LocationShortcutRuntime.pointFavorites(in: model).map { ($0.id, $0) })
        return identifiers.compactMap { lookup[$0].map(FavoritePointEntity.init(favorite:)) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [FavoritePointEntity] {
        let model = LocationShortcutRuntime.modelProvider()
        let keyword = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let points = LocationShortcutRuntime.pointFavorites(in: model)
        guard !keyword.isEmpty else { return points.map(FavoritePointEntity.init(favorite:)) }
        return points.filter {
            $0.name.localizedCaseInsensitiveContains(keyword)
        }.map(FavoritePointEntity.init(favorite:))
    }

    @MainActor
    func suggestedEntities() async throws -> [FavoritePointEntity] {
        let model = LocationShortcutRuntime.modelProvider()
        return LocationShortcutRuntime.pointFavorites(in: model).map(FavoritePointEntity.init(favorite:))
    }
}

struct FavoriteRouteEntity: AppEntity, Identifiable, Hashable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "收藏路径"

    static var defaultQuery = FavoriteRouteEntityQuery()

    let id: String
    let name: String
    let pointCount: Int
    let speedKmh: Double?

    init(id: String, name: String, pointCount: Int, speedKmh: Double? = nil) {
        self.id = id
        self.name = name
        self.pointCount = pointCount
        self.speedKmh = speedKmh
    }

    init(favorite: Favorite) {
        self.init(
            id: favorite.id,
            name: favorite.name,
            pointCount: favorite.route?.count ?? 0,
            speedKmh: favorite.pathSpeedMps.map { $0 * 3.6 }
        )
    }

    var displayRepresentation: DisplayRepresentation {
        let detail: String
        if let speedKmh, speedKmh.isFinite, speedKmh > 0 {
            detail = String(format: "%d 个路径点 · %.1f km/h", pointCount, speedKmh)
        } else {
            detail = "\(pointCount) 个路径点"
        }
        return DisplayRepresentation(
            title: LocalizedStringResource(stringLiteral: name),
            subtitle: LocalizedStringResource(stringLiteral: detail),
            image: .init(systemName: "map.fill")
        )
    }
}

struct FavoriteRouteEntityQuery: EntityStringQuery {
    init() {}

    @MainActor
    func entities(for identifiers: [String]) async throws -> [FavoriteRouteEntity] {
        let model = LocationShortcutRuntime.modelProvider()
        let allRoutes = model.config.favoritesSnapshot.filter { $0.route != nil }
        let lookup = Dictionary(uniqueKeysWithValues: allRoutes.map { ($0.id, $0) })
        return identifiers.compactMap { lookup[$0].map(FavoriteRouteEntity.init(favorite:)) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [FavoriteRouteEntity] {
        let model = LocationShortcutRuntime.modelProvider()
        let keyword = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let routes = LocationShortcutRuntime.routeFavorites(in: model)
        guard !keyword.isEmpty else { return routes.map(FavoriteRouteEntity.init(favorite:)) }
        return routes.filter {
            $0.name.localizedCaseInsensitiveContains(keyword)
        }.map(FavoriteRouteEntity.init(favorite:))
    }

    @MainActor
    func suggestedEntities() async throws -> [FavoriteRouteEntity] {
        let model = LocationShortcutRuntime.modelProvider()
        return LocationShortcutRuntime.routeFavorites(in: model).map(FavoriteRouteEntity.init(favorite:))
    }
}

// MARK: - 1. Start Coordinate Location Intent

@available(iOS 16.4, *)
struct StartCoordinateLocationIntent: ForegroundContinuableIntent {
    static var title: LocalizedStringResource = "启动指定经纬度定位"
    static var description = IntentDescription(
        "按指定纬度和经度在后台启动单点模拟定位，支持选择 WGS-84 或 GCJ-02 坐标系、可选海拔以及是否打开 App。",
        categoryName: "定位控制"
    )
    static var openAppWhenRun: Bool = false

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }
    #endif

    @Parameter(title: "纬度", description: "目标纬度，范围 -90 到 90")
    var latitude: Double

    @Parameter(title: "经度", description: "目标经度，范围 -180 到 180")
    var longitude: Double

    @Parameter(title: "坐标系", description: "输入经纬度使用的坐标系，默认 WGS-84", default: .wgs84)
    var coordinateSystem: ShortcutCoordinateSystem

    @Parameter(title: "海拔（米）", description: "可选的目标海拔高度（米）")
    var altitude: Double?

    @Parameter(title: "打开 App", description: "可选，默认关闭；开启后启动定位时切换到前台以立即显示实时活动与灵动岛", default: false)
    var openApp: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("启动定位到纬度 \(\.$latitude)，经度 \(\.$longitude)") {
            \.$coordinateSystem
            \.$altitude
            \.$openApp
        }
    }

    init() {}

    init(
        latitude: Double,
        longitude: Double,
        coordinateSystem: ShortcutCoordinateSystem = .wgs84,
        altitude: Double? = nil,
        openApp: Bool = false
    ) {
        self.latitude = latitude
        self.longitude = longitude
        self.coordinateSystem = coordinateSystem
        self.altitude = altitude
        self.openApp = openApp
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try LocationShortcutRuntime.validateCoordinate(
            latitude: latitude,
            longitude: longitude,
            altitude: altitude
        )

        let rawPoint = GeoPoint(latitude, longitude, altitude)
        let resolvedPoint = coordinateSystem == .gcj02 ? Gcj02.toWgs(rawPoint) : rawPoint
        let model = LocationShortcutRuntime.modelProvider()

        if (model.draft.mode == .path && model.accessory.isLocationDesired) || model.locationState == .stopping {
            await model.stopLocationAndWait()
        }

        model.setPoint(
            latitude: resolvedPoint.latitude,
            longitude: resolvedPoint.longitude,
            altitude: resolvedPoint.altitude,
            name: nil
        )
        model.recenterOnTarget()
        try LocationShortcutRuntime.startPointSimulation(in: model)

        if openApp {
            do {
                try await LocationShortcutRuntime.openAppInForeground({
                    #if compiler(>=6.2)
                    if #available(iOS 26.0, *) {
                        try await self.continueInForeground(alwaysConfirm: false)
                    } else {
                        try await self.requestToContinueInForeground()
                    }
                    #else
                    try await self.requestToContinueInForeground()
                    #endif
                }, model)
            } catch {
                Log.warn("快捷指令请求打开应用未完成：\(error.localizedDescription)")
            }
        }

        let formatted = String(format: "%.6f, %.6f", resolvedPoint.latitude, resolvedPoint.longitude)
        let message = coordinateSystem == .gcj02
            ? "已启动定位（GCJ-02 已转换为 WGS-84）：\(formatted)。"
            : "已启动定位，目标坐标：\(formatted)。"
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

// MARK: - 2. Start Favorite Point Location Intent

@available(iOS 16.4, *)
struct StartFavoritePointLocationIntent: ForegroundContinuableIntent {
    static var title: LocalizedStringResource = "启动收藏点定位"
    static var description = IntentDescription(
        "从已保存的收藏点中选择一个位置并在后台启动单点模拟定位，可选是否打开 App。",
        categoryName: "定位控制"
    )
    static var openAppWhenRun: Bool = false

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }
    #endif

    @Parameter(title: "收藏点", description: "选择已保存的收藏坐标点")
    var favoritePoint: FavoritePointEntity

    @Parameter(title: "打开 App", description: "可选，默认关闭；开启后启动定位时切换到前台以立即显示实时活动与灵动岛", default: false)
    var openApp: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("启动收藏点 \(\.$favoritePoint) 的定位") {
            \.$openApp
        }
    }

    init() {}

    init(favoritePoint: FavoritePointEntity, openApp: Bool = false) {
        self.favoritePoint = favoritePoint
        self.openApp = openApp
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = LocationShortcutRuntime.modelProvider()
        let snapshot = model.config.favoritesSnapshot
        model.favorites = snapshot

        guard let saved = snapshot.first(where: { $0.id == favoritePoint.id && $0.route == nil }) else {
            throw LocationShortcutError.favoritePointNotFound(favoritePoint.name)
        }

        try LocationShortcutRuntime.validateCoordinate(
            latitude: saved.latitude,
            longitude: saved.longitude,
            altitude: saved.altitude
        )

        if (model.draft.mode == .path && model.accessory.isLocationDesired) || model.locationState == .stopping {
            await model.stopLocationAndWait()
        }

        model.useFavorite(saved)
        try LocationShortcutRuntime.startPointSimulation(in: model)

        if openApp {
            do {
                try await LocationShortcutRuntime.openAppInForeground({
                    #if compiler(>=6.2)
                    if #available(iOS 26.0, *) {
                        try await self.continueInForeground(alwaysConfirm: false)
                    } else {
                        try await self.requestToContinueInForeground()
                    }
                    #else
                    try await self.requestToContinueInForeground()
                    #endif
                }, model)
            } catch {
                Log.warn("快捷指令请求打开应用未完成：\(error.localizedDescription)")
            }
        }

        let formatted = String(format: "%.5f, %.5f", saved.latitude, saved.longitude)
        return .result(dialog: IntentDialog(stringLiteral: "已启动收藏点「\(saved.name)」的定位（\(formatted)）。"))
    }
}

// MARK: - 3. Start Favorite Route Location Intent

@available(iOS 16.4, *)
struct StartFavoriteRouteLocationIntent: ForegroundContinuableIntent {
    static var title: LocalizedStringResource = "启动收藏路径定位"
    static var description = IntentDescription(
        "从已保存的收藏路径中选择一条轨迹并在后台启动路径模拟定位，可选覆盖移动速度以及是否打开 App。",
        categoryName: "定位控制"
    )
    static var openAppWhenRun: Bool = false

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }
    #endif

    @Parameter(title: "收藏路径", description: "选择已保存的收藏路径")
    var favoriteRoute: FavoriteRouteEntity

    @Parameter(title: "速度（km/h）", description: "可选，覆盖收藏路径保存的移动速度（km/h）")
    var speedKmh: Double?

    @Parameter(title: "打开 App", description: "可选，默认关闭；开启后启动定位时切换到前台以立即显示实时活动与灵动岛", default: false)
    var openApp: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("启动收藏路径 \(\.$favoriteRoute) 的定位") {
            \.$speedKmh
            \.$openApp
        }
    }

    init() {}

    init(favoriteRoute: FavoriteRouteEntity, speedKmh: Double? = nil, openApp: Bool = false) {
        self.favoriteRoute = favoriteRoute
        self.speedKmh = speedKmh
        self.openApp = openApp
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        if let speedKmh {
            try LocationShortcutRuntime.validateSpeed(speedKmh)
        }

        let model = LocationShortcutRuntime.modelProvider()
        let snapshot = model.config.favoritesSnapshot
        model.favorites = snapshot

        guard let saved = snapshot.first(where: { $0.id == favoriteRoute.id }) else {
            throw LocationShortcutError.favoriteRouteNotFound(favoriteRoute.name)
        }
        guard let vertices = saved.route, !vertices.isEmpty else {
            throw LocationShortcutError.favoriteRouteEmpty(saved.name)
        }
        guard vertices.count >= 2 else {
            throw LocationShortcutError.favoriteRouteInsufficientPoints(saved.name)
        }

        if model.accessory.isLocationDesired || model.locationState == .stopping {
            await model.stopLocationAndWait()
        }

        model.useFavorite(saved)
        if let speedKmh {
            if model.target.pathTimed { model.useConstantRouteSpeed() }
            model.setQuickParameter(\.pathSpeedKmh, value: speedKmh)
        }
        model.startLocation()
        model.ensureLiveActivity()

        if case let .failed(reason) = model.locationState {
            throw LocationShortcutError.startFailed(reason)
        }

        if openApp {
            do {
                try await LocationShortcutRuntime.openAppInForeground({
                    #if compiler(>=6.2)
                    if #available(iOS 26.0, *) {
                        try await self.continueInForeground(alwaysConfirm: false)
                    } else {
                        try await self.requestToContinueInForeground()
                    }
                    #else
                    try await self.requestToContinueInForeground()
                    #endif
                }, model)
            } catch {
                Log.warn("快捷指令请求打开应用未完成：\(error.localizedDescription)")
            }
        }

        let message = "已启动收藏路径「\(saved.name)」的定位（共 \(vertices.count) 个路径点，速度 \(model.draft.pathSpeedKmh) km/h）。"
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

// MARK: - 4. Stop Location Intent

struct StopLocationIntent: AppIntent {
    static var title: LocalizedStringResource = "停止定位"
    static var description = IntentDescription(
        "终止当前的单点或路径模拟定位，释放虚拟配件并同步清理定位状态。",
        categoryName: "定位控制"
    )
    static var openAppWhenRun: Bool = false

    static var parameterSummary: some ParameterSummary {
        Summary("停止当前定位模拟")
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = LocationShortcutRuntime.modelProvider()
        let wasActive = model.accessory.isLocationDesired
            || model.locationState == .stopping
            || model.locationRefresh.state.phase.isActive

        await model.stopLocationAndWait()

        let message = wasActive
            ? "已停止模拟定位并释放虚拟配件。"
            : "当前未在运行定位，已同步清理定位状态。"
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

// MARK: - 5. Refresh Location Cache Intent

struct RefreshLocationCacheIntent: AppIntent {
    static var title: LocalizedStringResource = "刷新定位缓存"
    static var description = IntentDescription(
        "调用应用内刷新流程，通过画中画引导和定位服务开关刷新系统定位缓存。",
        categoryName: "定位控制"
    )
    static var openAppWhenRun: Bool = true

    static var parameterSummary: some ParameterSummary {
        Summary("刷新系统定位缓存")
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = LocationShortcutRuntime.modelProvider()
        let ready = await LocationShortcutRuntime.waitForRefreshWindow(model)
        guard ready else {
            throw LocationShortcutError.refreshWindowUnavailable
        }

        model.updateLocationStatus()
        let running = await LocationShortcutRuntime.waitForRunningSession(model)
        guard running else {
            throw LocationShortcutError.locationNotRunning
        }

        let outcome = await LocationShortcutRuntime.triggerLocationRefresh(model)
        switch outcome {
        case .succeeded:
            return .result(dialog: IntentDialog(stringLiteral: "定位缓存刷新已生效。"))
        case let .active(diagnostic):
            if let diagnostic, !diagnostic.isEmpty {
                return .result(dialog: IntentDialog(stringLiteral: "已启动定位缓存刷新，提示：\(diagnostic)"))
            }
            return .result(dialog: IntentDialog(stringLiteral: "已启动定位缓存刷新，请按提示开关系统定位服务。"))
        case let .failed(reason):
            throw LocationShortcutError.refreshFailed(reason)
        }
    }
}

// MARK: - Shortcuts Registration

@available(iOS 16.4, *)
struct Iap2LocShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartCoordinateLocationIntent(),
            phrases: [
                "用 \(.applicationName) 启动指定经纬度定位",
                "在 \(.applicationName) 中模拟经纬度定位"
            ],
            shortTitle: "启动经纬度定位",
            systemImageName: "location.fill"
        )
        AppShortcut(
            intent: StartFavoritePointLocationIntent(),
            phrases: [
                "用 \(.applicationName) 启动收藏点定位",
                "在 \(.applicationName) 中定位到收藏点"
            ],
            shortTitle: "启动收藏点定位",
            systemImageName: "mappin.circle.fill"
        )
        AppShortcut(
            intent: StartFavoriteRouteLocationIntent(),
            phrases: [
                "用 \(.applicationName) 启动收藏路径定位",
                "在 \(.applicationName) 中开始收藏路径模拟"
            ],
            shortTitle: "启动收藏路径定位",
            systemImageName: "map.fill"
        )
        AppShortcut(
            intent: StopLocationIntent(),
            phrases: [
                "用 \(.applicationName) 停止定位",
                "停止 \(.applicationName) 的模拟定位"
            ],
            shortTitle: "停止定位",
            systemImageName: "stop.circle.fill"
        )
        AppShortcut(
            intent: RefreshLocationCacheIntent(),
            phrases: [
                "用 \(.applicationName) 刷新定位缓存",
                "在 \(.applicationName) 中刷新系统定位缓存"
            ],
            shortTitle: "刷新定位缓存",
            systemImageName: "arrow.clockwise.circle.fill"
        )
    }
}
