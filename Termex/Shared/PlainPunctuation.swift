import SwiftUI
import UIKit

extension View {
    /// Keeps typed quotes and hyphens as they are in the command fields of this screen. SwiftUI has
    /// no setting for smart punctuation, which turns them into characters that a shell does not
    /// know, so the system field is set as soon as editing begins. A field counts as a command field
    /// when its autocorrection is off.
    func plainPunctuationInCommandFields() -> some View {
        onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
            guard let field = note.object as? UITextField,
                  field.autocorrectionType == .no, field.smartDashesType != .no else { return }
            field.smartQuotesType = .no
            field.smartDashesType = .no
            field.reloadInputViews()
        }
        .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification)) { note in
            guard let view = note.object as? UITextView,
                  view.autocorrectionType == .no, view.smartDashesType != .no else { return }
            view.smartQuotesType = .no
            view.smartDashesType = .no
            view.reloadInputViews()
        }
    }
}
