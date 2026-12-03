import Carbon
import Foundation

enum FinderSelection {
    enum Failure: LocalizedError {
        case denied, empty, unsupported, unavailable

        var errorDescription: String? {
            switch self {
            case .denied: "Allow Vulto to control Finder in System Settings under Privacy & Security → Automation."
            case .empty: "Select items in a Finder window first."
            case .unsupported: "Finder selection must contain only local files or folders with supported names."
            case .unavailable: "Could not read the Finder selection."
            }
        }
    }

    static func read() throws -> [URL] {
        // Finder's dictionary defines selection as 'sele' and the item URL as 'pURL'.
        let selection = property(0x73656c65, of: .null())
        let items = specifier(form: OSType(formAbsolutePosition), objectClass: OSType(cObject),
                              key: .init(enumCode: OSType(kAEAll)), container: selection)
        let event = NSAppleEventDescriptor(
            eventClass: OSType(kAECoreSuite), eventID: OSType(kAEGetData),
            targetDescriptor: .init(bundleIdentifier: "com.apple.finder"),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(property(0x7055524c, of: items), forKeyword: OSType(keyDirectObject))

        // A synchronous Apple Event sent off the main thread needs its own reply port.
        var port: mach_port_t = 0
        guard mach_port_allocate(mach_task_self_, mach_port_right_t(MACH_PORT_RIGHT_RECEIVE), &port) == KERN_SUCCESS else {
            throw Failure.unavailable
        }
        defer { mach_port_mod_refs(mach_task_self_, port, mach_port_right_t(MACH_PORT_RIGHT_RECEIVE), -1) }
        let portValue = withUnsafeBytes(of: port) { Data($0) }
        guard let portDescriptor = NSAppleEventDescriptor(descriptorType: OSType(typeMachPort), data: portValue) else {
            throw Failure.unavailable
        }
        event.setAttribute(portDescriptor, forKeyword: OSType(keyReplyPortAttr))
        var reply = AEDesc()
        let status = AESendMessage(event.aeDesc, &reply, AESendMode(kAEWaitReply | kAECanInteract), kAEDefaultTimeout)
        guard status == noErr else { throw failure(status) }
        let response = NSAppleEventDescriptor(aeDescNoCopy: &reply)
        if let code = response.paramDescriptor(forKeyword: OSType(keyErrorNumber)), code.int32Value != 0 {
            throw failure(code.int32Value)
        }
        guard let list = response.paramDescriptor(forKeyword: OSType(keyDirectObject)),
              list.descriptorType == OSType(typeAEList) else { throw Failure.unsupported }
        guard list.numberOfItems > 0 else { throw Failure.empty }
        return try (1...list.numberOfItems).map { position in
            guard let value = list.atIndex(position)?.stringValue, let url = URL(string: value),
                  url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
                  url.path.hasPrefix("/") else { throw Failure.unsupported }
            return url
        }
    }

    private static func failure(_ status: OSStatus) -> Failure {
        switch status {
        case -1743: .denied
        case Int32(errAENoSuchObject): .empty
        default: .unavailable
        }
    }

    private static func property(_ code: OSType, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        specifier(form: OSType(formPropertyID), objectClass: OSType(cProperty),
                  key: .init(typeCode: code), container: container)
    }

    private static func specifier(
        form: OSType, objectClass: OSType, key: NSAppleEventDescriptor, container: NSAppleEventDescriptor
    ) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(.init(typeCode: objectClass), forKeyword: OSType(keyAEDesiredClass))
        record.setDescriptor(.init(enumCode: form), forKeyword: OSType(keyAEKeyForm))
        record.setDescriptor(key, forKeyword: OSType(keyAEKeyData))
        record.setDescriptor(container, forKeyword: OSType(keyAEContainer))
        return record.coerce(toDescriptorType: OSType(typeObjectSpecifier)) ?? .null()
    }
}
