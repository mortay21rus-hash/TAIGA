import Foundation

enum TabWrapMode: String, Codable, Sendable {
 case expand, compact
}

/// The window and the SwiftUI strip must agree on the exact wrap threshold.
struct TabStrip: Equatable {
 struct Placement: Equatable {
  let x, y, width: Double
 }
 struct Layout {
  let tabWidth: Double
  let frames: [Placement]
  var height: Double { (frames.last?.y ?? 4) + 32 }
 }

 static let iconWidth = 34.0
 static let preferredWidth = 154.0
 private static let gap = 4.0, plusWidth = 28.0, margin = 8.0
 let width: Double
 let count: Int

 private var leading: Double {
  min(92, width - Self.margin - Self.iconWidth - Self.gap - Self.plusWidth)
 }
 // One fixed overview button, all tabs at minimum width, then the new-tab button.
 private var spare: Double {
  width - leading - Self.margin - Double(count + 1) * (Self.iconWidth + Self.gap) - Self.plusWidth
 }
 var visibleHeight: Double { spare >= 0 ? 36 : 68 }

 init(width: Double, count: Int) {
  self.width = max(82, width)
  self.count = max(0, count)
 }

 func layout(pinned: Int, mode: TabWrapMode) -> Layout {
  let fixed = min(count, max(0, pinned))
  let regular = count - fixed
  let gap = Self.gap, plus = Self.plusWidth, end = width - Self.margin
  var scrolling = false

  // Use the same packing rule for measuring and placing. Keep "+" with the last tab.
  func pack(_ tabWidth: Double, place: (Placement) -> Void = { _ in }) -> Int {
   var x = leading, row = 0
   for index in 0...count {
    let item = index <= fixed ? Self.iconWidth : tabWidth
    let tail = index == count ? gap + plus : 0
    if x + item + tail > end {
     row += 1
     x = scrolling ? leading : Self.margin
    }
    place(Placement(x: x, y: 4 + Double(row) * 32, width: item))
    x += item + gap
   }
   place(Placement(x: x, y: 4 + Double(row) * 32, width: plus))
   return row + 1
  }

  var tabWidth = Self.iconWidth
  if spare >= 0 {
   if regular > 0 {
    tabWidth = min(Self.preferredWidth, tabWidth + (2 * spare / Double(regular)).rounded(.down) / 2)
   }
  } else {
   // Scrolling can bring any row underneath the native window controls.
   scrolling = pack(tabWidth) > 2
   if mode == .expand && regular > 0 {
    let rows = scrolling ? pack(tabWidth) : 2
    // Find the widest equal half-point size that needs no additional row.
    var low = Int(tabWidth * 2), high = Int(min(Self.preferredWidth, end - leading - gap - plus) * 2)
    while low < high {
     let mid = (low + high + 1) / 2
     if pack(Double(mid) / 2) <= rows { low = mid } else { high = mid - 1 }
    }
    tabWidth = Double(low) / 2
   }
  }
  var frames: [Placement] = []
  frames.reserveCapacity(count + 2)
  _ = pack(tabWidth) { frames.append($0) }
  return Layout(tabWidth: tabWidth, frames: frames)
 }
}
