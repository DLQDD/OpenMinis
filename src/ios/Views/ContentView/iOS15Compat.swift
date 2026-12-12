// iOS15Compat.swift
//
// SwiftUI 兼容层：让 iOS 15.2 也能编译、运行原本面向 iOS 16 的界面代码。
//
// 设计原则
//  1. 只在本模块内遮蔽同名 API，不碰 SwiftUI 本身。
//  2. 能用就转发给原生实现（`SwiftUI.` 限定），保证 iOS 16/17 行为不变。
//  3. iOS 15 走降级分支：样式类 API 忽略，导航类退化为列表式导航。
//  4. 降级分支要求"能看能用"，不做纯空实现来骗编译器。

import SwiftUI
import UIKit
import Photos
import UniformTypeIdentifiers

// MARK: - Locale 兼容

/// iOS 16 才有 `Locale.language.languageCode`；iOS 15 用已弃用的 `languageCode` 兜底。
public func ios15LanguageCode(_ locale: Locale) -> String? {
    if #available(iOS 16.0, *) {
        return locale.language.languageCode?.identifier
    }
    return locale.languageCode
}

public func ios15RegionCode(_ locale: Locale) -> String? {
    if #available(iOS 16.0, *) {
        return locale.language.region?.identifier
    }
    return locale.regionCode
}

/// iOS 16 换成了 TextKit 2；15.2 上 UITextView 没有 textLayoutManager。
func ios15TextViewUsesTextLayoutManager(_ tv: UITextView) -> Bool {
    if #available(iOS 16.0, *) {
        return tv.textLayoutManager != nil
    }
    return false
}


#if IOS15_BUILD

// MARK: - App Intents 相关占位

/// iOS 15 没有 App Intents，快捷指令通知/导航在 15.2 上静默失效。
public final class NotificationNavigationStore {
    public static let shared = NotificationNavigationStore()
    public func markHandled() {}
    public func takePending() -> String? { nil }
    public var handledRecently: Bool { false }
}

public extension Notification.Name {
    static let openSessionFromIntent = Notification.Name("openSessionFromIntent")
}

// MARK: - NavigationPath

/// iOS 16 的 NavigationPath。iOS 15 用可哈希值数组模拟，保持 append/count/removeLast 语义。
public struct NavigationPath: Equatable {
    var storage: [AnyHashable] = []

    public init() {}

    public init<S: Sequence>(_ elements: S) where S.Element: Hashable {
        storage = elements.map { AnyHashable($0) }
    }

    /// iOS 16 的 `codable`。
    /// 15.2 构建里不保留路径编码，返回 nil → 依赖它的“恢复上次导航位置”会静默降级。
    public var codable: NavigationPath.CodableRepresentation? { nil }

    public struct CodableRepresentation: Codable {}

    public var count: Int { storage.count }
    public var isEmpty: Bool { storage.isEmpty }

    public mutating func append<V: Hashable>(_ value: V) {
        storage.append(AnyHashable(value))
    }

    public mutating func removeLast(_ k: Int = 1) {
        storage.removeLast(min(k, storage.count))
    }

    public static func == (lhs: NavigationPath, rhs: NavigationPath) -> Bool {
        lhs.storage == rhs.storage
    }
}

// MARK: - NavigationStack

/// iOS 16 的 NavigationStack。iOS 15 用 NavigationView 兜底（列表式导航仍可用）。
public struct NavigationStack<Content: View>: View {
    private let content: () -> Content
    private let pathBinding: Binding<NavigationPath>?

