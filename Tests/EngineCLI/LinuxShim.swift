#if !canImport(Combine)
// Shim mínimo para poder compilar y probar el motor en Linux (donde no
// existe Combine). La app para iOS usa el Combine real.
import Foundation

protocol ObservableObject: AnyObject {}

@propertyWrapper
struct Published<Value> {
    var wrappedValue: Value

    init(wrappedValue: Value) {
        self.wrappedValue = wrappedValue
    }
}
#endif
