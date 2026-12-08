import AppKit
import IndieDesignTokens
import SwiftUI

/// The colour of warning TEXT (notes, "Skipped", "second press" lines): the shared `status.warn` token
/// (AA as small text on the panel in light and dark; the system orange reads at about 2.2:1 on light).
enum WarningTextColor {
    static let nsColor = AgentBarColors.Token.warn.nsColor

    static let color = Color(nsColor: nsColor)
}
