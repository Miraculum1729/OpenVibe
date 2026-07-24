import Carbon
import Foundation

final class HotKey {
    private static var isHandlerInstalled = false
    private static var instances: [UInt32: HotKey] = [:]
    private static var nextID: UInt32 = 1

    private var hotKeyRef: EventHotKeyRef?
    private let instanceID: UInt32
    private let pressedHandler: () -> Void
    private let releasedHandler: (() -> Void)?

    init?(keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void) {
        self.pressedHandler = handler
        self.releasedHandler = nil
        HotKey.installSharedHandlerOnce()

        let id = HotKey.nextID
        HotKey.nextID += 1
        instanceID = id
        let hotKeyID = EventHotKeyID(signature: 0x4F564942, id: id)

        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
        guard status == noErr else { return nil }

        HotKey.instances[id] = self
    }

    init?(keyCode: UInt32, modifiers: UInt32, pressed: @escaping () -> Void, released: @escaping () -> Void) {
        self.pressedHandler = pressed
        self.releasedHandler = released
        HotKey.installSharedHandlerOnce()

        let id = HotKey.nextID
        HotKey.nextID += 1
        instanceID = id
        let hotKeyID = EventHotKeyID(signature: 0x4F564942, id: id)

        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
        guard status == noErr else { return nil }

        HotKey.instances[id] = self
    }

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        HotKey.instances[instanceID] = nil
    }

    private static func installSharedHandlerOnce() {
        guard !isHandlerInstalled else { return }
        isHandlerInstalled = true

        var eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        InstallEventHandler(GetApplicationEventTarget(), handleHotKeyEvent, eventTypes.count, &eventTypes, nil, nil)
    }

    private static let handleHotKeyEvent: EventHandlerProcPtr = { _, event, _ in
        guard let event else { return noErr }
        let eventKind = GetEventKind(event)
        var hotKeyID = EventHotKeyID()
        let err = GetEventParameter(
            event,
            OSType(kEventParamDirectObject),
            OSType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )
        guard err == noErr else { return noErr }

        let hotKey = HotKey.instances[hotKeyID.id]
        if eventKind == UInt32(kEventHotKeyReleased) {
            hotKey?.releasedHandler?()
        } else {
            hotKey?.pressedHandler()
        }
        return noErr
    }
}
