/// The local app and its Dock helper share their own notification namespace.
/// Opening or closing this dashboard must not affect other XDial installations.
enum XDialBuildIdentity {
    static let settingsDockActivationNotification = "com.wangbax.xdial.local.settings-dock.activate"
    static let settingsDockDismissalNotification = "com.wangbax.xdial.local.settings-dock.dismiss"
}
