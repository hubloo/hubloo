import Observation

/// ObservedEntries is a dictionary of the Store whose every entry is observed on its own, through
/// its own observable box: a view reading the entry of one session is redrawn by the changes of that
/// entry alone, never by those of the thousands of other sessions, nor by those of another entry
/// of the same session. The Store reads and writes it as a dictionary, which observes nothing; what
/// the UI reads goes through observed(_:), and through observedAll() where a reader needs every
/// entry. A box exists only for an entry a reader asked for, and goes once the entry is removed.
@MainActor
struct ObservedEntries<Key: Hashable, Value>: @MainActor Sequence {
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
            let box = boxes[key]
            box?.willChange()
            all.willChange()
            dictionary[key] = newValue
            box?.didChange()
            all.didChange()
            if newValue == nil { boxes[key] = nil }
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
    mutating func observed(_ key: Key) -> Value? {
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
    mutating func removeValue(forKey key: Key) -> Value? {
        let value = dictionary[key]
        if value != nil { self[key] = nil }
        return value
    }

    /// Removes every entry, telling each reader.
    mutating func removeAll() {
        for key in Array(dictionary.keys) {
            self[key] = nil
        }
    }

    private mutating func box(of key: Key) -> EntryBox {
        if let box = boxes[key] { return box }
        let box = EntryBox()
        boxes[key] = box
        return box
    }
}

extension ObservedEntries where Value: Equatable {
    /// Makes the entries those of dictionary, telling only the readers of the entries that differ.
    mutating func update(to dictionary: [Key: Value]) {
        for key in self.dictionary.keys where dictionary[key] == nil {
            self[key] = nil
        }
        for (key, value) in dictionary where self.dictionary[key] != value {
            self[key] = value
        }
    }
}

/// ObservedSet is a set of the Store whose every element is observed on its own, as ObservedEntries
/// observes its entries.
@MainActor
struct ObservedSet<Element: Hashable>: @MainActor Sequence {
    private var entries = ObservedEntries<Element, Void>()

    init() {}

    /// Whether the set holds element, without observing it.
    func contains(_ element: Element) -> Bool {
        entries[element] != nil
    }

    /// Whether the set holds element, observed: the reader is told when that element alone comes or
    /// goes.
    mutating func observedContains(_ element: Element) -> Bool {
        entries.observed(element) != nil
    }

    mutating func insert(_ element: Element) {
        guard !contains(element) else { return }
        entries[element] = ()
    }

    mutating func remove(_ element: Element) {
        guard contains(element) else { return }
        entries[element] = nil
    }

    var count: Int { entries.count }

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
