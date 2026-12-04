import Observation
import SwiftUI

/// View state, like `@State`, whose value is kept on the heap.
///
/// `@State` stores its value inline in the view, and a view's value is held
/// in stack buffers the size of its type by every unoptimized generic frame
/// that builds or updates it (every Debug build). A view that keeps an
/// `HRVSession` (several kilobytes) in `@State` grows by that much in every
/// one of those copies, and enough of them exhaust an iPhone's main-thread
/// stack. `@HeapState` keeps a reference in `@State` instead, to a box the
/// view observes, so reading and writing behave as `@State` does and the view
/// stays a few bytes. `ViewSizeTests` bounds every view's size.
@MainActor
@propertyWrapper
struct HeapState<Value>: DynamicProperty {
    @State private var box: HeapStateBox<Value>

    init(wrappedValue: Value) {
        _box = State(initialValue: HeapStateBox(wrappedValue))
    }

    /// An optional declared without a value starts as nil, as with `@State`.
    init() where Value: ExpressibleByNilLiteral {
        self.init(wrappedValue: nil)
    }

    var wrappedValue: Value {
        get { box.value }
        nonmutating set { box.value = newValue }
    }

    /// Reads the value as it builds the binding, so a body that only passes
    /// `$value` on (`.sheet(item:)`, `.fullScreenCover(item:)`) is still
    /// re-evaluated when the value changes, as it is for `@State`.
    var projectedValue: Binding<Value> {
        let box = box
        _ = box.value
        return Binding(get: { box.value }, set: { box.value = $0 })
    }
}

/// The heap storage behind `HeapState`. Observable, so a view that reads the
/// value updates when it changes, as it would for `@State`.
@MainActor
@Observable
final class HeapStateBox<Value> {
    var value: Value

    init(_ value: Value) {
        self.value = value
    }
}

/// An immutable value kept on the heap, for a view's `let` input that is too
/// large to carry inline (see `HeapState`).
final class HeapValue<Value> {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }
}

/// A binding whose value is kept off the stack, for a card builder's
/// `HRVSession` binding (see `HeapState`).
///
/// SwiftUI's `Binding` carries a copy of its current value inline, so a
/// `Binding<HRVSession?>` is several kilobytes, copied into every Debug
/// frame that builds the type holding it. This holds the binding's getter
/// and setter, which keep the `Binding` on the heap, and reads and writes
/// through them as the binding would. Built from the binding:
/// `HeapBinding($session)`.
@MainActor
@propertyWrapper
struct HeapBinding<Value> {
    private let get: @MainActor () -> Value
    private let set: @MainActor (Value) -> Void

    init(_ binding: Binding<Value>) {
        get = { binding.wrappedValue }
        set = { binding.wrappedValue = $0 }
    }

    var wrappedValue: Value {
        get { get() }
        nonmutating set { set(newValue) }
    }

    /// A `Binding` to hand on to a view that takes one.
    var projectedValue: Binding<Value> {
        Binding(get: get, set: set)
    }
}
