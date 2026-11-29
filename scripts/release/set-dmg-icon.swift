// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Darwin

let arguments = CommandLine.arguments
guard arguments.count == 3,
      let icon = NSImage(contentsOfFile: arguments[1]),
      NSWorkspace.shared.setIcon(icon, forFile: arguments[2], options: []) else {
    FileHandle.standardError.write(Data("Unable to set the DMG Finder icon.\n".utf8))
    exit(1)
}
var information = [UInt8](repeating: 0, count: 32)
let count = getxattr(arguments[2], "com.apple.FinderInfo", &information, information.count, 0, 0)
var isDirectory: ObjCBool = false
_ = FileManager.default.fileExists(atPath: arguments[2], isDirectory: &isDirectory)
let resourcePath = isDirectory.boolValue ? arguments[2] + "/Icon\r" : arguments[2]
guard count == 32, (information[8] & 0x04) != 0,
      getxattr(resourcePath, "com.apple.ResourceFork", nil, 0, 0, 0) > 0 else {
    FileHandle.standardError.write(Data("The DMG custom icon metadata is missing.\n".utf8))
    exit(1)
}
