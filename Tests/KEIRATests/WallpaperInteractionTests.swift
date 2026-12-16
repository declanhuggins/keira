import SwiftUI
import XCTest
@testable import KEIRA

final class WallpaperInteractionTests: XCTestCase {
  private func eligibleRows(
    _ properties: [WallpaperProperty], values: [String: JSONValue], collapsed: Set<String>
  ) -> [WallpaperProperty] {
    WallpaperPropertyBatching.page(properties, values: values, collapsed: collapsed, limit: .max)
      .sections.flatMap { [$0.first] + $0.children }
  }

  func testMixedPropertyGroupsKeepSeparateRevealBoundsAcrossPages() {
    let kinds: [WallpaperPropertyKind] = [
      .group, .slider, .text, .color, .group, .combo, .file, .groupEnd, .bool
    ]
    let rows = kinds.enumerated().map { WallpaperProperty(id: String($0), title: "Row", kind: $1) }
    let partial = WallpaperPropertyBatching.page(rows, values: [:], collapsed: [], limit: 3)
    XCTAssertEqual(partial.total, 8)
    XCTAssertEqual(partial.sections.first?.children.map(\.kind), [.slider, .text])
    let full = WallpaperPropertyBatching.page(rows, values: [:], collapsed: [])
    XCTAssertEqual(full.sections.map(\.id), ["0", "4", "8"])
    XCTAssertEqual(full.sections.map { $0.children.map(\.kind) }, [[.slider, .text, .color], [.combo, .file], []])
    let folded = WallpaperPropertyBatching.page(rows, values: [:], collapsed: ["0"])
    XCTAssertEqual(folded.sections.map { $0.children.map(\.kind) }, [[], [.combo, .file], []])
  }

  @MainActor
  func testPropertyControlsKeepTheirInitialHeightWhenAttached() {
    let kinds: [WallpaperPropertyKind] = [
      .slider, .combo, .text, .color, .file, .directory, .texture, .userShortcut, .unknown("custom")
    ]
    let window = NSWindow(
      contentRect: NSRect(x: -15000, y: 0, width: 270, height: 100),
      styleMask: .borderless, backing: .buffered, defer: false
    )
    for kind in kinds {
      let value: JSONValue = kind == .slider ? .number(50) : .string("A")
      let property = WallpaperProperty(
        id: "control", title: "Control", kind: kind, value: value, minimum: 0, maximum: 100,
        options: [.init(label: "Choice", value: .string("A"))]
      )
      let row = PropertyEditorRow(property: property, value: .constant(value), reset: {})
        .font(.callout).frame(width: 270)
      let host = NSHostingView(rootView: row)
      let initial = host.fittingSize.height
      window.contentView = host
      host.layoutSubtreeIfNeeded()
      XCTAssertGreaterThan(initial, 0)
      XCTAssertEqual(host.fittingSize.height, initial, accuracy: 0.5, "Height changed for \(kind)")
    }
  }

  func testShowMoreCountsOnlyRenderableProperties() {
    let rows = (0..<63).map { WallpaperProperty(id: "\($0)", title: "Row", kind: .bool) }
    let hidden = WallpaperProperty(id: "hidden", title: "Hidden", kind: .bool,
      rawConfiguration: ["condition": .string("flag.value == true")])
    let group = WallpaperProperty(id: "group", title: "Group", kind: .group)
    let end = WallpaperProperty(id: "end", title: "", kind: .groupEnd)
    let eligible = eligibleRows(
      [group, hidden, end] + rows, values: ["flag": .bool(false)], collapsed: [])
    XCTAssertEqual(eligible.count, 64)
    XCTAssertEqual(eligible.last?.id, "62")
    let count = WallpaperPropertyBatching.expandedVisibleCount(total: rows.count, currentlyVisible: 32)
    XCTAssertEqual(count, 63)
    let collapsed = eligibleRows(
      [group] + rows + [end, hidden], values: ["flag": .bool(true)], collapsed: ["group"])
    XCTAssertEqual(collapsed.map(\.id), ["group", "hidden"])
  }

  @MainActor
  func testPropertyDisclosuresPreserveOtherGroupsWhenToggled() {
    var collapsed: Set<String>?
    let state = Binding(get: { collapsed }, set: { collapsed = $0 })
    let a = WallpaperPropertyBatching.groupExpansion("a", collapsed: state, defaults: ["a"])
    let b = WallpaperPropertyBatching.groupExpansion("b", collapsed: state, defaults: ["a"])
    XCTAssertFalse(a.wrappedValue)
    XCTAssertTrue(b.wrappedValue)
    b.wrappedValue.toggle()
    XCTAssertEqual(collapsed, ["a", "b"])
    a.wrappedValue.toggle()
    XCTAssertEqual(collapsed, ["b"])
    XCTAssertTrue(a.wrappedValue)
    XCTAssertFalse(b.wrappedValue)
  }

