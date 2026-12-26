import SwiftUI
import UIKit

/// The guide for a new user, one thing on a page: turn the keyboard on, switch to it, done.
/// A page moves on by itself once iOS shows its thing is done, and only what is missing is
/// pointed out. The AI service is offered at the end, never in the way of typing.
struct OnboardingView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.scenePhase) private var scenePhase
    @State private var page = Page.turnOn
    /// Set on the way to Settings, so coming back can be told from a glance at another app.
    @State private var wentToSettings = false
    /// Back from Settings with the keyboard still off.
    @State private var stillOff = false
    let done: () -> Void

    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private enum Page { case turnOn, switchTo, ready }

    var body: some View {
        NavigationStack {
            Group {
                switch page {
                case .turnOn: TurnOnPage(stillOff: stillOff, openSettings: openSettings, later: done)
                case .switchTo: SwitchPage(openSettings: openSettings, back: { show(.turnOn) }, later: done)
                case .ready: ReadyPage(done: done)
                }
            }
            .pageBackground()
            .toolbar(.hidden, for: .navigationBar)
        }
        .background(KeyboardDismisser())
        .onAppear {
            store.refresh()
            // iOS may restart the app when its settings change: carry on where the user was.
            if store.fullAccess { page = .ready } else if store.keyboardAdded == true { page = .switchTo }
        }
        .onReceive(poll) { _ in
            store.refresh()
            advance()
        }
        .onChange(of: scenePhase) { phase in
            guard phase == .active, wentToSettings else { return }
            wentToSettings = false
            store.refresh()
            stillOff = store.keyboardAdded == false
            // When iOS doesn't say, the next page finds out.
            if page == .turnOn, store.keyboardAdded == nil { show(.switchTo) }
            advance()
        }
    }

    private func advance() {
        if page != .ready, store.fullAccess {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            show(.ready)
        } else if page == .turnOn, store.keyboardAdded == true {
            show(.switchTo)
        } else if page == .switchTo, store.keyboardAdded == false {
            stillOff = true
            show(.turnOn)
        }
    }

    private func show(_ next: Page) {
        withAnimation(.easeInOut(duration: 0.25)) { page = next }
    }

    private func openSettings() {
        wentToSettings = true
        Store.openSettings()
    }
}

// MARK: Pages

/// Both switches on one trip to Settings, with a picture of what to look for there.
private struct TurnOnPage: View {
    let stillOff: Bool
    let openSettings: () -> Void
    let later: () -> Void

    var body: some View {
        GuidePage(step: "第 1 步，共 2 步", title: "打开键盘") {
            if stillOff {
                GuideHint("ZnKeyboard 还没打开，再试一次：点「去打开」，照下面的图做。")
            }
            VStack(alignment: .leading, spacing: 10) {
                // Settings often opens at its first page instead of the app's own.
                Text("1. 如果看到的是设置首页").font(.body.weight(.medium))
                Text("往下滑，依次点\(Store.appSettingsPath.dropFirst().map { "「\($0)」" }.joined())。").foregroundStyle(.secondary)
                Text("2. 点「键盘」").font(.body.weight(.medium)).padding(.top, 8)
                KeyboardRowPicture()
                Text("3. 打开两个开关").font(.body.weight(.medium)).padding(.top, 8)
                SwitchesPicture()
                Text("打开第一个后，第二个才会出现。系统弹出提示时，点「允许」。").foregroundStyle(.secondary)
            }
            Text("「完全访问」用于翻译时联网。普通打字不需要，也不会上传你输入的内容。")
                .font(.footnote).foregroundStyle(.secondary)
        } actions: {
            GuideButton(title: "去打开", action: openSettings)
            GuideLater(action: later)
        }
    }
}

/// The keyboard comes up by itself; switching to ZnKeyboard ends the page.
private struct SwitchPage: View {
    @EnvironmentObject private var store: Store
    @State private var text = ""
    @State private var focus = 0
    /// Typed, or been here, a while and still nothing: only then is it worth saying what may be wrong.
    @State private var stillWaiting = false
    let openSettings: () -> Void
    let back: () -> Void
    let later: () -> Void

