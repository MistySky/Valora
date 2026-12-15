#if VALORA_DEVELOPMENT
@MainActor
private final class PreviewCalendarAuthorization: CalendarAuthorizationProviding {
    let status = CalendarAccess.fullAccess

    func requestFullAccess(_ completion: @escaping @MainActor (CalendarAccess) -> Void) {
        completion(status)
    }
}

extension AppPermissions {
    /// Each preview owns its login state. Activation keeps that state intact.
    static func preview() -> AppPermissions {
        AppPermissions(
            bluetooth: .authorized,
            loginItem: .notRegistered,
            calendar: .fullAccess,
            bluetoothRequest: {},
            openBluetoothSettings: {},
            loginRegister: { $0(.enabled) },
            loginUnregister: { $0(.notRegistered) },
            openLoginSettings: {},
            calendarProvider: PreviewCalendarAuthorization(),
            openCalendarSettings: {})
    }
}
#endif
