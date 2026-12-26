import PinyinCore
import SwiftUI

/// Connecting an AI service, one thing on a page: which one, get a key there, paste it. The paste
/// is tried at once with a real translation, and what goes wrong comes with the way to fix it.
struct ConnectAIPage: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    /// Kept, so whoever leaves for the website or for later carries on where they were.
    @AppStorage(Store.connectStepKey) private var step = Step.choose
    @State private var result: Result?
    @State private var testing = false
    @State private var typing = false
    @State private var typed = ""
    @State private var showOther = false
    /// Off to add credit: coming back tries the key again.
    @State private var toppingUp = false

    enum Step: Int { case choose, getKey, paste }

    private enum Result: Equatable {
        case done(String)
        case failed(AIProblem, String)
        case incomplete, notAKey
        /// The key looks like the other service's.
        case belongs(AIProviderKind, String)
    }

    static let sample = "你好，很高兴认识你"

    var body: some View {
        Group {
            if case let .done(translation) = result {
                success(translation)
            } else {
                switch step {
                case .choose: choose
                case .getKey: getKey
                case .paste: paste
                }
            }
        }
        .pageBackground()
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .navigationBarBackButtonHidden(stepsBack)
        .toolbar {
            if stepsBack {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { show(step == .paste ? .getKey : .choose) } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel("上一步")
                        .disabled(testing)
                }
            }
        }
        .navigationDestination(isPresented: $showOther) { AIServicePage() }
        .onAppear { if store.kind == .openAICompatible { step = .choose } }
        .onChange(of: scenePhase) { phase in
            guard phase == .active, toppingUp else { return }
            toppingUp = false
            retry()
        }
    }

    private var stepsBack: Bool {
        if case .done = result { return false }
        return step != .choose
    }

    // MARK: Steps

    /// Google's API refuses mainland China, Hong Kong and Macao; elsewhere its free use comes first.
    private static let deepSeekFirst = ["CN", "HK", "MO"].contains(Locale.current.region?.identifier ?? "CN")

    private var choose: some View {
        GuidePage(step: "第 1 步，共 3 步", title: "选一个 AI 服务") {
            Text("翻译和润色由它完成。用的是你自己的账号，文字从手机直接发给它，不经过我们的服务器。")
                .foregroundStyle(.secondary)
            ForEach(Self.deepSeekFirst ? [AIProviderKind.deepSeek, .gemini] : [.gemini, .deepSeek], id: \.self) { kind in
                Button { pick(kind) } label: { card(kind) }.buttonStyle(.plain)
            }
            Button("用其他服务") {
                store.kind = .openAICompatible
                showOther = true
            }
            .font(.subheadline).foregroundStyle(.secondary)
            .frame(minHeight: 44)
        } actions: {
            GuideLater { dismiss() }
        }
    }

    private func card(_ kind: AIProviderKind) -> some View {
        let first = (kind == .deepSeek) == Self.deepSeekFirst
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(Store.providerName(kind)).font(.title3.weight(.semibold))
                    if first {
                        Text("推荐").font(.caption.weight(.semibold)).foregroundStyle(Brand.accent)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Brand.tint, in: Capsule())
                    }
                }
                Text(kind == .deepSeek ? "中国大陆可以直接用。按用量付费，要先充值。" : "有免费额度，要有 Google 账号。中国大陆、香港和澳门用不了。")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(18)
        .background(Brand.card, in: Card.shape)
        .overlay(Card.shape.strokeBorder(Brand.accent, lineWidth: first ? 1 : 0))
        .contentShape(Rectangle())
    }

    private var getKey: some View {
        GuidePage(step: "第 2 步，共 3 步", title: "拿到 Key") {
            Text("Key 就像一把钥匙，让键盘能用你的 \(Store.providerName(store.kind)) 账号。在网站上这样做：")
            VStack(alignment: .leading, spacing: 10) {
                if store.kind == .gemini {
                    line("1. 用 Google 账号登录，同意条款")
                    line("2. 点「创建 API 密钥」")
                    WebButtonPicture(title: "创建 API 密钥", symbol: "key.fill")
                    note("网页可能是英文：Create API key。列表里已经有一个 Key，就不用再创建。")
                    line("3. 点「复制」")
                    KeyRowPicture(key: "••••••••")
                    note("用免费额度时，Google 可能用你发送的内容改进产品，也可能由人工查看。请不要翻译敏感内容。")
                        .padding(.top, 6)
                } else {
                    line("1. 用手机号、微信或 Apple 账号登录")
                    line("2. 在「充值」里充一点余额")
                    note("没有余额不能翻译。")
                    line("3. 点「创建 API key」，名字随便填")
                    WebButtonPicture(title: "创建 API key", symbol: "plus")
                    line("4. 马上点「复制」")
                    KeyRowPicture(key: "sk-3f8a···")
                    note("Key 只完整显示一次，关掉就看不到了。没复制到就再创建一个。")
                }
            }
        } actions: {
            GuideButton(title: "去申请") {
                guard let url = Store.keyGuide(store.kind)?.url else { return }
                openURL(url) { if $0 { show(.paste) } }
            }
            Button("我已经有 Key 了") { show(.paste) }
                .font(.body.weight(.semibold)).foregroundStyle(Brand.accent)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    private func line(_ text: String) -> some View {
        Text(text).font(.body.weight(.medium)).padding(.top, 6)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary)
    }

    private var paste: some View {
        GuidePage(step: "第 3 步，共 3 步", title: "粘贴 Key") {
            Text("复制好 \(Store.providerName(store.kind)) 的 Key 后，点下面的按钮。会马上翻译一句话，看看能不能用。")
            if testing {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("正在试着翻译…")
                }
                .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                if let result {
                    problem(result)
                } else if !store.apiKey.isEmpty {
                    fix("用上次的 Key 再试一次", action: retry)
                }
                PasteKeyButton(paste: take).frame(height: 54)
                if typing {
                    HStack {
                        TextField("API Key", text: $typed)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onSubmit { take(typed) }
                        Button("测试") { take(typed) }.font(.body.weight(.semibold)).disabled(typed.isEmpty)
                    }
                    .padding(14)
                    .background(Brand.card, in: Card.shape)
                } else {
                    Button("手动输入") { typing = true }
                        .font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            Label("Key 只保存在这台手机上。", systemImage: "lock.shield")
                .font(.footnote).foregroundStyle(.secondary)
        } actions: {
            GuideLater { dismiss() }.disabled(testing)
        }
    }

    /// What is wrong, with the one thing that puts it right.
    @ViewBuilder
    private func problem(_ result: Result) -> some View {
        switch result {
        case .done: EmptyView()
        case .incomplete:
            GuideHint("这个 Key 没复制完整。要用网站上的「复制」按钮，不要手动选中文字。")
            fix("回网站再复制") { openKeys() }
        case .notAKey:
            GuideHint("刚才复制的不是 Key。回网站点「复制」，再来粘贴。")
            fix("回网站复制") { openKeys() }
        case let .belongs(kind, key):
            GuideHint("这像是 \(Store.providerName(kind)) 的 Key，不是 \(Store.providerName(store.kind)) 的。")
            fix("改用 \(Store.providerName(kind))") {
                store.kind = kind
                test(key)
            }
        case .failed(.key, _):
            GuideHint("这个 Key 用不了。可能没复制完整，或者已经被删除。")
            fix("回网站再复制") { openKeys() }
        case .failed(.credit, _):
            GuideHint("Key 没问题，只是账户里没有余额。充值后回到这里，会自动再试。")
            if store.kind == .deepSeek {
                fix("去充值") {
                    openURL(URL(string: "https://platform.deepseek.com/top_up")!) { toppingUp = $0 }
                }
            }
            fix("再试一次", action: retry)
        case .failed(.region, _):
            GuideHint("\(Store.providerName(store.kind)) 不支持你现在所在的地区。")
            useDeepSeek
        case .failed(.network, _):
            GuideHint("连不上 \(Store.providerName(store.kind))，请检查网络。\(store.kind == .gemini ? "在中国大陆连不上 Google，可以换成 DeepSeek。" : "")")
            fix("再试一次", action: retry)
            if store.kind == .gemini { useDeepSeek }
        case let .failed(.other, text):
            GuideHint(text)
            fix("再试一次", action: retry)
        }
    }

    @ViewBuilder
    private var useDeepSeek: some View {
        if store.kind == .gemini { fix("换成 DeepSeek") { pick(.deepSeek) } }
    }

    private func fix(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.body.weight(.semibold)).foregroundStyle(Brand.accent)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(Brand.tint, in: Card.shape)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func success(_ translation: String) -> some View {
        GuidePage(step: nil, title: "连上了") {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 56)).foregroundStyle(.green)
                .accessibilityHidden(true)
            Text("刚才用 \(Store.providerName(store.kind)) 翻译了一句：")
            VStack(alignment: .leading, spacing: 8) {
                Text(Self.sample).foregroundStyle(.secondary)
                Text(translation).font(.title3.weight(.medium))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .background(Brand.card, in: Card.shape)
        } actions: {
            if store.fullAccess, !store.readTried {
                NavigationLink { PracticePage() } label: {
                    Text("在键盘上试一次").font(.title3.weight(.semibold)).foregroundStyle(Brand.onSolid)
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .background(Brand.solid, in: Card.shape)
                }
                .buttonStyle(.plain)
                GuideLater(title: "完成") { dismiss() }
            } else {
                GuideButton(title: "完成") { dismiss() }
            }
        }
    }

    // MARK: Doing it

    private func show(_ next: Step) {
        withAnimation(.easeInOut(duration: 0.25)) {
            result = nil
            step = next
        }
    }

    private func pick(_ kind: AIProviderKind) {
        store.kind = kind
        show(.getKey)
    }

    private func openKeys() {
        if let url = Store.keyGuide(store.kind)?.url { openURL(url) }
    }

    private func take(_ text: String) {
        switch PastedKey(text) {
        case .incomplete: result = .incomplete
        case .notAKey: result = .notAKey
        case let .key(key):
            if let kind = PastedKey.provider(of: key), kind != store.kind {
                result = .belongs(kind, key)
            } else {
                test(key)
            }
        }
    }

    /// Again with the key kept from last time.
    private func retry() {
        if !store.apiKey.isEmpty { test(store.apiKey) }
    }

    private func test(_ key: String) {
        guard !testing else { return }
        testing = true
        result = nil
        let kind = store.kind
        Task {
            let outcome = await store.tryKey(key, on: Self.sample)
            testing = false
            // A key the service doesn't take is not worth keeping; any other trouble isn't the key's.
            var keep = true
            switch outcome {
            case let .success(translation):
                result = .done(translation)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            case let .failure(error):
                let problem = AIProblem(error)
                result = .failed(problem, AIClient.message(for: error, chinese: true))
                keep = problem != .key
            }
            guard store.kind == kind else { return }
            if keep { store.apiKey = key }
            if case .success = outcome { step = .choose }
        }
    }
}

