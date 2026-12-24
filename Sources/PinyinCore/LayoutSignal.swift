import Foundation

/// Tells the other side, app or keyboard, that the layout or how to translate (the language and
/// style) was changed: both can be on screen at once, and shared defaults don't say when the other
/// process writes them. Carries no data.
public final class LayoutSignal {
    private static let name = "com.oprfelix.znkeyboard.layoutChanged" as CFString
    private let onChange: () -> Void

    public static func post() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name), nil, nil, true)
    }

    /// [onChange] runs on the main thread, for this process's own posts too.
    public init(_ onChange: @escaping () -> Void) {
        self.onChange = onChange
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                Unmanaged<LayoutSignal>.fromOpaque(observer).takeUnretainedValue().received()
            }, Self.name, nil, .deliverImmediately)
    }

    deinit {
        CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque())
    }

    private func received() {
        // The signal can overtake the value written just before it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.onChange() }
    }
}
