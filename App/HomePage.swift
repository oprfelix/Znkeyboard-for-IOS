import PinyinCore
import SwiftUI

/// Where the home page leads.
enum Route: Hashable { case ai, fuzzy, phrases, typing, about, appIcon, performance, practice, paste, connect }

/// Everything used often on one page: the languages, the layout and a tile for each feature, with
/// a field to try the keyboard always at hand. What is set once is a level down.
struct HomePage: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var guiding: Bool
    @State private var path: [Route] = []
    @State private var askingForKey = false
    @State private var text = ""
    @State private var focusTry = 0
    /// Opened once, the offer to try reading a foreign message is not made again.
    @AppStorage("practiceOffered") private var practiceOffered = false
    @AppStorage(Store.connectStepKey) private var connectStep = ConnectAIPage.Step.choose
    @AppStorage("pasteOffered") private var pasteOffered = false

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    status.padding(.bottom, 4)
                    languages
                    layout
                    tiles
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) { tryBar }
            .pageBackground()
            .navigationTitle("ZnKeyboard")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { path = [.about] } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("设置与关于")
                }
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .ai: AIServicePage()
                case .fuzzy: FuzzyPage()
                case .phrases: PhrasesPage()
                case .typing: TypingPage()
                case .about: AboutPage()
                case .appIcon: AppIconPage()
                case .performance: PerfView()
                case .practice: PracticePage().onAppear { practiceOffered = true }
                case .connect: ConnectAIPage()
                case .paste: PastePage().onAppear { pasteOffered = true }
                }
            }
            .onChange(of: store.translate) { _ in selectionTick() }
            .onChange(of: store.reading) { _ in selectionTick() }
            .alert("先连接 AI 服务", isPresented: $askingForKey) {
                Button("稍后", role: .cancel) {}
                Button("去连接") { path = [.connect] }
            } message: {
                Text("翻译使用你自己的 AI 服务，连接后就能选择语言。")
            }
        }
    }

    // MARK: Status

    /// A quiet line when all is ready, leading to the AI service; a card with the next step when
    /// something is missing.
    @ViewBuilder
    private var status: some View {
        if !store.fullAccess {
            Button { guiding = true } label: {
                store.keyboardAdded == true
                    ? notice("还差一步", "切到 ZnKeyboard，并允许完全访问", action: "继续")
                    : notice("键盘还没打开", "只要两步，就能用 ZnKeyboard 打字", action: "去打开")
            }
            .buttonStyle(.plain)
        } else if !store.aiConfigured {
            Button { path = [.connect] } label: {
                notice("还没连接 AI 服务", "连接后才能翻译和润色，只要三步", action: "去连接")
            }
            .buttonStyle(.plain)
        } else if connectStep == .paste, store.kind != .openAICompatible {
            // The key is kept but has not translated yet: no credit, or no connection.
            Button { path = [.connect] } label: {
                notice("AI 服务还没连好", "Key 已保存，还没试成功", action: "继续")
            }
            .buttonStyle(.plain)
        } else if store.pasteAsks, !pasteOffered {
            Button { path = [.paste] } label: {
                notice("翻译时总要确认粘贴？", "改一个设置，以后就不问了", action: "不再询问", isOffer: true)
            }
            .buttonStyle(.plain)
        } else if !store.readTried, !practiceOffered {
            Button { path = [.practice] } label: {
                notice("试一次翻译", "看看怎么读懂对方发来的外文", action: "试试", isOffer: true)
            }
            .buttonStyle(.plain)
        } else {
            Button { path = [.ai] } label: {
                HStack(spacing: 7) {
                    Circle().fill(.green).frame(width: 7, height: 7)
                    Text("已就绪 · \(Store.providerName(store.kind))").font(.subheadline)
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                }
                .foregroundStyle(.secondary)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 4)
            .accessibilityLabel("AI 服务，\(Store.providerName(store.kind))，已就绪")
        }
    }

    private func notice(_ title: String, _ detail: String, action: String, isOffer: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: isOffer ? "sparkles" : "exclamationmark.circle.fill").font(.title3)
                .foregroundStyle(isOffer ? Brand.accent : .orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(action).font(.subheadline.weight(.semibold)).foregroundStyle(isOffer ? Brand.onSolid : .white)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .glass(Capsule(), tint: isOffer ? Brand.solid : .orange, interactive: true)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Brand.card, in: Card.shape)
        .contentShape(Rectangle())
    }

    // MARK: Languages

    /// The two directions the app translates; a tap on a language changes it. Only the target is
    /// chosen: the AI reads whatever language the user writes or receives.
    private var languages: some View {
        VStack(spacing: 14) {
            languageLine("我写的", $store.translate)
            styles
            Rectangle().fill(.primary.opacity(0.08)).frame(height: 0.5)
            languageLine("收到的", $store.reading)
        }
        .padding(18)
        .background(Brand.card, in: Card.shape)
    }

    /// How what the user writes should sound once translated.
    @ViewBuilder
    private var styles: some View {
        if typeSize.isAccessibilitySize {
            HStack {
                Text("风格").font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Picker("翻译风格", selection: $store.translateStyle) {
                    ForEach(TranslateStyle.allCases, id: \.self) { Text($0.chineseName).tag($0) }
                }
                .tint(Brand.accent)
            }
        } else {
            HStack(spacing: 6) {
                ForEach(TranslateStyle.allCases, id: \.self) { style in
                    let picked = style == store.translateStyle
                    Button { store.translateStyle = style } label: {
                        Text(style.chineseName).font(.subheadline.weight(picked ? .semibold : .regular))
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .foregroundStyle(picked ? Brand.accent : Color.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                            .background(picked ? Brand.tint : Color.primary.opacity(0.04), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("翻译风格，\(style.chineseName)")
                    .accessibilityAddTraits(picked ? .isSelected : [])
                }
            }
        }
    }

    private func languageLine(_ title: String, _ value: Binding<TranslateLanguage>) -> some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.footnote).foregroundStyle(.secondary)
                // Very large text leaves room for the title and the language only.
                if !typeSize.isAccessibilitySize { Text("任意语言").font(.body) }
            }
            // Beside the text, not midway to the pill, so the two arrows line up.
            if !typeSize.isAccessibilitySize {
                Image(systemName: "arrow.right").font(.subheadline.weight(.semibold)).foregroundStyle(Brand.accent)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            languagePicker(title, value)
        }
    }

    @ViewBuilder
    private func languagePicker(_ title: String, _ value: Binding<TranslateLanguage>) -> some View {
        let pill = HStack(spacing: 6) {
            Text(value.wrappedValue.chineseName).font(.body.weight(.semibold)).lineLimit(1).fixedSize()
            Image(systemName: "chevron.down").font(.caption2.weight(.bold)).opacity(0.8)
        }
        .foregroundStyle(Brand.onSolid)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .glass(Capsule(), tint: Brand.solid, interactive: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title)翻译成\(value.wrappedValue.chineseName)")
        if store.aiConfigured {
            Menu {
                Picker(title, selection: value) {
                    ForEach(TranslateLanguage.all, id: \.self) { Text($0.chineseName).tag($0) }
                }
            } label: { pill }
            .buttonStyle(.plain)
        } else {
            Button { askingForKey = true } label: { pill }.buttonStyle(.plain)
        }
    }

    // MARK: Layout

    private var layout: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                layoutChoice("全键盘", "keyboard", nineKey: false)
                layoutChoice("九宫格", "square.grid.3x3", nineKey: true)
            }
            .padding(5)
            .background(Brand.card, in: Card.shape)
            Text("打字时长按键盘上的「中」（九宫格里是「中/英」），也可以切换。")
                .font(.footnote).foregroundStyle(.secondary)
                .padding(.horizontal, 6)
        }
        .padding(.bottom, 4)
    }

    private func layoutChoice(_ title: String, _ symbol: String, nineKey: Bool) -> some View {
        let selected = store.nineKey == nineKey
        return Button {
            if !selected { selectionTick() }
            store.nineKey = nineKey
        } label: {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Brand.accent : Color.secondary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(selected ? Brand.tint : .clear, in: RoundedRectangle(cornerRadius: Card.radius - 5, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Tiles

    private var tiles: some View {
        // One column when the text is set very large, or the names would be cut.
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: typeSize.isAccessibilitySize ? 1 : 2)
        return LazyVGrid(columns: columns, spacing: 12) {
            Button {
                selectionTick()
                store.aiRerank.toggle()
            } label: {
                FeatureTile(title: "AI 整句排序", symbol: "sparkles", value: store.aiRerank ? "已开启" : "已关闭", lit: store.aiRerank)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("AI 整句排序")
            .accessibilityValue(store.aiRerank ? "已开启" : "已关闭")
            .accessibilityAddTraits(.isButton)
            tile("模糊音", "waveform", "\(FuzzyRules.labelled.filter { store.fuzzyRules.contains($0.rule) }.count) 组", .fuzzy)
            tile("常用语", "text.bubble.fill", "\(store.phrases.count) 条", .phrases)
            tile("输入与手感", "hand.tap.fill", "\(typingOn) 项开启", .typing)
        }
    }

    private var typingOn: Int {
        [store.autoCapitalize, store.doubleSpace, store.haptics, store.keySound, store.keyPopup, store.adaptiveTouch].filter { $0 }.count
    }

    private func tile(_ title: String, _ symbol: String, _ value: String, _ route: Route) -> some View {
        NavigationLink(value: route) {
            FeatureTile(title: title, symbol: symbol, value: value, leads: true)
        }
        .buttonStyle(.plain)
    }

    // MARK: Try it

    /// Above the keyboard once it is up, so a change can be tried without leaving the page.
    private var tryBar: some View {
        HStack(alignment: .top, spacing: 10) {
            TryField(text: $text, placeholder: "切到 ZnKeyboard，打几个字试试", focus: focusTry)
            if text.isEmpty {
                Image(systemName: "keyboard").foregroundStyle(Brand.accent).accessibilityHidden(true)
            } else {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空")
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .contentShape(Rectangle())
        .onTapGesture { focusTry += 1 }
        // Solid: over the dark tile, glass turned grey and the text was hard to read.
        .background(Brand.card, in: Card.shape)
        .overlay(Card.shape.strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }
}

/// A feature on the home page: solid while it is on, or with a chevron when it leads to a page.
struct FeatureTile: View {
    let title: String
    let symbol: String
    let value: String
    var lit = false
    var leads = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: symbol).font(.title3.weight(.medium))
                    .foregroundStyle(lit ? Brand.onSolid : (leads ? Brand.accent : Color.secondary))
                Spacer()
                if leads {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 14)
            Text(title).font(.body.weight(.semibold))
            Text(value).font(.footnote).foregroundStyle(lit ? Brand.onSolid.opacity(0.75) : Color.secondary)
                .padding(.top, 2)
        }
        .foregroundStyle(lit ? Brand.onSolid : Color.primary)
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
        .background(lit ? Brand.solid : Brand.card, in: Card.shape)
        .contentShape(Rectangle())
    }
}

/// How typing behaves and how the keys feel: set once.
struct TypingPage: View {
    @EnvironmentObject private var store: Store

    /// What AI 整句排序 does, or once on, how long the keyboard took per keystroke.
    private var aiRerankNote: String {
        let stats = SharedSettings.aiRerankStats
        if store.aiRerank, stats.calls > 0 {
            return String(format: "AI 整句排序：已排序 %d 次按键，平均每次 %.1f 毫秒。", stats.calls, stats.millis / Double(stats.calls))
        }
        return "AI 整句排序用手机上的语言模型给整句候选重新排序，不联网。"
    }

    var body: some View {
        List {
            Section {
                Toggle(isOn: $store.aiRerank) { Label("AI 整句排序（实验）", systemImage: "sparkles").labelStyle(.tile) }
                Toggle(isOn: $store.autoCapitalize) { Label("英文句首大写", systemImage: "shift.fill").labelStyle(.tile) }
                Toggle(isOn: $store.doubleSpace) { Label("双击空格输入句号", systemImage: "space").labelStyle(.tile) }
            } header: {
                Text("输入")
            } footer: {
                Text(aiRerankNote)
            }
            Section {
                Toggle(isOn: $store.haptics) { Label("按键振动", systemImage: "iphone.radiowaves.left.and.right").labelStyle(.tile) }
                Toggle(isOn: $store.keySound) { Label("按键声音", systemImage: "speaker.wave.2.fill").labelStyle(.tile) }
                Toggle(isOn: $store.keyPopup) { Label("按键气泡", systemImage: "bubble.middle.bottom.fill").labelStyle(.tile) }
                Toggle(isOn: $store.adaptiveTouch) { Label("按键学习", systemImage: "hand.point.up.left.fill").labelStyle(.tile) }
            } header: {
                Text("触控与手感")
            } footer: {
                Text("振动和声音需要完全访问。")
            }
            Section {
                NavigationLink(value: Route.paste) { Label("不再询问粘贴", systemImage: "doc.on.clipboard").labelStyle(.tile) }
            }
        }
        .pageBackground()
        .navigationTitle("输入与手感")
        .navigationBarTitleDisplayMode(.inline)
    }
}
