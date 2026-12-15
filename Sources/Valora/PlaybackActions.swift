/// Only the adapter boundary serializes these identifiers.
enum MediaCommand: Int {
    case playPause = 2
    case next = 4
    case previous = 5
}

@MainActor
extension AppModel {
    func send(_ command: MediaCommand) {
        media?.command(command)
    }

    func seek(to seconds: Double) {
        media?.seek(seconds)
    }

    func refreshAudioOutput() {
        audio?.refresh()
    }

    func setVolume(_ value: Double, expectedUID: String) {
        audio?.setVolume(value, expectedUID: expectedUID)
    }

    func toggleMute() {
        audio?.toggleMute()
    }
}
