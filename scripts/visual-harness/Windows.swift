import CoreGraphics
import Foundation

/// WindowList reads the windows the window server holds, which needs no permission for their
/// numbers, owners and bounds.
enum WindowList {
    struct Window {
        let id: CGWindowID
        let layer: Int
        let bounds: CGRect
        let isOnScreen: Bool
    }

    static func windows(of pid: pid_t) -> [Window] {
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid,
                let id = info[kCGWindowNumber as String] as? Int,
                let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: boundsInfo)
            else { return nil }
            return Window(
                id: CGWindowID(id), layer: info[kCGWindowLayer as String] as? Int ?? 0, bounds: bounds,
                isOnScreen: info[kCGWindowIsOnscreen as String] as? Bool ?? false)
        }
    }
}