  @MainActor
  func testSwitchGroupReservesItsFinalHeightBeforeWindowAttachment() {
    let rows = VStack(spacing: 13) {
      ForEach(0..<4) { index in
        PropertyEditorRow(
          property: WallpaperProperty(id: String(index), title: "Switch", kind: .bool),
          value: .constant(.bool(true)), reset: {}
        )
      }
    }
    let host = NSHostingView(rootView: rows.font(.callout).frame(width: 280))
    XCTAssertEqual(host.fittingSize.height, 4 * 20 + 3 * 13, accuracy: 0.5)
  }

  func testGroupsUseAuthoredOpenStateAndHideTheirChildrenTogether() {
    let off = WallpaperProperty(id: "a", title: "A", kind: .group,
      rawConfiguration: ["condition": .string("flag.value")])
    let open = WallpaperProperty(id: "b", title: "B", kind: .group,
      rawConfiguration: ["open": .bool(true)])
    let child = WallpaperProperty(id: "child", title: "Child", kind: .bool)
    let end = WallpaperProperty(id: "end", title: "", kind: .groupEnd)
    let items = [off, child, open, child, end, child]
    let folded = WallpaperPropertyBatching.initiallyCollapsed(items)
    XCTAssertEqual(folded, ["a"])
    func ids(_ flag: Bool, _ collapsed: Set<String>) -> [String] {
      eligibleRows(items, values: ["flag": .bool(flag)], collapsed: collapsed).map(\.id)
    }
    XCTAssertEqual(ids(false, []), ["b", "child", "child"])
    XCTAssertEqual(ids(true, folded), ["a", "b", "child", "child"])
    XCTAssertEqual(ids(true, ["b"]), ["a", "child", "b", "child"])
  }

  func testScheduleFillsGapsAndDetectsOvernightOverlap() throws {
    let night = PlaylistScheduleWindow(startMinuteOfDay: 1200, endMinuteOfDay: 360, rotationInterval: 60)
    let day = PlaylistScheduleWindow(startMinuteOfDay: 420, endMinuteOfDay: 1200, rotationInterval: 60)
    let gap = try XCTUnwrap(PlaylistTiming.nextWindow([night, day], interval: 300))
    XCTAssertEqual(gap.startMinuteOfDay, 360)
    XCTAssertEqual(gap.endMinuteOfDay, 420)
    XCTAssertEqual(gap.rotationInterval, 300)
    XCTAssertFalse(PlaylistTiming.hasOverlap([night, day, gap]))
    XCTAssertNil(PlaylistTiming.nextWindow([night, day, gap], interval: 60))
    var overlap = gap
    overlap.startMinuteOfDay = 359
    XCTAssertTrue(PlaylistTiming.hasOverlap([night, day, overlap]))
  }

  func testRemovalPreservesOtherEntriesAndScheduleReferences() {
    let a = WallpaperPlaylistItem(wallpaperID: "same")
    let b = WallpaperPlaylistItem(wallpaperID: "same")
    let window = PlaylistScheduleWindow(startMinuteOfDay: 0, endMinuteOfDay: 60,
      rotationInterval: 60, itemIDs: [a.id, b.id])
    var playlist = WallpaperPlaylist(name: "Test", items: [a,b], scheduleWindows: [window])
    playlist.removeEntry(a.id)
    XCTAssertEqual(playlist.items, [b])
    XCTAssertEqual(playlist.scheduleWindows.first?.itemIDs, [b.id])
  }

  func testTranslationRejectsURLsNonTextAndOversizedInput() {
    for text in ["https://example.org/bonjour", "123", String(repeating: "a", count: 8193)] {
      XCTAssertNil(WallpaperTranslationRequest.source(for: text, target: "en"))
    }
  }

  @MainActor
  func testColorPanelRoundTripUsesClampedSRGB() {
    let color = WallpaperRGB.decode(.string("0.25 -1 2"))
    XCTAssertEqual(WallpaperRGB.encode(color), .string("0.2500 0.0000 1.0000"))
    XCTAssertEqual(WallpaperRGB.encode(WallpaperRGB.decode(.string("nan 0 1"))),
                   .string("1.0000 1.0000 1.0000"))
  }
}
