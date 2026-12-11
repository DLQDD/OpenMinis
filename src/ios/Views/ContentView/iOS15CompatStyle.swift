// iOS15Compat+Style.swift
//
// 兼容层第 2 部分：iOS 16 才引入的“样式/装饰”类 API。
// 这些在 iOS 15 上都是纯外观差异，降级为无操作不会影响功能，
// 因此这里直接忽略，不做近似实现，避免引入额外状态。

import SwiftUI

#if IOS15_BUILD

// MARK: - 相关枚举

public struct ScrollIndicatorVisibility: Hashable {
    let raw: String
    public static let automatic = ScrollIndicatorVisibility(raw: "automatic")
    public static let visible = ScrollIndicatorVisibility(raw: "visible")
    public static let hidden = ScrollIndicatorVisibility(raw: "hidden")
    public static let never = ScrollIndicatorVisibility(raw: "never")
}

public struct ToolbarPlacement: Hashable {
    let raw: String
    public static let automatic = ToolbarPlacement(raw: "automatic")
    public static let bottomBar = ToolbarPlacement(raw: "bottomBar")
    public static let navigationBar = ToolbarPlacement(raw: "navigationBar")
    public static let tabBar = ToolbarPlacement(raw: "tabBar")
    public static let topBarLeading = ToolbarPlacement(raw: "topBarLeading")
    public static let topBarTrailing = ToolbarPlacement(raw: "topBarTrailing")
    public static let confirmationAction = ToolbarPlacement(raw: "confirmationAction")
    /// iOS 16 的溢出菜单槽位；15.2 上并回默认位置。
    public static let secondaryAction = ToolbarPlacement(raw: "secondaryAction")
}

// MARK: - 滚动 / 列表外观

public extension HorizontalAlignment {
    /// iOS 16 才有的列表分隔线对齐参考线；iOS 15 用 .leading 兵底。
    static let listRowSeparatorLeading = HorizontalAlignment.leading
}

// MARK: - 仅 iOS 16 存在的交互 API（iOS 15 降级为静态展示）

public extension View {
    func navigationDestination<D: Hashable, C: View>(for data: D.Type,
                                                    @ViewBuilder destination: @escaping (D) -> C) -> some View { self }

    func draggable<T>(_ payload: @autoclosure @escaping () -> T) -> some View { self }

    func dropDestination<T>(for payloadType: T.Type = T.self,
                            action: @escaping ([T], CGPoint) -> Bool,
                            isTargeted: @escaping (Bool) -> Void = { _ in }) -> some View { self }

    func onGeometryChange<T: Equatable>(for type: T.Type,
                                        of transform: @escaping (GeometryProxy) -> T,
                                        action: @escaping (T) -> Void) -> some View { self }

    func bold() -> some View { self }
}

public extension View {
    /// iOS 16 的 lineLimit(_:reservesSpace:)、lineLimit(ClosedRange<Int>)；iOS 15 只保留行数限制。
    func lineLimit(_ limit: Int, reservesSpace: Bool) -> some View {
        self.lineLimit(limit)
    }

    func lineLimit(_ limit: ClosedRange<Int>) -> some View {
        self.lineLimit(limit.upperBound)
    }

    /// iOS 16 才有 View.fontWeight，iOS 15 忽略。
    func fontWeight(_ weight: Font.Weight?) -> some View { self }

    /// iOS 15 上 Form/List 本来就没有可配置背景，直接忽略。
    func scrollContentBackground(_ visibility: Visibility) -> some View { self }

    func scrollIndicators(_ visibility: ScrollIndicatorVisibility) -> some View { self }

    func scrollIndicators(_ visibility: ScrollIndicatorVisibility, axes: Axis.Set) -> some View { self }

    func scrollDismissesKeyboard(_ mode: ScrollDismissesKeyboardMode) -> some View { self }

    /// iOS 15 的 List 行分隔线贴边行为固定，忽略对齐设置。
    var listRowSeparatorLeading: some View { self }