    var body: some View {
        GuidePage(step: "第 2 步，共 2 步", title: "切换到 ZnKeyboard") {
            (Text("按住键盘左下角的 ") + Text(Image(systemName: "globe")).foregroundColor(Brand.accent) + Text("，选 ZnKeyboard。"))
                .font(.title3)
            TryField(text: $text, placeholder: "点这里打开键盘", focus: focus)
                .padding(14)
                .background(Brand.card, in: Card.shape)
                .overlay(Card.shape.strokeBorder(Brand.accent, lineWidth: 1))
            if stillWaiting {
                GuideHint("还没跳到下一页？如果键盘上方有「翻译」按钮，说明已经切换成功，只差打开「允许完全访问」。")
                Button("去打开完全访问", action: openSettings)
                    .font(.body.weight(.semibold)).foregroundStyle(Brand.accent)
                    .frame(minHeight: 44)
            } else {
                Text("切换成功后会自动进入下一页。").font(.footnote).foregroundStyle(.secondary)
            }
            // iOS doesn't always say whether the keyboard is on; the user can see that it isn't.
            if store.keyboardAdded != true {
                Button("找不到 ZnKeyboard？回上一步打开", action: back)
                    .font(.body.weight(.semibold)).foregroundStyle(Brand.accent)
                    .frame(minHeight: 44)
            }
        } actions: {
            GuideLater(title: "先用起来，以后再说", action: later)
        }
        .onAppear { focus += 1 }
        .task(id: text.isEmpty) {
            stillWaiting = false
            try? await Task.sleep(nanoseconds: text.isEmpty ? 20_000_000_000 : 4_000_000_000)
            if !Task.isCancelled { stillWaiting = true }
        }
    }
}

/// Typing works. The AI service is an offer, and once it is connected, so is a try of it.
private struct ReadyPage: View {
    @EnvironmentObject private var store: Store
    @AppStorage(Store.connectStepKey) private var connectStep = ConnectAIPage.Step.choose
    let done: () -> Void

    var body: some View {
        GuidePage(step: nil, title: "可以打字了") {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 56)).foregroundStyle(.green)
                .accessibilityHidden(true)
            Text("在微信等 App 里打字时，按住 \(Image(systemName: "globe")) 就能切到 ZnKeyboard。").font(.title3)
            if !store.aiConfigured || (connectStep == .paste && store.kind != .openAICompatible) {
                NavigationLink { ConnectAIPage() } label: {
                    GuideOffer("连接 AI 服务", "可选。要用翻译和润色时再连接也行。")
                }
                .buttonStyle(.plain)
            } else if !store.readTried {
                NavigationLink { PracticePage() } label: {
                    GuideOffer("试一次翻译", "看看怎么读懂对方发来的外文。")
                }
                .buttonStyle(.plain)
            }
        } actions: {
            GuideButton(title: "开始使用", action: done)
        }
        .onAppear { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
    }
}

/// Copy a foreign message, translate it on the keyboard: done once, the feature is found.
struct PracticePage: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var focus = 0
    @State private var copied = false

    /// A message as a friend abroad might send it.
    private static let sample = "Are you free this weekend?"
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if store.readTried {
                    Label("成功了！在聊天里也这样用：长按对方的消息，点「拷贝」，回到输入框点「翻译刚复制的外文」。", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    if store.pasteAsks {
                        NavigationLink { PastePage() } label: { GuideOffer("不再询问粘贴", "改一个设置，以后翻译就不用每次确认。") }
                            .buttonStyle(.plain)
                    }
                    GuideButton(title: "完成") { dismiss() }
                } else {
                    Text("假设对方发来这句话：").foregroundStyle(.secondary)
                    HStack {
                        Text(Self.sample).font(.title3)
                        Spacer()
                        Button {
                            UIPasteboard.general.string = Self.sample
                            copied = true
                            focus += 1
                        } label: {
                            Text(copied ? "已复制" : "复制").foregroundStyle(Brand.onSolid)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Brand.solid)
                    }
                    .padding(16)
                    .background(Brand.card, in: Card.shape)
                    Text(copied
                         ? "在键盘上点「翻译刚复制的外文」。系统或键盘问是否允许时，点「同意」或「允许粘贴」（左边灰色的按钮）。"
                         : "先点「复制」。")
                    TryField(text: $text, placeholder: "键盘会在这里弹出", focus: focus)
                        .padding(14)
                        .background(Brand.card, in: Card.shape)
                }
            }
            .padding(20)
        }
        .pageBackground()
        .navigationTitle("试一次翻译")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .background(KeyboardDismisser())
        .onReceive(poll) { _ in store.refresh() }
    }
}