    public init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
        self.pathBinding = nil
    }

    public init(path: Binding<NavigationPath>, @ViewBuilder content: @escaping () -> Content) {
        self.content = content
        self.pathBinding = path
    }

    public var body: some View {
        if #available(iOS 16.0, *) {
            if let pathBinding {
                SwiftUI.NavigationStack(path: Self.swiftUIPath(pathBinding)) { content() }
            } else {
                SwiftUI.NavigationStack { content() }
            }
        } else {
            NavigationView { content() }
                .navigationViewStyle(.stack)
        }
    }

    /// 只在 iOS 16+ 的运行时分支里使用。
    @available(iOS 16.0, *)
    private static func swiftUIPath(_ binding: Binding<NavigationPath>) -> Binding<SwiftUI.NavigationPath> {
        Binding<SwiftUI.NavigationPath>(
            get: {
                var path = SwiftUI.NavigationPath()
                for value in binding.wrappedValue.storage { path.append(value) }
                return path
            },
            set: { _ in
                // SwiftUI 仅在用户手势返回时回写；iOS 15 分支不会走到这里。
            }
        )
    }
}

// MARK: - iOS 15 的“真”导航

/// iOS 15 没有 `NavigationStack`，兼容层里的 `navigationDestination(for:)`
/// 只能写成空实现（不然这些代码根本编不过）。结果是：任何写
/// `navigationPath` 的地方（点会话行、首次设置的第 3 步、新建聊天按钮）
/// 都没有任何反应——path 变了，但没人监听它。
///
/// 这个视图吊在列表的 background 里，把 path 栈顶变成一次真正的系统 push：
/// 用的是 iOS 13 就有的 `NavigationLink(isActive:)`，所以返回按钮和
/// 右滑返回都是系统原生的，AIChatView 一行都不用改。
public struct IOS15StackPushLink<Destination: View>: View {
    @Binding private var path: NavigationPath
    private let destination: (String) -> Destination

    public init(path: Binding<NavigationPath>,
                @ViewBuilder destination: @escaping (String) -> Destination) {
        self._path = path
        self.destination = destination
    }

    private var top: String? { path.storage.last as? String }

    public var body: some View {
        NavigationLink(
            isActive: Binding(
                get: { top != nil },
                // 系统返回按钮 / 右滑返回把 isActive 置 false：同步清空 path，
                // 让 ContentView 的 onChange(of: navigationPath) 照常记录一次 pop。
                set: { active in
                    if !active, !path.isEmpty { path.removeLast(path.count) }
                }),
            destination: {
                if let top {
                    // `.id(top)`：path 栈顶被替换（菜单里的“新建聊天”把
                    // [current] 换成 [draft]）时强制重建页面，
                    // 与 iOS 16 下 navigationDestination 的注释同一个原因。
                    destination(top).id(top)
                }
            },
            label: { EmptyView() }
        )
        .hidden()
    }
}

// MARK: - LabeledContent

public struct LabeledContent<Label: View, Content: View>: View {
    private let label: () -> Label
    private let content: () -> Content

    public init(@ViewBuilder content: @escaping () -> Content,
                @ViewBuilder label: @escaping () -> Label) {
        self.label = label
        self.content = content
    }

    public var body: some View {
        if #available(iOS 16.0, *) {
            SwiftUI.LabeledContent(content: content, label: label)
        } else {
            HStack {
                label()
                Spacer(minLength: 8)
                content()
            }
        }
    }
}

public extension LabeledContent where Label == Text {
    init(_ titleKey: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) {
        self.init(content: content, label: { Text(titleKey) })
    }

    init<S: StringProtocol>(_ title: S, @ViewBuilder content: @escaping () -> Content) {
        self.init(content: content, label: { Text(title) })
    }
}

public extension LabeledContent where Label == Text, Content == Text {
    init<V: CustomStringConvertible>(_ titleKey: LocalizedStringKey, value: V) {
        self.init(content: { Text(value.description) }, label: { Text(titleKey) })
    }

    init<S: StringProtocol, V: CustomStringConvertible>(_ title: S, value: V) {
        self.init(content: { Text(value.description) }, label: { Text(title) })
    }
}

// MARK: - presentationDetents / presentationDragIndicator

public struct PresentationDetent: Hashable {
    enum Kind: Hashable {
        case medium, large
        case fraction(Double), height(Double)
        case custom(String)
    }

    let kind: Kind
    init(_ kind: Kind) { self.kind = kind }

