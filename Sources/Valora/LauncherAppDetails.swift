import AppKit
import CoreServices
import SwiftUI

struct LauncherAppMetadata: Equatable, Sendable {
    var version: String?
    var created: Date?
    var lastOpened: Date?
    var byteCount: Int64?

    @concurrent static func read(_ app: LauncherApplication) async -> Self {
        guard !Task.isCancelled else { return Self() }
        let url = app.url.resolvingSymlinksInPath()
        let bundle = Bundle(url: url)
        let version = bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = bundle?.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let created = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
        var info = Self(version: version?.isEmpty == false ? version : build, created: created)
        guard !Task.isCancelled, let item = MDItemCreateWithURL(nil, url as CFURL) else { return info }
        info.lastOpened = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
        // Some metadata providers report the size of the directory entry for a package.
        // Only use an indexed total that can account for at least the enclosed executable.
        if let indexed = MDItemCopyAttribute(item, kMDItemFSSize) as? NSNumber,
           let executable = bundle?.executableURL,
           let executableSize = try? executable.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           let directorySize = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber {
            info.byteCount = packageBytes(indexed: indexed.int64Value, directory: directorySize.int64Value,
                                          executable: Int64(executableSize))
        }
        return info
    }

    static func packageBytes(indexed: Int64, directory: Int64, executable: Int64) -> Int64? {
        guard executable > 0, indexed > directory, indexed >= executable else { return nil }
        return indexed
    }
}

struct LauncherAppDetailsContent: View {
    var app: LauncherApplication?
    var icon: NSImage?
    var metadata: LauncherAppMetadata?

    var body: some View {
        if let app {
            GeometryReader { geometry in
                let iconSize = max(48, min(128, geometry.size.width * 0.4, geometry.size.height * 0.30))
                ScrollView {
                    VStack(spacing: 0) {
                        if let icon {
                            Image(nsImage: icon).resizable().scaledToFit()
                                .frame(width: iconSize, height: iconSize)
                                .accessibilityHidden(true)
                        }
                        Text(app.name)
                            .font(.system(size: 17, weight: .semibold))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .padding(.top, 20)
                        Text(metadata?.byteCount?.formatted(.byteCount(style: .file)) ?? " ")
                            .font(.callout).foregroundStyle(.secondary)
                            .padding(.top, 4)
                            .accessibilityHidden(metadata?.byteCount == nil)
                        VStack(spacing: 0) {
                            detail(app.openURL == nil ? "应用路径" : "设置路径", app.url.path, truncation: .middle)
                            Divider()
                            detail(app.openURL == nil ? "应用版本" : "组件版本", metadata?.version)
                            Divider()
                            detail("创建时间", date(metadata?.created))
                            if app.openURL == nil {
                                Divider()
                                detail("上次打开时间", date(metadata?.lastOpened))
                            }
                        }
                        .padding(.top, max(12, min(32, geometry.size.height * 0.06)))
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, max(12, min(32, geometry.size.height * 0.07)))
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
    }

    private func date(_ value: Date?) -> String? {
        value?.formatted(date: .numeric, time: .shortened)
    }

    private func detail(_ title: String, _ value: String?,
                        truncation: Text.TruncationMode = .tail) -> some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(.secondary).fixedSize()
            Spacer(minLength: 0)
            Text(value ?? "—").lineLimit(1).truncationMode(truncation)
                .help(value ?? "")
        }
        .font(.system(size: 12, weight: .medium))
        .frame(minHeight: 35)
        .accessibilityElement(children: .combine)
    }
}

@MainActor
final class LauncherAppDetails: NSView {
    typealias Reader = @Sendable (LauncherApplication) async -> LauncherAppMetadata
    private let read: Reader
    private let host = NSHostingView(rootView: LauncherAppDetailsContent())
    private(set) var loading: Task<Void, Never>?

    init(read: @escaping Reader = LauncherAppMetadata.read) {
        self.read = read
        super.init(frame: .zero)
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    required init?(coder: NSCoder) { nil }
    isolated deinit { loading?.cancel() }

    func select(_ app: LauncherApplication?, icon: NSImage? = nil) {
        guard host.rootView.app != app else { return }
        loading?.cancel()
        loading = nil
        guard let app else {
            host.rootView = LauncherAppDetailsContent()
            return
        }
        let icon = icon ?? LauncherApplicationIcon.load(app)
        host.rootView = LauncherAppDetailsContent(app: app, icon: icon)
        loading = Task { [weak self, read] in
            guard !Task.isCancelled else { return }
            let metadata = await read(app)
            guard !Task.isCancelled, let self, self.host.rootView.app == app else { return }
            self.host.rootView.metadata = metadata
            self.loading = nil
        }
    }

    func clear() { select(nil) }
}