    func listRowSeparatorLeading(_ alignment: HorizontalAlignment) -> some View { self }
}

public struct ScrollDismissesKeyboardMode: Hashable {
    let raw: String
    public static let automatic = ScrollDismissesKeyboardMode(raw: "automatic")
    public static let immediately = ScrollDismissesKeyboardMode(raw: "immediately")
    public static let interactively = ScrollDismissesKeyboardMode(raw: "interactively")
    public static let never = ScrollDismissesKeyboardMode(raw: "never")
}

// MARK: - 工具栏外观

public extension View {
    func toolbarBackground(_ style: AnyShapeStyle, for bars: ToolbarPlacement...) -> some View { self }

    func toolbarBackground(_ style: some ShapeStyle, for bars: ToolbarPlacement...) -> some View { self }

    func toolbarBackground(_ visibility: Visibility, for bars: ToolbarPlacement...) -> some View { self }

    func toolbar(_ visibility: Visibility, for bars: ToolbarPlacement...) -> some View { self }

    func toolbarColorScheme(_ colorScheme: ColorScheme?, for bars: ToolbarPlacement...) -> some View { self }

    func persistentSystemOverlays(_ visibility: Visibility) -> some View { self }
}

// MARK: - 上下文菜单（带预览）

public extension View {
    /// iOS 16 的「长按显示自定义预览」版本。iOS 15 退化为普通 context menu。
    func contextMenu<MenuItems: View, Preview: View>(
        @ViewBuilder menuItems: () -> MenuItems,
        @ViewBuilder preview: () -> Preview
    ) -> some View {
        self.contextMenu(menuItems: menuItems)
    }
}

// MARK: - 文本粗细（Text.fontWeight 是 iOS 16）

public extension Text {
    /// iOS 15 上 Text 没有独立的 fontWeight，忽略粗细设置（保持默认字重）。
    func fontWeight(_ weight: Font.Weight?) -> Text { self }
}

// MARK: - ShareLink

/// iOS 16 的 ShareLink。iOS 15 用 UIActivityViewController 兜底。
public struct ShareLink<Label: View>: View {
    private let items: [Any]
    private let label: () -> Label

    public init(item: String, subject: Text? = nil, message: Text? = nil,
                @ViewBuilder label: @escaping () -> Label) {
        self.items = [item]
        self.label = label
    }

    public init(item: URL, subject: Text? = nil, message: Text? = nil,
                @ViewBuilder label: @escaping () -> Label) {
        self.items = [item]
        self.label = label
    }

    public var body: some View {
        Button {
            presentShareSheet(items)
        } label: {
            label()
        }
    }
}

public extension ShareLink where Label == Text {
    init(item: URL) {
        self.init(item: item) { Text(item.lastPathComponent) }
    }

    init(item: String) {
        self.init(item: item) { Text(item) }
    }
}

private func presentShareSheet(_ items: [Any]) {
    guard let scene = UIApplication.shared.connectedScenes
        .compactMap({ $0 as? UIWindowScene })
        .first(where: { $0.activationState == .foregroundActive }),
        let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController
    else { return }

    let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
    var presenter = root
    while let presented = presenter.presentedViewController { presenter = presented }
    presenter.present(controller, animated: true)
}

// MARK: - 视图尺寸 / 布局

public struct ProposedViewSize: Equatable {
    public var width: CGFloat?
    public var height: CGFloat?

    public init(width: CGFloat?, height: CGFloat?) {
        self.width = width
        self.height = height
    }

    public static let unspecified = ProposedViewSize(width: nil, height: nil)
    public static let zero = ProposedViewSize(width: 0, height: 0)
    public static let infinity = ProposedViewSize(width: .infinity, height: .infinity)

    public func replacingUnspecifiedDimensions(by size: CGSize = CGSize(width: 10, height: 10)) -> CGSize {
        CGSize(width: width ?? size.width, height: height ?? size.height)
    }
}

#endif
