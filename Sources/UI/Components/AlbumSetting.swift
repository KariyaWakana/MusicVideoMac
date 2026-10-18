import SwiftUI

/// The current album edits a value owned by its session. The defaults scope
/// edits the separate preset for future albums. Bindings retain their origin.
@propertyWrapper
@MainActor
struct AlbumSetting<Value>: DynamicProperty {
    @Environment(AppViewModel.self) private var model
    private let read: (AlbumPreferences) -> Value
    private let write: (inout AlbumPreferences, Value) -> Void
    private let scope: AlbumPreferenceScope

    init(_ key: WritableKeyPath<AlbumPreferences, Value>, scope: AlbumPreferenceScope = .current) {
        self.scope = scope
        read = { $0[keyPath: key] }
        write = { $0[keyPath: key] = $1 }
    }

    init<T: RawRepresentable>(raw key: WritableKeyPath<AlbumPreferences, T>, scope: AlbumPreferenceScope = .current) where T.RawValue == Value {
        self.scope = scope
        read = { $0[keyPath: key].rawValue }
        write = { settings, raw in
            if let value = T(rawValue: raw) { settings[keyPath: key] = value }
        }
    }

    var wrappedValue: Value {
        get { read(model.settings(for: scope)) }
        nonmutating set { model.updateSettings(scope: scope) { write(&$0, newValue) } }
    }

    var projectedValue: Binding<Value> {
        let model = model
        let origin = model.sessionID
        let fallback = wrappedValue
        let read = read, write = write, scope = scope
        return Binding(get: {
            scope == .defaults || model.sessionID == origin ? read(model.settings(for: scope)) : fallback
        }, set: { value in
            guard scope == .defaults || model.sessionID == origin else { return }
            model.updateSettings(scope: scope) { write(&$0, value) }
        })
    }
}
