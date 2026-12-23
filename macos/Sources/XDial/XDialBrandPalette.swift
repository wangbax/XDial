import AppKit

/// Fixed brand colors shared by generated assets and the adaptive UI palette.
/// Keep raw values here so the app icon generator cannot drift into a separate
/// color system from the SwiftUI surfaces.
enum XDialBrandPalette {
    #if XDIAL_LOCAL
    // The standalone app and its Dock helper use the same mineral teal palette.
    static let accentLightHex: UInt32 = 0x007F78
    static let accentDarkHex: UInt32 = 0x49D6C7
    static let accentHighContrastLightHex: UInt32 = 0x00554E
    static let accentHighContrastDarkHex: UInt32 = 0x91FFF1

    static let selectionLightHex: UInt32 = 0x00776F
    static let selectionDarkHex: UInt32 = 0x4BDFD0
    static let selectionHighContrastLightHex: UInt32 = 0x00493F
    static let selectionHighContrastDarkHex: UInt32 = 0x9EFFF4
    #else
    static let accentLightHex: UInt32 = 0x3F5C69
    static let accentDarkHex: UInt32 = 0xA2B3BC
    static let accentHighContrastLightHex: UInt32 = 0x304A56
    static let accentHighContrastDarkHex: UInt32 = 0xC7D4DA

    static let selectionLightHex: UInt32 = 0x46555C
    static let selectionDarkHex: UInt32 = 0xA9B0B3
    static let selectionHighContrastLightHex: UInt32 = 0x343C40
    static let selectionHighContrastDarkHex: UInt32 = 0xD6DADC
    #endif

    #if XDIAL_LOCAL
    static let successLightHex: UInt32 = 0x128257
    static let successDarkHex: UInt32 = 0x62D8A3
    static let dangerLightHex: UInt32 = 0xD63840
    static let dangerDarkHex: UInt32 = 0xFF8188
    static let downloadLightHex: UInt32 = 0x2478EC
    static let downloadDarkHex: UInt32 = 0x76AAFF
    static let downloadHighContrastLightHex: UInt32 = 0x124989
    static let downloadHighContrastDarkHex: UInt32 = 0xC2DDFF
    static let uploadLightHex: UInt32 = 0x7255D9
    static let uploadDarkHex: UInt32 = 0xAC98FF
    static let uploadHighContrastLightHex: UInt32 = 0x452F93
    static let uploadHighContrastDarkHex: UInt32 = 0xE0D7FF
    static let durationLightHex: UInt32 = 0xBC6B0E
    static let durationDarkHex: UInt32 = 0xFFBB74
    static let durationHighContrastLightHex: UInt32 = 0x834504
    static let durationHighContrastDarkHex: UInt32 = 0xFFE3BB
    #else
    static let successLightHex: UInt32 = 0x3D5D46
    static let successDarkHex: UInt32 = 0x91AD98
    static let dangerLightHex: UInt32 = 0x884139
    static let dangerDarkHex: UInt32 = 0xD98C7D
    #endif
    static let successHighContrastLightHex: UInt32 = 0x2F4C36
    static let successHighContrastDarkHex: UInt32 = 0xB8CCBC

    static let warningLightHex: UInt32 = 0x79551F
    static let warningDarkHex: UInt32 = 0xD0A562
    static let warningHighContrastLightHex: UInt32 = 0x64440F
    static let warningHighContrastDarkHex: UInt32 = 0xE4C083

    static let dangerHighContrastLightHex: UInt32 = 0x6F2C25
    static let dangerHighContrastDarkHex: UInt32 = 0xEFB0A4

    #if XDIAL_LOCAL
    static let proxyOnlyLightHex: UInt32 = 0x684AC9
    static let proxyOnlyDarkHex: UInt32 = 0xBBA7FF
    static let proxyOnlyHighContrastLightHex: UInt32 = 0x501E92
    static let proxyOnlyHighContrastDarkHex: UInt32 = 0xE3CAFF

    static let canvasLightHex: UInt32 = 0xF2F4F7
    static let canvasDarkHex: UInt32 = 0x14171D
    static let canvasHighContrastLightHex: UInt32 = 0xE8EDF1
    static let canvasHighContrastDarkHex: UInt32 = 0x090A0B

    static let surfaceLightHex: UInt32 = 0xFFFFFF
    static let surfaceDarkHex: UInt32 = 0x1D2129
    static let surfaceHighContrastLightHex: UInt32 = 0xFFFFFF
    static let surfaceHighContrastDarkHex: UInt32 = 0x181C23

