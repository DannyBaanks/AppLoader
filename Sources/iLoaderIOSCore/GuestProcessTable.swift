import Foundation

/// Qué apps contenidas tienen un proceso vivo. La clave es su `dataUUID`: dos clones de la misma
/// app son invitados distintos. Solo lleva la cuenta; quien arranca y termina procesos es `GuestHost`.
public struct GuestProcessTable: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        /// Identifica este arranque: un aviso tardío del proceso anterior no afecta al nuevo.
        public let launch: UUID
        /// `nil` mientras iOS todavía no entrega el PID.
        public fileprivate(set) var pid: Int?
        fileprivate var lastUse: Int
    }

    public enum Invocation: Equatable, Sendable {
        /// Ya vivía (o está arrancando): se muestra el mismo proceso.
        case reused(Entry)
        /// No había proceso vivo: hay que arrancarlo.
        case started(Entry)

        public var entry: Entry {
            switch self {
            case .reused(let entry), .started(let entry): return entry
            }
        }
    }

    private var entries: [UUID: Entry] = [:]
    private var clock = 0

    public init() {}

    public var guests: Set<UUID> { Set(entries.keys) }

    public subscript(guest: UUID) -> Entry? { entries[guest] }

    /// Idempotente: mientras el invitado viva, invocarlo otra vez devuelve el mismo arranque y PID.
    public mutating func invoke(_ guest: UUID, isAlive: (Int) -> Bool) -> Invocation {
        clock += 1
        if var entry = entries[guest], entry.pid.map(isAlive) ?? true {
            entry.lastUse = clock
            entries[guest] = entry
            return .reused(entry)
        }
        let entry = Entry(launch: UUID(), pid: nil, lastUse: clock)
        entries[guest] = entry
        return .started(entry)
    }

    @discardableResult
    public mutating func didStart(_ guest: UUID, launch: UUID, pid: Int) -> Bool {
        guard pid > 0, entries[guest]?.launch == launch else { return false }
        entries[guest]?.pid = pid
        return true
    }

    /// Devuelve la entrada retirada, o `nil` si el aviso era de un arranque anterior.
    @discardableResult
    public mutating func didEnd(_ guest: UUID, launch: UUID) -> Entry? {
        guard entries[guest]?.launch == launch else { return nil }
        return entries.removeValue(forKey: guest)
    }

    /// Invitados cuyo proceso ya terminó sin avisar.
    public func dead(isAlive: (Int) -> Bool) -> [UUID] {
        entries.compactMap { guest, entry in entry.pid.map(isAlive) == false ? guest : nil }
    }

    /// Los que hay que cerrar para no pasar de `limit`, del menos al más reciente. Nunca `visible`.
    public func surplus(limit: Int, visible: UUID?) -> [UUID] {
        let excess = entries.count - max(0, limit)
        guard excess > 0 else { return [] }
        return entries.filter { $0.key != visible }
            .sorted { $0.value.lastUse < $1.value.lastUse }
            .prefix(excess).map(\.key)
    }
}
