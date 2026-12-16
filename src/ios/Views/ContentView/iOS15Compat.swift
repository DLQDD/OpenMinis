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

// MARK: - onGeometryChange（iOS 18）在 15 上的等价实现

/// `onGeometryChange` 是 iOS 18 才有的。它在 App 里不是装饰，而是量尺寸的命脉：
/// 输入栏高度（消息列表底部 inset 跟着它）、底部按钮行宽度、附件网格高度
/// 全靠它。空实现会让 `inputBarHeight` 永远为 0——表现就是消息被输入栏盖住。
/// 这里用经典的 GeometryReader + PreferenceKey 等价实现（iOS 13 就支持）。
public struct IOS15GeometryPreference<T: Equatable>: PreferenceKey {
    public static var defaultValue: T? { nil }
    public static func reduce(value: inout T?, nextValue: () -> T?) {
        if let next = nextValue() { value = next }
    }
}

public struct IOS15GeometryObserver<T: Equatable>: ViewModifier {
    let transform: (GeometryProxy) -> T
    let action: (T) -> Void
    @State private var last: T?

    public init(transform: @escaping (GeometryProxy) -> T, action: @escaping (T) -> Void) {
        self.transform = transform
        self.action = action
    }

    public func body(content: Content) -> some View {
        content
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: IOS15GeometryPreference<T>.self,
                                           value: transform(proxy))
                }
            )
            .onPreferenceChange(IOS15GeometryPreference<T>.self) { value in
                guard let value else { return }
                if last == value { return }
                last = value
                action(value)
            }
    }
}

public extension View {
    func onGeometryChange<T: Equatable>(for type: T.Type,
                                        of transform: @escaping (GeometryProxy) -> T,
                                        action: @escaping (T) -> Void) -> some View {
        modifier(IOS15GeometryObserver(transform: transform, action: action))
    }
}

// MARK: - 输入栏底部自动让位

/// iOS 15 上这个页面（通过 NavigationView push 进来）底部安全区算得不对，
/// 输入栏会往屏幕下沿外面多伸出一截（真机反馈：“对话框最下面被挡住”）。
/// 这个修饰符量一下自己是不是伸出了窗口，伸多少就往上抬多少——
/// 没伸出就是 0，所以安全区本来就对的情况下它什么也不做。
public struct IOS15BottomClamp: ViewModifier {
    @State private var lift: CGFloat = 0

    public init() {}