    public static let medium = PresentationDetent(.medium)
    public static let large = PresentationDetent(.large)
    public static func fraction(_ value: Double) -> PresentationDetent { .init(.fraction(value)) }
    public static func height(_ value: Double) -> PresentationDetent { .init(.height(value)) }
    public static func custom(_ identifier: String) -> PresentationDetent { .init(.custom(identifier)) }
}

public extension View {
    /// iOS 15 没有半屏 sheet，忽略高度设置（sheet 仍以全屏形式呈现）。
    func presentationDetents(_ detents: Set<PresentationDetent>) -> some View { self }

    func presentationDetents(_ detents: Set<PresentationDetent>,
                             selection: Binding<PresentationDetent>) -> some View { self }

    func presentationDragIndicator(_ visibility: Visibility) -> some View { self }
}

// MARK: - ViewThatFits / AnyShape / UnevenRoundedRectangle

/// iOS 15 上直接返回第一个候选视图。
public struct ViewThatFits<Content: View>: View {
    private let content: () -> Content

    public init(in axes: Axis.Set = [.horizontal, .vertical], @ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    public var body: some View {
        if #available(iOS 16.0, *) {
            SwiftUI.ViewThatFits { content() }
        } else {
            content()
        }
    }
}

/// iOS 15 上用一个普通 Path 容器近似。
public struct AnyShape: Shape {
    private let pathBuilder: (CGRect) -> Path

    public init<S: Shape>(_ shape: S) {
        pathBuilder = { rect in shape.path(in: rect) }
    }

    public func path(in rect: CGRect) -> Path { pathBuilder(rect) }
}

/// iOS 15 上退化为普通圆角矩形。
public struct UnevenRoundedRectangle: Shape {
    let radius: CGFloat

    public init(topLeadingRadius: CGFloat = 0, bottomLeadingRadius: CGFloat = 0,
                bottomTrailingRadius: CGFloat = 0, topTrailingRadius: CGFloat = 0,
                style: RoundedCornerStyle = .continuous) {
        self.radius = max(topLeadingRadius, max(bottomLeadingRadius,
                                                max(bottomTrailingRadius, topTrailingRadius)))
    }

    public func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
    }
}


// MARK: - UIHostingConfiguration（iOS 16）的 iOS 15 兜底

public struct UIHostingConfiguration<Content: View>: UIContentConfiguration {
    let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public func minSize(width: CGFloat, height: CGFloat) -> UIHostingConfiguration { self }
    public func margins(_ edges: Edge.Set, _ length: CGFloat) -> UIHostingConfiguration { self }

    public func makeContentView() -> UIView & UIContentView {
        HostingCellContentView(configuration: self)
    }

    public func updated(for state: UIConfigurationState) -> UIHostingConfiguration { self }

    final class HostingCellContentView: UIView, UIContentView {
        private let host: UIHostingController<Content>
        var configuration: UIContentConfiguration