/// How to stop iOS asking before each translation of a copy. The app can't change it itself.
struct PastePage: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("翻译对方的消息要读取你复制的文字，iOS 默认每次都会问。改成「允许」后就不再问。")
                    .padding(.bottom, 8)
                Text("1. 点「从其他 App 粘贴」").font(.body.weight(.medium))
                HStack {
                    Text("从其他 App 粘贴")
                    Spacer()
                    Text("询问").foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 16).padding(.vertical, 13)
                .background(Brand.card, in: Card.shape)
                .accessibilityHidden(true)
                Text("2. 选「允许」").font(.body.weight(.medium)).padding(.top, 8)
                VStack(spacing: 0) {
                    choice("询问", picked: false)
                    Divider().padding(.leading, 16)
                    choice("拒绝", picked: false)
                    Divider().padding(.leading, 16)
                    choice("允许", picked: true)
                }
                .background(Brand.card, in: Card.shape)
                .accessibilityHidden(true)
                Text("看到的是设置首页或 App 列表？依次点\(Store.appSettingsPath.dropFirst().map { "「\($0)」" }.joined())。")
                    .foregroundStyle(.secondary).padding(.top, 8)
                Text(store.pasteAsks
                     ? "键盘只在你点「翻译刚复制的外文」或打开剪贴板时读取。"
                     : "没有「从其他 App 粘贴」这一项？先在键盘上翻译一次从别的 App 复制的文字，iOS 问过一次后它才会出现。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .safeAreaInset(edge: .bottom) {
            GuideButton(title: "去设置", action: Store.openSettings)
                .padding(.horizontal, 24).padding(.vertical, 8)
                .background(Brand.page)
        }
        .pageBackground()
        .navigationTitle("不再询问粘贴")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }

    private func choice(_ title: String, picked: Bool) -> some View {
        HStack {
            Text(title)
            Spacer()
            if picked { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(.blue) }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
}

// MARK: Pieces

/// A page of the guide: where the user is, one title, what to do, and the actions at the bottom.
struct GuidePage<Content: View, Actions: View>: View {
    let step: String?
    let title: String
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    if let step { Text(step).font(.subheadline).foregroundStyle(.secondary) }
                    Text(title).font(.largeTitle.weight(.bold)).accessibilityAddTraits(.isHeader)
                }
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24).padding(.top, 28).padding(.bottom, 16)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 4) { actions }
                .padding(.horizontal, 24).padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(Brand.page)
        }
    }
}

struct GuideButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.title3.weight(.semibold)).foregroundStyle(Brand.onSolid)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(Brand.solid, in: Card.shape)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Something more to set up, for whoever wants it.
private struct GuideOffer: View {
    let title: String
    let detail: String
    init(_ title: String, _ detail: String) { (self.title, self.detail) = (title, detail) }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold))
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(16)
        .background(Brand.card, in: Card.shape)
        .contentShape(Rectangle())
    }
}

struct GuideLater: View {
    var title = "以后再说"
    let action: () -> Void

    var body: some View {
        Button(title, action: action).font(.body).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 44)
    }
}

struct GuideHint: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Label(text, systemImage: "exclamationmark.circle.fill").font(.body).foregroundStyle(.orange)
    }
}

/// The 键盘 row of the app's page in Settings.
private struct KeyboardRowPicture: View {
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "keyboard").font(.footnote).foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(Color(.systemGray), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text("键盘")
            Spacer()
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .background(Brand.card, in: Card.shape)
        .accessibilityHidden(true)
    }
}

/// The two switches, turning on one after the other as the user will do it.
private struct SwitchesPicture: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var on = 0

    var body: some View {
        VStack(spacing: 0) {
            row("ZnKeyboard", on > 0)
            Divider().padding(.leading, 16).opacity(on > 0 ? 1 : 0)
            row("允许完全访问", on > 1).opacity(on > 0 ? 1 : 0)
        }
        .background(Brand.card, in: Card.shape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("ZnKeyboard 和允许完全访问，两个开关都打开")
        .task {
            if still { on = 2; return }
            while !Task.isCancelled {
                for value in 0...2 {
                    withAnimation(.easeInOut(duration: 0.25)) { on = value }
                    try? await Task.sleep(nanoseconds: value == 2 ? 3_000_000_000 : 900_000_000)
                    if Task.isCancelled { return }
                }
            }
        }
    }

    private func row(_ title: String, _ on: Bool) -> some View {
        HStack {
            Text(title)
            Spacer()
            Capsule().fill(on ? Color.green : Color(.systemGray4))
                .frame(width: 48, height: 29)
                .overlay(alignment: on ? .trailing : .leading) {
                    Circle().fill(.white).padding(2)
                }
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
    }
}
