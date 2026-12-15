import SwiftUI
import AppKit
import ReferenceCore

/// Shared player layout; lock screen opts out of physical-notch padding.
struct MusicPlayerContent:View {
    let model: AppModel
    let settings: RevivalSettings
    @ObservedObject private var updates: PlaybackViewUpdates
    let width:CGFloat
    let compensatesForNotch:Bool
    let active:Bool
    var translucent=false
    /// Lock-card ink palette; only consulted when `translucent` is set.
    var palette: LockCardPalette? = nil
    @Binding var showsVolume:Bool
    var onShowMonitor: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    private var displayArtist:String { model.artist.replacingOccurrences(of:" - Topic",with:"").trimmingCharacters(in:.whitespacesAndNewlines) }

    init(model: AppModel, settings: RevivalSettings, width: CGFloat, compensatesForNotch: Bool,
         active: Bool, translucent: Bool = false, palette: LockCardPalette? = nil,
         showsVolume: Binding<Bool>, onShowMonitor: (() -> Void)? = nil) {
        self.model = model
        self.settings = settings
        self.updates = model.playerUpdates
        self.width = width
        self.compensatesForNotch = compensatesForNotch
        self.active = active
        self.translucent = translucent
        self.palette = palette
        self._showsVolume = showsVolume
        self.onShowMonitor = onShowMonitor
    }

    var outputButton: PlayerOutputButton {
        PlayerOutputButton(model: model, showsVolume: $showsVolume,
                           ink: translucent ? (palette?.secondary ?? Color.white.opacity(0.7)) : .gray)
    }

    var body:some View {
        let trackID = model.playbackSource.bundleIdentifier+"\u{0}"+model.title+"\u{0}"+model.artist+"\u{0}"+model.album
        VStack(spacing:8) {
                HStack(alignment:.top,spacing:11.5){
                    TransitioningArtwork(image:model.artwork,identity:model.artworkIdentity,size:56,cornerRadius:12,enabled:!settings.musicPreferences.disableArtworkFlip)
                        .scaleEffect(model.playing ? 1:0.85)
                        .animation(reducedMotion ? .easeOut(duration:0.12):.spring(duration:0.6,bounce:0.4),value:model.playing)
                    // MarqueeText records in 0x1000d8bb0: title 13.5 semibold,
                    // artist 13 medium, kerning .05, shared text cycle duration.
                    PlayerTitle(model: model, title: model.displayTitle, artist: displayArtist, active: active,
                                artistColor: translucent ? NSColor(palette?.secondary ?? .white.opacity(0.7)) : NSColor.gray.withAlphaComponent(0.85))
                        .id(trackID)
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .padding(.top,compensatesForNotch ? 23:11)
                        .contentShape(Rectangle())
                        .accessibilityAction(named: "打开当前播放软件") { model.openCurrentMediaSource() }
                        .help("双击打开当前播放软件")
                    PlayerWaveform(model:model, active:active, translucent:translucent, palette:palette).frame(width:24,height:24)
                        .padding(.top,compensatesForNotch ? 16:8)
                        .padding(.leading,4).padding(.trailing,6)
                }.padding(.bottom,translucent ? 0:4)
                MediaProgressView(model:model,settings:settings,playback:model.progress,trackWidth:width-42,translucent:translucent,palette:palette).id(trackID)
                ZStack(alignment:.trailing) {
                  HStack(spacing:32){
                    MediaButton(symbol:"backward.fill",label:"上一首",size:23){model.send(.previous)}.disabled(!model.previewMode && !model.playbackSource.canSkip)
                    MediaButton(symbol:model.playing ? "pause.fill":"play.fill",label:model.playing ? "暂停":"播放",size:23){model.send(.playPause)}.disabled(!model.previewMode && !model.playbackSource.canControl)
                    MediaButton(symbol:"forward.fill",label:"下一首",size:23){model.send(.next)}.disabled(!model.previewMode && !model.playbackSource.canSkip)
                  }.frame(maxWidth:.infinity)
                  outputButton
                }
                .overlay(alignment: .leading) {
                    if let onShowMonitor {
                        PlayerAccessoryButton(symbol: SettingsPage.systemMonitor.symbol, action: onShowMonitor)
                            .accessibilityLabel("查看监控")
                            .help("查看监控")
                    }
                }
                if showsVolume {
                    OutputVolumeView(model:model).padding(.horizontal,8).frame(height:24)
                        .transition(.opacity.combined(with:.offset(y:-6)))
                }
        }
    }
}

/// Keep the double-click closure inside the title so refreshing transport
/// controls does not invalidate the marquee's text measurements.
private struct PlayerTitle: View {
    let model: AppModel
    let title: String
    let artist: String
    let active: Bool
    let artistColor: NSColor

    var body: some View {
        MusicMarqueePair(title: title, artist: artist, active: active, artistColor: artistColor,
                         onDoubleClick: { model.openCurrentMediaSource() })
    }
}

/// The output route affects the accessory, while expanding its row still
/// changes the geometry of the enclosing player.
struct PlayerOutputButton: View {
    let model: AppModel
    @Binding var showsVolume: Bool
    let ink: Color
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        let route = model.audioOutputStore.route
        PlayerAccessoryButton(symbol: route.symbol, selected: showsVolume, ink: ink) {
            model.refreshAudioOutput()
            withAnimation(reducedMotion ? .easeOut(duration:0.12) : .spring(duration:0.45,bounce:0.1)) {
                showsVolume.toggle()
            }
        }
        .accessibilityLabel("音频输出："+(route.name.isEmpty ? "不可用":route.name))
        .accessibilityValue(showsVolume ? "音量已展开":"音量已收起")
        .help("显示或隐藏音量控制")
    }
}

/// Matches the two buttons flanking the centered playback controls.
private struct PlayerAccessoryButton: View {
    let symbol: String
    var selected = false
    var ink = Color.gray
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .imageScale(.medium)
                .frame(width: 20, height: 20)
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(ink)
                .frame(width: 46, height: 44)
                .background(selected || hovered ? Color.white.opacity(0.1) : .clear,
                            in: RoundedRectangle(cornerRadius: 16))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
