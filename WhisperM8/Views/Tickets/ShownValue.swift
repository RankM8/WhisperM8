/// Merkt sich, was eine Ansicht zuletzt gezeigt hat, ohne sie neu zu zeichnen.
///
/// Die Ansicht liest beim Zeichnen immer den frischen Wert und legt ihn hier
/// ab. Kommt eine Meldung, vergleicht sie damit und zeichnet nur bei einem
/// Unterschied neu. Ein gemerkter Wert wird so nie angezeigt: Er könnte aus
/// einer Zeit stammen, in der niemand auf Meldungen gehört hat.
@MainActor
final class ShownValue<Value: Equatable> {
    var value: Value?
}
