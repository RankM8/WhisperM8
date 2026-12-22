import SwiftUI

// Sichtbare Auswahl im Kopf des Boards (WM8-91 Paket 3d): Ring wie an der
// gewählten Karte, ohne Hover. Die Auswahl „Ansichten“ steht in
// `TicketViewPicker.swift` (WM8-168).
//
// Kosten: Jeder Ring ist eine eigene kleine Ansicht, die nur `headerFocus`
// (und die Anmeldung des Board-Chats) liest. Bewegt sich die Auswahl im Kopf,
// werten nur die Ringe neu aus, nicht Kopf, Reiterzeile oder Board.

extension TicketHeaderContext {
    /// Derselbe Kopf wie im Fenster (`performTicketCommand`): „← Chats“ steht
    /// immer da, „→ Jarvis“ nur mit sichtbarem Board-Chat.
    @MainActor
    static func current(for model: TicketBoardViewModel) -> TicketHeaderContext {
        TicketHeaderContext(
            hasBack: true,
            hasBoardChat: model.windowID.flatMap { BoardChatInputs.shared.boardChat(in: $0) } != nil)
    }
}

struct TicketHeaderFocusRing: View {
    let item: TicketHeaderItem
    let model: TicketBoardViewModel
    var cornerRadius: CGFloat = 7

    var body: some View {
        if model.headerFocus != nil, model.headerItem(.current(for: model)) == item {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(AgentTheme.accent, lineWidth: 2)
                .padding(-3)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    /// Ring, solange Controller oder Tastatur diesen Knopf im Kopf gewählt haben.
    func ticketHeaderRing(_ item: TicketHeaderItem, model: TicketBoardViewModel, cornerRadius: CGFloat = 7) -> some View {
        overlay { TicketHeaderFocusRing(item: item, model: model, cornerRadius: cornerRadius) }
    }
}

/// Lage des Knopfs „Ansichten“, für die Auswahl darunter (WM8-168).
struct TicketMorePickerAnchorKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}
