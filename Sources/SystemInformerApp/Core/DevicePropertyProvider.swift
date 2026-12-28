import Foundation
import IOKit

enum DevicePropertyProvider {
    // 選択中のデバイスについてだけ、識別と接続情報に必要な公開プロパティを読む。
    static func read(id: UInt64) async -> [(String, String)] {
        let query = Task.detached(priority: .utility) { () -> [(String, String)] in
            guard let match = IORegistryEntryIDMatching(id) else { return [] }
            let service = IOServiceGetMatchingService(kIOMainPortDefault, match)
            guard service != 0 else { return [] }
            defer { IOObjectRelease(service) }
            var result: [(String, String)] = []
            for key in ["USB Product Name", "USB Vendor Name", "idVendor", "idProduct", "vendor-id", "device-id",
                        "model", "IOProviderClass", "CFBundleIdentifier", "BSD Name", "IOInterfaceUnit", "IOBuiltin",
                        "IOPrimaryInterface", "portNum", "locationID", "DisplayVendorID", "DisplayProductID"] {
                if Task.isCancelled { return [] }
                guard let value = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() else { continue }
                let text: String
                if let string = value as? String { text = string }
                else if let number = value as? NSNumber { text = number.stringValue }
                else if let bytes = value as? Data {
                    if key == "model" { text = String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self) }
                    else { text = "0x" + bytes.prefix(8).reversed().map { String(format: "%02X", $0) }.joined() }
                } else { continue }
                if !text.isEmpty { result.append((key, text)) }
            }
            return result
        }
        return await withTaskCancellationHandler { await query.value } onCancel: { query.cancel() }
    }
}