    static let elevatedLightHex: UInt32 = 0xF7F9FB
    static let elevatedDarkHex: UInt32 = 0x262B35
    static let elevatedHighContrastLightHex: UInt32 = 0xF2F5F7
    static let elevatedHighContrastDarkHex: UInt32 = 0x242830

    static let dividerLightHex: UInt32 = 0xDFE4EB
    static let dividerDarkHex: UInt32 = 0x353C49
    static let dividerHighContrastLightHex: UInt32 = 0x8492A4
    static let dividerHighContrastDarkHex: UInt32 = 0x828EA2

    static let textPrimaryLightHex: UInt32 = 0x161D29
    static let textPrimaryDarkHex: UInt32 = 0xF0F3F9
    static let textPrimaryHighContrastLightHex: UInt32 = 0x080F19
    static let textPrimaryHighContrastDarkHex: UInt32 = 0xFFFFFF

    static let textSecondaryLightHex: UInt32 = 0x536178
    static let textSecondaryDarkHex: UInt32 = 0xB1BCD0
    static let textSecondaryHighContrastLightHex: UInt32 = 0x293950
    static let textSecondaryHighContrastDarkHex: UInt32 = 0xE4EBF8

    static let disabledLightHex: UInt32 = 0x66758A
    static let disabledDarkHex: UInt32 = 0x97A4BC
    static let disabledHighContrastLightHex: UInt32 = 0x435066
    static let disabledHighContrastDarkHex: UInt32 = 0xC4D0DC

    static let iconHub = color(0xBCEFE9)
    #else
    // 暮紫：只表示“仅本机 SOCKS5、不接管系统”的连接。
    static let proxyOnlyLightHex: UInt32 = 0x5A5182
    static let proxyOnlyDarkHex: UInt32 = 0xB3AAD8
    static let proxyOnlyHighContrastLightHex: UInt32 = 0x463D6C
    static let proxyOnlyHighContrastDarkHex: UInt32 = 0xD2CBEE

    static let canvasLightHex: UInt32 = 0xEFF2F3
    static let canvasDarkHex: UInt32 = 0x1B1E20
    static let canvasHighContrastLightHex: UInt32 = 0xE8EBED
    static let canvasHighContrastDarkHex: UInt32 = 0x131618

    static let surfaceLightHex: UInt32 = 0xF8F9F9
    static let surfaceDarkHex: UInt32 = 0x23272A
    static let surfaceHighContrastLightHex: UInt32 = 0xF9FAFA
    static let surfaceHighContrastDarkHex: UInt32 = 0x292E31

    static let elevatedLightHex: UInt32 = 0xFFFFFF
    static let elevatedDarkHex: UInt32 = 0x2B3033
    static let elevatedHighContrastLightHex: UInt32 = 0xFFFFFF
    static let elevatedHighContrastDarkHex: UInt32 = 0x343A3E

    static let dividerLightHex: UInt32 = 0xA4AFB5
    static let dividerDarkHex: UInt32 = 0x454C50
    static let dividerHighContrastLightHex: UInt32 = 0x858F94
    static let dividerHighContrastDarkHex: UInt32 = 0x717B80

    static let textPrimaryLightHex: UInt32 = 0x1C2327
    static let textPrimaryDarkHex: UInt32 = 0xEDF0F1
    static let textPrimaryHighContrastLightHex: UInt32 = 0x111416
    static let textPrimaryHighContrastDarkHex: UInt32 = 0xFFFFFF

    static let textSecondaryLightHex: UInt32 = 0x4D5960
    static let textSecondaryDarkHex: UInt32 = 0xADB4B8
    static let textSecondaryHighContrastLightHex: UInt32 = 0x3D474C
    static let textSecondaryHighContrastDarkHex: UInt32 = 0xD6DCDF

    static let disabledLightHex: UInt32 = 0x7D888E
    static let disabledDarkHex: UInt32 = 0x747C80
    static let disabledHighContrastLightHex: UInt32 = 0x778186
    static let disabledHighContrastDarkHex: UInt32 = 0x98A1A5

    static let iconHub = color(0xE2E7EA)
    #endif

    static let accent = color(accentLightHex)
    static let accentHighlight = color(accentDarkHex)
    static let selection = color(selectionLightHex)
    static let success = color(successLightHex)
    static let danger = color(dangerLightHex)
    static let surface = color(surfaceLightHex)
    static let divider = color(dividerLightHex)
    static let textPrimary = color(textPrimaryLightHex)
    static let textSecondary = color(textSecondaryLightHex)
    static let disabled = color(disabledLightHex)

    static func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}
