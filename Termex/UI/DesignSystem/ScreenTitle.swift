import SwiftUI

extension View {
    /// The title of a list that fills the screen: large, in one row with the toolbar buttons, so that
    /// no empty row stands above it. A sheet with Cancel and Save keeps the inline title.
    func screenTitleStyle() -> some View {
        toolbarTitleDisplayMode(.inlineLarge)
    }
}
