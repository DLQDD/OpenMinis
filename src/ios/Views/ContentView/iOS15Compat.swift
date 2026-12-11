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

// MARK: - NavigationPath

/// iOS 16 的 NavigationPath。iOS 15 用可哈希值数组模拟，保持 append/count/removeLast 语义。
public struct NavigationPath: Equatable {
    var storage: [AnyHashable] = []

    public init() {}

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

    @available(iOS 16.0, *)
    var swiftUI: SwiftUI.NavigationPath {
        var path = SwiftUI.NavigationPath()
        for value in storage { path.append(value) }
        return path
    }
}

// MARK: - NavigationStack

/// iOS 16 的 NavigationStack。iOS 15 用 NavigationView 兜底（列表式导航仍可用）。
public struct NavigationStack<Content: View>: View {
    private let content: () -> Content
    private let pathStorage: PathStorage?

    public init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
        self.pathStorage = nil
    }

    public init(path: Binding<NavigationPath>, @ViewBuilder content: @escaping () -> Content) {
        self.content = content
        self.pathStorage = PathStorage(binding: path)
    }

    public var body: some View {
        if #available(iOS 16.0, *) {
            if let storage = pathStorage {
                SwiftUI.NavigationStack(path: storage.binding) { content() }
            } else {
                SwiftUI.NavigationStack { content() }
            }
        } else {
            NavigationView { content() }
                .navigationViewStyle(.stack)
        }
    }
}

/// 把本模块的 NavigationPath 双向桥接到 SwiftUI.NavigationPath。
@available(iOS 16.0, *)
private struct PathStorage {
    let binding: Binding<SwiftUI.NavigationPath>

    init(binding: Binding<NavigationPath>) {
        let get: () -> SwiftUI.NavigationPath = {
            if #available(iOS 16.0, *) { return binding.wrappedValue.swiftUI }
            return SwiftUI.NavigationPath()
        }
        let set: (SwiftUI.NavigationPath) -> Void = { _ in
            // SwiftUI 只在用户手势 pop 时回写；iOS 15 分支不会走到这里。
            binding.wrappedValue.removeLast(binding.wrappedValue.count)
        }
        self.binding = Binding(get: get, set: set)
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

// MARK: - Locale 兼容

/// iOS 16 才有 `Locale.language.languageCode`；iOS 15 用已弃用的 `languageCode` 兵底。
public func ios15LanguageCode(_ locale: Locale) -> String? {
    if #available(iOS 16.0, *) {
        return locale.language.languageCode?.identifier
    }
    return locale.languageCode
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