        init(configuration: UIHostingConfiguration) {
            self.configuration = configuration
            self.host = UIHostingController(rootView: configuration.content)
            super.init(frame: .zero)
            host.view.backgroundColor = .clear
            host.view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(host.view)
            NSLayoutConstraint.activate([
                host.view.leadingAnchor.constraint(equalTo: leadingAnchor),
                host.view.trailingAnchor.constraint(equalTo: trailingAnchor),
                host.view.topAnchor.constraint(equalTo: topAnchor),
                host.view.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    }
}

// MARK: - PhotosPicker（iOS 16）的降级：显示入口但不提供选择

public struct PhotosPickerItem: Hashable {
    public enum EncodingDisambiguationPolicy: Sendable { case automatic, current, compatible }

    public let itemIdentifier: String?

    /// iOS 15 上不能真的选照片，这里保持空数组：调用方的
    /// `supportedContentTypes.contains { $0.conforms(to: .movie) }` 会得到 false（当图片处理）。
    public var supportedContentTypes: [UTType] { [] }

    public init(itemIdentifier: String?) {
        self.itemIdentifier = itemIdentifier
    }

    public init(_ raw: String?) {
        self.itemIdentifier = raw
    }

    /// iOS 16 的 `loadTransferable(type:)` 是泛型（Transferable），
    /// iOS 15 构建里没有 Transferable，所以做成不约束的泛型占位：
    /// 任何请求都返回 nil，调用方会走“选图失败”的降级分支。
    public func loadTransferable<T>(type: T.Type) async throws -> T? { nil }
}

public struct PhotosPicker<Label: View>: View {
    private let label: () -> Label

    public init(selection: Binding<PhotosPickerItem?>,
                matching filter: PhotosPickerFilter? = nil,
                @ViewBuilder label: @escaping () -> Label) {
        self.label = label
    }

    public var body: some View { label() }
}

public struct PhotosPickerFilter: Hashable {
    public static let images = PhotosPickerFilter()
    public static let videos = PhotosPickerFilter()

    public static func any(of filters: [PhotosPickerFilter]) -> PhotosPickerFilter { PhotosPickerFilter() }
}

public extension View {
    /// 多选版本（`maxSelectionCount:` 是 iOS 16 API）。
    /// 注意：参数必须和 SwiftUI 自己的重载区分开——我们的 `PhotosPickerItem`
    /// 是本模块的遮蔽类型，所以只有这个重载能接受调用方传的数组。
    func photosPicker(isPresented: Binding<Bool>,
                      selection: Binding<[PhotosPickerItem]>,
                      maxSelectionCount: Int? = nil,
                      matching filter: PhotosPickerFilter? = nil,
                      photoLibrary: PHPhotoLibrary? = nil,
                      preferredItemEncoding: PhotosPickerItem.EncodingDisambiguationPolicy = .automatic) -> some View {
        self
    }
}

public extension View {
    func photosPicker(isPresented: Binding<Bool>,
                      selection: Binding<PhotosPickerItem?>,
                      matching filter: PhotosPickerFilter? = nil,
                      photoLibrary: PHPhotoLibrary? = nil,
                      preferredItemEncoding: PhotosPickerItem.EncodingDisambiguationPolicy = .automatic) -> some View {
        self
    }
}


// MARK: - NavigationSplitView（iPad 两栏）的 iOS 15 兜底：降级为固定宽度 HStack

public struct NavigationSplitViewVisibility: Equatable {
    public init() {}
    public static let automatic = NavigationSplitViewVisibility()
    public static let all = NavigationSplitViewVisibility()
    public static let doubleColumn = NavigationSplitViewVisibility()
    public static let detailOnly = NavigationSplitViewVisibility()
}

public struct NavigationSplitView<Sidebar: View, Detail: View>: View {
    private let sidebar: Sidebar
    private let detail: Detail

    public init(columnVisibility: Binding<NavigationSplitViewVisibility> = .constant(.automatic),
                @ViewBuilder sidebar: () -> Sidebar,
                @ViewBuilder detail: () -> Detail) {
        self.sidebar = sidebar()
        self.detail = detail()
    }

    public var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 320)
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

public extension View {
    func navigationSplitViewColumnWidth(min: CGFloat? = nil,
                                        ideal: CGFloat? = nil,
                                        max: CGFloat? = nil) -> some View { self }
}

// MARK: - 其它零散 iOS 16 API

public extension NavigationLink where Destination == EmptyView {
    init<V: Hashable>(value: V, @ViewBuilder label: () -> Label) {
        self.init(destination: EmptyView(), label: label)
    }
}

public extension View {
    func accessibilityActions<Content: View>(@ViewBuilder _ content: () -> Content) -> some View { self }
}

public extension Color {
    /// iOS 16 的 `Color.gradient`；15.2 上用单色渐变代替。
    var gradient: LinearGradient {
        LinearGradient(colors: [self], startPoint: .top, endPoint: .bottom)
    }
}


// MARK: - 被排除的 App Intents 类型的最小替身

/// 原 `SendPromptIntent` 的响应抽取工具；iOS 15 构建里 App Intents 整体停用。
public enum SendPromptIntent {
    public static func extractResponseText<T>(from session: T) -> String { "" }
}

/// 快捷指令通知的分类常量。
public enum ShortcutNotification {
    public static let categoryId = "minis.shortcut"
}

#endif
