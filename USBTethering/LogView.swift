import AppKit
import TetheringCore

/// 只读的日志区域：替代原脚本的终端输出
@MainActor
final class LogView: NSView {
    private let scrollView = NSTextView.scrollableTextView()
    private var textView: NSTextView { scrollView.documentView as! NSTextView }

    private static let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    init() {
        super.init(frame: .zero)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.borderType = .bezelBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true

        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.font = Self.font
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.backgroundColor = .textBackgroundColor

        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func append(_ entry: LogEntry) {
        let line = NSMutableAttributedString(
            string: Self.timeFormatter.string(from: entry.date) + "  ",
            attributes: [.font: Self.font, .foregroundColor: NSColor.tertiaryLabelColor]
        )
        line.append(NSAttributedString(
            string: entry.message + "\n",
            attributes: [.font: Self.font, .foregroundColor: Self.color(for: entry.level)]
        ))
        appendAndScroll(line)
    }

    /// 每次操作开始时插入的分隔行
    func appendSeparator(_ title: String) {
        let prefix = (textView.textStorage?.length ?? 0) > 0 ? "\n" : ""
        appendAndScroll(NSAttributedString(
            string: "\(prefix)── \(title) ──\n",
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
        ))
    }

    func clear() {
        textView.string = ""
    }

    private func appendAndScroll(_ string: NSAttributedString) {
        textView.textStorage?.append(string)
        textView.scrollToEndOfDocument(nil)
    }

    private static func color(for level: LogLevel) -> NSColor {
        switch level {
        case .info: .labelColor
        case .success: .systemGreen
        case .warning: .systemOrange
        case .error: .systemRed
        case .detail: .secondaryLabelColor
        }
    }
}
