import Foundation

struct ShortcutModifiers: OptionSet, Sendable {
 let rawValue: Int
 static let command = Self(rawValue: 1), shift = Self(rawValue: 2), control = Self(rawValue: 4), option = Self(rawValue: 8)
}
enum BrowserShortcut: Equatable {
 case quit, reopen, newTab, privateWindow, textEditor, nextTab, previousTab, close, openFile, address, reload, bookmark, bookmarks, bookmarkAll, bookmarkBar, history, downloads, home, viewSource, settings, find, printPage, developerTools, fullscreen, zoomIn, zoomOut, zoomReset
 case selectTab(Int), selectGroup(Int), tabOverview, newGroup, hardReload, reader, findNext, findPrevious, clearBrowsingData, stopLoading
 static func resolve(key: Int, modifiers: ShortcutModifiers) -> Self? {
  if modifiers == [.command, .shift], key == 221 { return .nextTab }
  if modifiers == [.command, .shift], key == 219 { return .previousTab }
  if modifiers == [.command, .option], key == 39 { return .nextTab }
  if modifiers == [.command, .option], key == 37 { return .previousTab }
  if modifiers == .control, key == 9 { return .nextTab }
  if modifiers == [.control, .shift], key == 9 { return .previousTab }
  if modifiers == [.command, .option], key == 66 { return .bookmarks }
  if modifiers == [.command, .option], key == 73 { return .developerTools }
  if modifiers == [.command, .option], key == 85 { return .viewSource }
  if modifiers == [.command, .option], key == 71 { return .newGroup }
  if modifiers == [.command, .control], key == 70 { return .fullscreen }
  if modifiers == [.command, .control], key == 82 { return .reader }
  if modifiers == [.command, .option], (49...57).contains(key) { return .selectGroup(key - 49) }
  if modifiers == [.command, .shift], key == 82 { return .hardReload }
  if modifiers == [.command, .shift], key == 71 { return .findPrevious }
  if modifiers == [.command, .shift], key == 8 { return .clearBrowsingData }
  if modifiers == [.command, .shift], key == 84 { return .reopen }
  if modifiers == [.command, .shift], key == 78 { return .privateWindow }
  if modifiers == [.command, .shift], key == 69 { return .textEditor }
  if modifiers == [.command, .shift], key == 68 { return .bookmarkAll }
  if modifiers == [.command, .shift], key == 66 { return .bookmarkBar }
  if modifiers == [.command, .shift], key == 72 { return .home }
  if modifiers == [.command, .shift], key == 74 { return .downloads }
  if modifiers == [.command, .shift], key == 76 { return .tabOverview }
  if modifiers == [.command, .shift], key == 187 { return .zoomIn }
  guard modifiers == .command else { return nil }
  if (49...57).contains(key) { return .selectTab(key - 49) }
  return [81: .quit, 84: .newTab, 87: .close, 79: .openFile, 80: .printPage, 76: .address, 82: .reload, 68: .bookmark, 89: .history, 74: .downloads, 188: .settings, 70: .find, 71: .findNext, 190: .stopLoading, 187: .zoomIn, 189: .zoomOut, 48: .zoomReset][key]
 }
 static func keyCode(_ character: String) -> Int? {
  if character == "\u{19}" { return 9 } // AppKit's back-tab character.
  if character == "\u{f703}" { return 39 }
  if character == "\u{f702}" { return 37 }
  if character == "\u{7f}" || character == "\u{8}" { return 8 }
  if character.count == 1, let scalar = character.unicodeScalars.first, (49...57).contains(scalar.value) { return Int(scalar.value) }
  return ["e": 69, "n": 78, "b": 66, "q": 81, "t": 84, "w": 87, "o": 79, "p": 80, "i": 73, "u": 85, "y": 89, "j": 74, "h": 72, "g": 71, "l": 76, "r": 82, "d": 68, ",": 188, ".": 190, "f": 70, "+": 187, "=": 187, "-": 189, "0": 48, "[": 219, "{": 219, "]": 221, "}": 221, "\t": 9][character.lowercased()]
 }
}
