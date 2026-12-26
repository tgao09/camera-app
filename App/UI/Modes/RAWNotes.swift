import SwiftUI

extension View {
    /// Explains RAW once, before it is used for the first time. Set `asked` to show it. Both closures get its value back.
    func rawNotes<Value: Sendable>(_ model: AppModel, asked: Binding<Value?>, use: @escaping (Value) -> Void,
                                   cancel: @escaping (Value) -> Void = { _ in }) -> some View {
        let isAsking = Binding { asked.wrappedValue != nil } set: { if !$0 { asked.wrappedValue = nil } }
        return alert("Before you use RAW", isPresented: isAsking, presenting: asked.wrappedValue) { value in
            Button("Use RAW") {
                model.settings.hasReadRAWNotes = true
                use(value)
            }
            Button("Cancel", role: .cancel) { cancel(value) }
        } message: { _ in
            Text("""
            It needs grading in an editor that reads ProRes RAW.
            There is no stabilization.
            48 and 200 mm are off, because the whole sensor is recorded.
            """)
        }
    }
}