    private var windowBottom: CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let win = scenes.compactMap { scene in
            scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first
        }.first
        return win?.bounds.maxY ?? UIScreen.main.bounds.maxY
    }

    private func recompute(_ proxy: GeometryProxy) {
        // 只在“还没抬升”时量一次：抬升会改变自己的 maxY，
        // 连续测量会自激振荡（抬 → 不溢出 → 放下 → 又溢出）。
        guard lift == 0 else { return }
        let overflow = proxy.frame(in: .global).maxY - windowBottom
        let next = max(0, min(overflow, 120))
        if next > 0.5 { lift = next }
    }

    public func body(content: Content) -> some View {
        content
            .padding(.bottom, lift)
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { recompute(proxy) }
                        .onChange(of: proxy.frame(in: .global).maxY) { _ in recompute(proxy) }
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


/// [IOS15_SELFSIZE_HANDOFF] 让文本框能反过来通知“我所在的这一行需要重新量高”。
/// iOS 16 由 UIKit 自己完成，iOS 15 只能手动把这两头接起来。
protocol IOS15SelfSizingHandoff: AnyObject {
    func ios15RequestHeightHandoff()
}

extension IOS15SelfSizingHandoff {
    /// 默认空实现：非 IOS15 构建下不需要这个通路。
    func ios15RequestHeightHandoff() {}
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

    final class HostingCellContentView: UIView, UIContentView, IOS15SelfSizingHandoff {
        private let host: UIHostingController<Content>
        // [IOS15_CONTENT_REFRESH] 关键：iOS 16 的 UIContentView 在收到新 configuration 时
        // 会把新的 SwiftUI 内容重新画上去；这里只存不更新的话，cell 被复用时
        // 内容就永远停在第一次赋值上——真机现象：第二次提问显示的仍是第一次的文字。
        var configuration: UIContentConfiguration {
            didSet {
                guard let new = configuration as? UIHostingConfiguration<Content> else { return }
                host.rootView = new.content
                invalidateIntrinsicContentSize()
                setNeedsLayout()
            }
        }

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
            #if IOS15_BUILD
            clipsToBounds = true
            #endif
        }

        #if IOS15_BUILD
        /// 防重入：layoutIfNeeded 期间也可能再次被问到尺寸，此时直接用上一次的真实高度。
        private var ios15IsMeasuring = false
        private var ios15LastFit: CGFloat = 0
        /// 上一次已经把多少高度的“自尺寸失效”交给列表了。用来去重，避免 layout 循环。
        private var ios15LastHandoff: CGFloat = -1
        private var ios15HandoffScheduled = false
        private var ios15LastProbe: CFAbsoluteTime = 0
        private var ios15ProbeScheduled = false
        /// 收缩要连续两次量到同一个值才采纳（防过渡态的瞬时值把行高压死）。
        private var ios15PendingShrink: CGFloat = -1
        /// 流式期间的自续探测（盯到流式结束，好让结束那一刻还能校正一次）。
        private var ios15SettleProbeScheduled = false
        private var ios15SettleProbeCount = 0

        /// [IOS15_SELFSIZE_HANDOFF] iOS 16 的 `UIHostingConfiguration` 内容视图参与
        /// UIKit 的自尺寸链：SwiftUI 内容变高/变矮时，UIKit 会拿新的高度去问
        /// `invalidationContext(forPreferredLayoutAttributes:withOriginalAttributes:)`，
        /// 列表据此改行高（并把 contentOffset 补偿好）。
        /// iOS 15 没这层，内容只会被裁/溢出，行高不会跟。
        override func layoutSubviews() {
            super.layoutSubviews()
            ios15Probe(force: false)
        }

        /// 由文本框在「文字变了」时调用。异步执行：此时还在 TextKit 编辑回调里，
        /// 直接同步问 SwiftUI 要高度会跨层重入，不安全。
        /// 从 layoutSubviews 触发也不够：流式追加时行的 bounds 不变，
        /// layoutSubviews 根本不会跑。
        func ios15RequestHeightHandoff() {
            guard !ios15ProbeScheduled else { return }
            ios15ProbeScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.ios15ProbeScheduled = false
                self.ios15Probe(force: true)
            }
        }

        /// 向上找所在列表。
        private func ios15CollectionView() -> UICollectionView? {
            var probe: UIView? = superview
            while let v = probe {
                if let cv = v as? UICollectionView { return cv }
                probe = v.superview
            }
            return nil
        }

        /// 量高用的宽度。
        /// [IOS15_PROBE_WIDTH] 关键：SwiftUI/UIKit 的过渡态会把宽度报成几十 pt，
        /// 在那个宽度下正文会被折成几十行，高度暴涨好几倍（真机：一屏的回复
        /// 量出 1700 pt，行被撑成一大片空白，正文因为 .frame(maxWidth:) 居中被悬在中间）。
        /// 宽度不可信时宁可不量。注意这里的宿主宽度就等于 cell 宽度
        /// （SwiftUI 自己的 16pt 内边距在内容里面，不能再减 32）。
        private func ios15HostWidth() -> CGFloat {
            if bounds.width >= 120 { return bounds.width }
            if let cv = ios15CollectionView(), cv.bounds.width >= 120 { return cv.bounds.width }
            return 0
        }

        private func ios15MessageLayout() -> MessageListLayout? {
            ios15CollectionView()?.collectionViewLayout as? MessageListLayout
        }

        /// 流式期间（或被交互挂起时）每 0.35s 再探一次：流式结束时正好还
        /// 有一次探测，能把最终高度（包括应该回收的高度）落到行上。
        private func ios15ScheduleSettleProbe() {
            guard !ios15SettleProbeScheduled, ios15SettleProbeCount < 400 else { return }
            ios15SettleProbeScheduled = true
            ios15SettleProbeCount += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self else { return }
                self.ios15SettleProbeScheduled = false
                self.ios15Probe(force: true)
            }
        }

        private func ios15Probe(force: Bool) {
            guard !ios15IsMeasuring else { return }
            let width = ios15HostWidth()
            guard width >= 120 else { return }
            // 限流：滚动时 layout 很密，别每帧都去问 SwiftUI 要高度。
            let now = CFAbsoluteTimeGetCurrent()
            if !force {
                guard now - ios15LastProbe > 0.05 else { return }
            }
            ios15LastProbe = now
            let fit = min(max(0, ceil(host.sizeThatFits(in: CGSize(width: width,
                                                                 height: .greatestFiniteMagnitude)).height)), 20000)
            guard fit > 0 else { return }

            // 滚动/减速期间（deferSelfSizing）不插手：那段时间改行高会把用户正在
            // 看的内容顶走；App 自己在交互结束后会统一重排。
            if let layout = ios15MessageLayout(), layout.deferSelfSizing {
                ios15ScheduleSettleProbe()
                return
            }
            let streaming = ios15MessageLayout()?.hasActiveStreaming ?? false

            if fit > bounds.height + 0.5 {
                // 变高：立刻交还（流式的逐行生长就靠这条）。
                ios15PendingShrink = -1
                guard fit - ios15LastHandoff > 0.5 else { return }
                ios15LastHandoff = fit
                ios15Handoff(fit, clearCellCache: false)
                if streaming { ios15ScheduleSettleProbe() }
            } else if fit < bounds.height - 0.5, !streaming {
                // 变矮：只在**非流式**时接受，而且要连续两次量到同一个值。
                // 流式期间的瞬时偏小值会把行压死（round20 的“小框”就是这样来的）；
                // 但块折叠、渲染完成后的重排这些合法收缩必须能收回来，
                // 否则行高就永远比内容高，留一大片空白。
                if abs(fit - ios15PendingShrink) <= 1 {
                    ios15PendingShrink = -1
                    guard abs(fit - ios15LastHandoff) > 0.5 else { return }
                    ios15LastHandoff = fit
                    // 往回收时必须把 cell 的“同宽度高度缓存”一起清掉，
                    // 否则 SelfSizingCell 还会把旧的偏大值送回来。
                    ios15Handoff(fit, clearCellCache: true)
                } else {
                    ios15PendingShrink = fit
                    ios15ScheduleSettleProbe()
                }
            }
        }

        private func ios15Handoff(_ height: CGFloat, clearCellCache: Bool) {
            guard !ios15HandoffScheduled else { return }
            ios15HandoffScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.ios15HandoffScheduled = false
                self.ios15HandoffContentSize(height, clearCellCache: clearCellCache)
            }
        }

        private func ios15HandoffContentSize(_ height: CGFloat, clearCellCache: Bool) {
            var probe: UIView? = self
            while let v = probe, !(v is UICollectionViewCell) { probe = v.superview }
            guard let cell = probe as? UICollectionViewCell,
                  let cv = cell.superview as? UICollectionView,
                  let indexPath = cv.indexPath(for: cell),
                  let original = cv.layoutAttributesForItem(at: indexPath),
                  let preferred = original.copy() as? UICollectionViewLayoutAttributes else { return }
            // 行高已经一致就不必再问一次（可能在 async 期间被列表自己修正了）。
            guard abs(original.size.height - height) > 0.5 else { return }
            if clearCellCache, let selfSizing = cell as? SelfSizingCell {
                selfSizing.clearCachedHeight()
            }
            preferred.size.height = height
            let layout = cv.collectionViewLayout
            let ctx = layout.invalidationContext(forPreferredLayoutAttributes: preferred,
                                                 withOriginalAttributes: original)
            layout.invalidateLayout(with: ctx)
        }

        /// iOS 16 的 `UIHostingConfiguration` 自带这个能力：按给定宽度问 SwiftUI
        /// 要内容高度，所以 `preferredLayoutAttributesFitting` 能拿到真实高度。
        /// iOS 15 没这层兜底，`contentView` 没有任何内在高度 → cell 高度永远
        /// 停在初始值（真机：回复只露几行 + 下方一大片空白）。
        /// 这里补上同一语义：宽度用传入值（过小时退回列表宽度），高度交给 SwiftUI 量。
        override func systemLayoutSizeFitting(_ targetSize: CGSize,
                                              withHorizontalFittingPriority horizontalFittingPriority: UILayoutPriority,
                                              verticalFittingPriority: UILayoutPriority) -> CGSize {
            var width = targetSize.width
            if width < 120 { width = superview?.bounds.width ?? 0 }
            if width < 120, let cv = ios15CollectionView(), cv.bounds.width >= 120 {
                width = cv.bounds.width
            }
            if width < 120 { width = UIScreen.main.bounds.width }
            guard width >= 120 else {
                return super.systemLayoutSizeFitting(targetSize,
                                                     withHorizontalFittingPriority: horizontalFittingPriority,
                                                     verticalFittingPriority: verticalFittingPriority)
            }
            // [IOS15_MEASURE_AFTER_LAYOUT] iOS 16 的 hosting 测量在同一次布局里就
            // 拿到最新内容尺寸；iOS 15 上文本框的高度是它在 layoutSubviews 里自己算的，
            // 如果直接问 SwiftUI，量到的是上一帧的高度——差的就是最后新增的那半行，
            // 真机现象：滚到底时最后一行被裁掉一半。先跑一遍布局再量。
            guard !ios15IsMeasuring else {
                return CGSize(width: width, height: ios15LastFit > 0 ? ios15LastFit : bounds.height)
            }
            ios15IsMeasuring = true
            // 只让自家的子视图布局（文本框据此重算 intrinsic 高度）。
            // 注意：不能在这里再强制 hosting 视图（SwiftUI）重排一遍——
            // 那样会把流式输出的多个分段合并到一次排版里，观感就变成“一团一团出现”，
            // 不再逐行生长（真机反馈：“回答不是文字逐行那样的”）。
            layoutIfNeeded()
            ios15IsMeasuring = false
            let fitted = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
            let height = min(max(0, ceil(fitted.height)), 20000)
            ios15LastFit = height
            return CGSize(width: width, height: height)
        }
        #endif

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
