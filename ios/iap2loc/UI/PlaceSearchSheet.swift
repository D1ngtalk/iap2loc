import SwiftUI

/// One place for every way of choosing a target: search, pasted coordinates and favorites. It is a
/// native list on purpose so the keyboard, swipe-to-dismiss and Dynamic Type behave as expected.
struct PlaceSearchSheet: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var latitude = ""
    @State private var longitude = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(AppTheme.secondary)
                        TextField(L10n.text("搜索地点或地址"), text: $model.placeQuery)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .focused($searchFocused)
                            .onSubmit { model.searchPlaces() }
                            .accessibilityIdentifier("search.field")
                        if !model.placeQuery.isEmpty {
                            Button {
                                model.placeQuery = ""
                                model.places = []
                                model.searchError = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(AppTheme.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.text("清除搜索内容"))
                        }
                    }
                }

                if let coordinate = parsedCoordinate {
                    Section(L10n.text("坐标")) {
                        Button {
                            model.setPoint(latitude: coordinate.latitude,
                                           longitude: coordinate.longitude,
                                           name: L10n.text("自定义坐标"))
                            model.mapRecenterToken += 1
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "mappin.and.ellipse")
                                    .foregroundStyle(AppTheme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L10n.text("使用 \(String(format: "%.6f, %.6f", coordinate.latitude, coordinate.longitude))"))
                                        .foregroundStyle(AppTheme.text)
                                    Text(L10n.text("按 WGS-84 处理")).font(.caption).foregroundStyle(AppTheme.secondary)
                                }
                            }
                        }
                        .accessibilityIdentifier("search.useCoordinate")
                    }
                }

                if model.searching {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(L10n.text("正在搜索…")).foregroundStyle(AppTheme.secondary)
                        }
                    }
                }

                if let error = model.searchError {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(AppTheme.warning)
                    }
                }

                if !model.places.isEmpty {
                    Section(L10n.text("搜索结果")) {
                        ForEach(model.places) { place in
                            HStack(spacing: 6) {
                                placeRow(title: place.name, detail: place.address,
                                         coordinate: GeoPoint(place.latitude, place.longitude))
                                Button {
                                    model.usePlace(place)
                                    dismiss()
                                } label: {
                                    Image(systemName: "mappin.and.ellipse")
                                        .frame(width: 44, height: 44).contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless).tint(AppTheme.accent)
                                .accessibilityLabel(L10n.text("定位到\(place.name)"))
                                .accessibilityIdentifier("search.result.\(place.name)")
                                Button {
                                    model.routeFromCurrentLocation(to: place)
                                    dismiss()
                                } label: {
                                    Image(systemName: "point.topleft.down.curvedto.point.bottomright.up")
                                        .frame(width: 44, height: 44).contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless).tint(AppTheme.accent)
                                .accessibilityLabel(L10n.text("从当前位置生成到\(place.name)的路径"))
                                .accessibilityIdentifier("search.route.\(place.name)")
                            }
                            .disabled(model.routeEditingLocked)
                        }
                    }
                }

                Section(L10n.text("收藏")) {
                    if model.favorites.isEmpty {
                        Text(L10n.text("还没有收藏。选中位置后点底部的爱心即可保存。"))
                            .font(.footnote)
                            .foregroundStyle(AppTheme.secondary)
                    }
                    ForEach(model.favorites) { favorite in
                        HStack {
                            Button {
                                model.useFavorite(favorite)
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: favorite.route == nil ? "mappin" : "point.topleft.down.curvedto.point.bottomright.up")
                                        .foregroundStyle(AppTheme.accent)
                                    placeRow(title: favorite.name,
                                             detail: favorite.route.map { L10n.text("轨迹 · \($0.count) 个路径点") } ?? L10n.text("收藏坐标"),
                                             coordinate: favorite.coordinate)
                                }
                                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("search.favorite.\(favorite.id)")
                            Button {
                                model.removeFavorite(favorite.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.footnote)
                                    .foregroundStyle(AppTheme.secondary)
                                    .frame(width: 44, height: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(L10n.text("删除收藏 \(favorite.name)"))
                        }
                    }
                }

                Section {
                    HStack {
                        TextField(L10n.text("纬度"), text: $latitude)
                            .keyboardType(.numbersAndPunctuation)
                            .textInputAutocapitalization(.never)
                            .accessibilityIdentifier("search.latitude")
                        Divider().frame(height: 22)
                        TextField(L10n.text("经度"), text: $longitude)
                            .keyboardType(.numbersAndPunctuation)
                            .textInputAutocapitalization(.never)
                            .accessibilityIdentifier("search.longitude")
                    }
                    Button(L10n.text("使用这些坐标")) {
                        guard let parsed = parsedManual else { return }
                        model.setPoint(latitude: parsed.latitude, longitude: parsed.longitude,
                                       name: L10n.text("自定义坐标"))
                        model.mapRecenterToken += 1
                        dismiss()
                    }
                    .disabled(parsedManual == nil)
                    .accessibilityIdentifier("search.useManual")
                } header: {
                    Text(L10n.text("手动输入"))
                } footer: {
                    Text(L10n.text("手动输入按 WGS-84 处理；地图点选与搜索结果会自动换算成 WGS-84。"))
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(L10n.text("选择位置"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.text("完成")) { dismiss() }
                }
            }
            .onAppear { searchFocused = true }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func placeRow(title: String, detail: String, coordinate: GeoPoint) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline).foregroundStyle(AppTheme.text)
            HStack(spacing: 6) {
                if !detail.isEmpty {
                    Text(detail).lineLimit(1)
                }
                Text(String(format: "%.4f, %.4f", coordinate.latitude, coordinate.longitude))
                    .monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(AppTheme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Accepts "31.23,121.47" or "31.23 121.47" while the user types.
    private var parsedCoordinate: GeoPoint? {
        CoordinateInput.parse(model.placeQuery)
    }

    private var parsedManual: GeoPoint? {
        CoordinateInput.parse("\(latitude),\(longitude)")
    }
}
