import AppKit
import SwiftUI

struct LauncherAliasSettings: View {
    @ObservedObject var catalog: LauncherCatalog
    var enabled = true
    @State private var presentations: [String: LauncherApplication] = [:]

    var body: some View {
        let aliases = catalog.aliases.sorted {
            let lhs = presentations[$0.key]?.name ?? $0.key
            let rhs = presentations[$1.key]?.name ?? $1.key
            let order = lhs.localizedStandardCompare(rhs)
            return order == .orderedSame ? $0.key < $1.key : order == .orderedAscending
        }
        SettingsCard {
            Text("应用别名")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .frame(height: 41)
                .accessibilityAddTraits(.isHeader)

            if aliases.isEmpty {
                SettingsRule()
                Text("在启动台选中应用，点「编辑别名」即可添加。")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 41)
            }
            ForEach(aliases, id: \.key) { id, alias in
                SettingsRule()
                let app = presentations[id]
                let name = app?.name ?? id
                HStack(spacing: 8) {
                    LauncherAliasIcon(app: app)
                    Text(name).lineLimit(1).truncationMode(.middle).help(name)
                    Spacer(minLength: 8)
                    Text(alias).foregroundStyle(.secondary).lineLimit(1).help(alias)
                }
                .padding(.horizontal, 12)
                .frame(height: 41)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(name)
                .accessibilityValue(alias)
            }
        }
        .font(.system(size: 13.5))
        .task(id: enabled ? Set(catalog.aliases.keys) : []) {
            guard enabled, !catalog.aliases.isEmpty else { return }
            await catalog.refresh()
            guard !Task.isCancelled else { return }
            presentations = Dictionary(uniqueKeysWithValues: catalog.installedApplications().compactMap {
                catalog.aliases[$0.id] == nil ? nil : ($0.id, $0)
            })
        }
    }
}

private struct LauncherAliasIcon: View {
    let app: LauncherApplication?
    @State private var icon: NSImage?

    var body: some View {
        Group {
            if let icon { Image(nsImage: icon).resizable() }
            else { Image(systemName: "app").foregroundStyle(.secondary) }
        }
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
        .task(id: app?.url) { icon = app.map(LauncherApplicationIcon.load) }
    }
}