/// The system's own paste button, as wide as the guide's others: pasting with it brings up no
/// question from iOS.
private struct PasteKeyButton: UIViewRepresentable {
    let paste: (String) -> Void

    func makeCoordinator() -> Target { Target() }

    func makeUIView(context: Context) -> UIPasteControl {
        let look = UIPasteControl.Configuration()
        look.displayMode = .iconAndLabel
        look.cornerStyle = .fixed
        look.cornerRadius = Card.radius
        look.baseBackgroundColor = Palette.solid
        look.baseForegroundColor = Palette.onSolid
        let control = UIPasteControl(configuration: look)
        control.target = context.coordinator
        return control
    }

    func updateUIView(_ control: UIPasteControl, context: Context) { context.coordinator.take = paste }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIPasteControl, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 300, height: proposal.height ?? 54)
    }

    final class Target: UIResponder {
        var take: (String) -> Void = { _ in }

        override init() {
            super.init()
            pasteConfiguration = UIPasteConfiguration(forAccepting: NSString.self)
        }

        override func paste(itemProviders: [NSItemProvider]) {
            _ = itemProviders.first { $0.canLoadObject(ofClass: String.self) }?.loadObject(ofClass: String.self) { text, _ in
                DispatchQueue.main.async { self.take(text ?? "") }
            }
        }
    }
}

// MARK: Pictures

/// The website's button to look for.
private struct WebButtonPicture: View {
    let title: String
    let symbol: String

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Color.blue, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(Brand.card, in: Card.shape)
            .accessibilityHidden(true)
    }
}

/// A new key on the website, with its copy button marked.
private struct KeyRowPicture: View {
    let key: String

    var body: some View {
        HStack {
            Text(key).font(.body.monospaced()).foregroundStyle(.secondary)
            Spacer()
            Label("复制", systemImage: "doc.on.doc").font(.subheadline.weight(.semibold)).foregroundStyle(.blue)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .overlay(Capsule().strokeBorder(.blue, lineWidth: 1.5))
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Brand.card, in: Card.shape)
        .accessibilityHidden(true)
    }
}
