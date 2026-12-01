import Observation

/// ObservedEntries is a dictionary of the Store whose every entry is observed on its own, through
/// its own observable box: a view reading the entry of one session is redrawn by the changes of that
/// entry alone, never by those of the thousands of other sessions, nor by those of another entry
/// of the same session. The Store reads and writes it as a dictionary, which observes nothing; what
/// the UI reads goes through observed(_:), and through observedAll() where a reader needs every
/// entry.
///
/// A box is made when a reader first asks for an entry, there or not, and goes once the entry is
/// removed, its readers told. The box of an entry read but never set stays, so its reader is told
/// when the entry comes: those are the few sessions and lists a view asked for.
///
/// It is a class the Store holds in a constant: a reader is told before an entry changes, and the
/// reader may read the Store then, which a value the write holds exclusively would refuse.
@MainActor
final class ObservedEntries<Key: Hashable, Value>: @MainActor Sequence {
    /// The entries, read without being observed.
    private(set) var dictionary: [Key: Value]
    private var boxes: [Key: EntryBox] = [:]
    /// The box of the whole dictionary, which every change marks.
    private let all = EntryBox()

    init(_ dictionary: [Key: Value] = [:]) {
        self.dictionary = dictionary
    }

    subscript(key: Key) -> Value? {
        get { dictionary[key] }
        set {
            // An entry removed gives up its box before its readers are told: a reader that watches
            // it again at once gets a new box, which tells it when the entry comes back.
            let box = newValue == nil ? boxes.removeValue(forKey: key) : boxes[key]
            box?.willChange()
            all.willChange()
            dictionary[key] = newValue
            box?.didChange()
            all.didChange()
        }
    }

    subscript(key: Key, default defaultValue: @autoclosure () -> Value) -> Value {
        get { dictionary[key, default: defaultValue()] }
        _modify {
            let box = boxes[key]
            box?.willChange()
            all.willChange()
            defer {
                box?.didChange()
                all.didChange()
            }
            yield &dictionary[key, default: defaultValue()]
        }
    }

    /// The value of key, observed: the reader is told when that entry alone changes.
    func observed(_ key: Key) -> Value? {
        box(of: key).access()
        return dictionary[key]
    }

    /// Every entry, observed as a whole: the reader is told when any entry changes.
    func observedAll() -> [Key: Value] {
        all.access()
        return dictionary
    }

    var keys: Dictionary<Key, Value>.Keys { dictionary.keys }
    var values: Dictionary<Key, Value>.Values { dictionary.values }
    var count: Int { dictionary.count }
    var isEmpty: Bool { dictionary.isEmpty }

    /// The number of entries a reader observes, for the tests.
    var boxCount: Int { boxes.count }

    func makeIterator() -> Dictionary<Key, Value>.Iterator {
        dictionary.makeIterator()
    }

    @discardableResult
    func removeValue(forKey key: Key) -> Value? {
        let value = dictionary[key]
        if value != nil { self[key] = nil }
        return value
    }

    /// Removes every entry, telling each reader.
    func removeAll() {
        for key in Array(dictionary.keys) {
            self[key] = nil
        }
    }

    private func box(of key: Key) -> EntryBox {
        if let box = boxes[key] { return box }
        let box = EntryBox()
        boxes[key] = box
        return box
    }
}

extension ObservedEntries where Value: Equatable {
    /// Makes the entries those of dictionary, telling only the readers of the entries that differ.
    func update(to dictionary: [Key: Value]) {
        for key in self.dictionary.keys where dictionary[key] == nil {
            self[key] = nil
        }
        for (key, value) in dictionary where self.dictionary[key] != value {
            self[key] = value
        }
    }
}

/// ObservedSet is a set of the Store whose every element is observed on its own, as ObservedEntries
/// observes its entries, with the same boxes.
@MainActor
final class ObservedSet<Element: Hashable>: @MainActor Sequence {
    private let entries = ObservedEntries<Element, Void>()

    init() {}

    /// Whether the set holds element, without observing it.
    func contains(_ element: Element) -> Bool {
        entries[element] != nil
    }

    /// Whether the set holds element, observed: the reader is told when that element alone comes or
    /// goes.
    func observedContains(_ element: Element) -> Bool {
        entries.observed(element) != nil
    }

    func insert(_ element: Element) {
        guard !contains(element) else { return }
        entries[element] = ()
    }

    /// Removes element. One the set does not hold keeps the box a reader asked for, so that reader
    /// is told when it comes.
    func remove(_ element: Element) {
        guard contains(element) else { return }
        entries[element] = nil
    }

    var count: Int { entries.count }

    /// The number of elements a reader observes, for the tests.
    var boxCount: Int { entries.boxCount }

    func makeIterator() -> Dictionary<Element, Void>.Keys.Iterator {
        entries.keys.makeIterator()
    }
}

/// EntryBox is the observable box of one entry of an ObservedEntries: it holds nothing, the
/// dictionary holds the value, so a write changes the value in place rather than copy it.
@MainActor
final class EntryBox: Observable {
    private let registrar = ObservationRegistrar()

    /// The entry the box stands for, as the observation sees it.
    var entry: Void { () }

    func access() {
        registrar.access(self, keyPath: \.entry)
    }

    func willChange() {
        registrar.willSet(self, keyPath: \.entry)
    }

    func didChange() {
        registrar.didSet(self, keyPath: \.entry)
    }
}
