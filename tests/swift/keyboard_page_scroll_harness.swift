// M7 mechanism harness — macOS keyboard page scrolling.
//
// The Mac app routes PageDown/PageUp/Space/End/Home (LinkToMacApp.AppDelegate
// routeScrollKeys) into the target pane's NSScrollView via `page(...)`. This
// harness runs that EXACT paging implementation against real NSScrollViews
// (the same AppKit class every SwiftUI ScrollView is backed by) and asserts
// the visible-rect movement and clamping.
//
// Why a harness instead of XCTest: this repo supports machines with only
// Command Line Tools (see scripts/run_swift_tests.sh).
//
// Run:  swift tests/swift/keyboard_page_scroll_harness.swift

import AppKit

// ---- verbatim copy of LinkToMacApp.AppDelegate.page(_:action:) -------------

private enum ScrollAction { case pageUp, pageDown, home, end }

private func page(_ scrollView: NSScrollView, action: ScrollAction) {
    let clipView = scrollView.contentView
    let contentHeight = scrollView.contentSize.height
    let pageStep = max(0, contentHeight - scrollView.verticalPageScroll)
    let documentHeight = scrollView.documentView?.bounds.height ?? 0
    let maxOriginY = max(0, documentHeight - contentHeight)

    var origin = clipView.bounds.origin
    switch action {
    case .pageDown: origin.y = min(origin.y + pageStep, maxOriginY)
    case .pageUp:   origin.y = max(origin.y - pageStep, 0)
    case .home:     origin.y = 0
    case .end:      origin.y = maxOriginY
    }
    origin.y = min(max(0, origin.y), maxOriginY)
    clipView.scroll(to: origin)
    scrollView.reflectScrolledClipView(clipView)
}

// ---------------------------------------------------------------------------

var failures = 0
func check(_ name: String, _ condition: Bool, _ detail: String) {
    if condition {
        print("  ✅ [PASS] \(name) — \(detail)")
    } else {
        failures += 1
        print("  ❌ [FAIL] \(name) — \(detail)")
    }
}

func makeScrollView(contentHeight: CGFloat, viewportHeight: CGFloat) -> (NSScrollView, CGFloat) {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: viewportHeight))
    let doc = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: contentHeight))
    doc.string = (1...200).map { "Filler line \($0) for the scroll harness\n" }.joined()
    scroll.documentView = doc
    scroll.verticalPageScroll = 0
    // NSTextView sizes its bounds to the laid-out text, which is the real
    // scrollable extent — read it back instead of assuming the request.
    doc.layoutManager?.ensureLayout(for: doc.textContainer!)
    let actualHeight = doc.bounds.height
    return (scroll, actualHeight)
}

print("== M7 keyboard page-scroll mechanism harness ==")
print("NSScrollView responds(to: scrollPageUp:) = \(NSScrollView().responds(to: Selector(("scrollPageUp:")))) (documented macOS gap the monitor works around)")

// 1. PageDown moves by one viewport height.
do {
    let (s, docH) = makeScrollView(contentHeight: 3000, viewportHeight: 600)
    page(s, action: .pageDown)
    let y = s.contentView.bounds.origin.y
    check("PageDown", abs(y - 600) < 0.5, "origin.y=\(y) expected 600 (one viewport; docH=\(docH))")
}
// 2. PageDown twice then clamps at document end.
do {
    let (s, docH) = makeScrollView(contentHeight: 3000, viewportHeight: 600)
    let maxY = max(0, docH - 600)
    page(s, action: .pageDown)
    page(s, action: .pageDown)
    page(s, action: .pageDown)
    page(s, action: .pageDown)
    let y = s.contentView.bounds.origin.y
    check("PageDown clamp", abs(y - maxY) < 0.5, "origin.y=\(y) expected \(maxY) (docH=\(docH))")
}
// 3. PageUp moves back up and clamps at top.
do {
    let (s, docH) = makeScrollView(contentHeight: 3000, viewportHeight: 600)
    let maxY = max(0, docH - 600)
    page(s, action: .end)
    page(s, action: .pageUp)
    let y = s.contentView.bounds.origin.y
    check("PageUp", abs(y - (maxY - 600)) < 0.5, "origin.y=\(y) expected \(maxY - 600)")
    page(s, action: .pageUp)
    page(s, action: .pageUp)
    page(s, action: .pageUp)
    check("PageUp top clamp", abs(s.contentView.bounds.origin.y) < 0.5, "origin.y=\(s.contentView.bounds.origin.y) expected 0")
}
// 4. Home jumps to top, End jumps to document end.
do {
    let (s, docH) = makeScrollView(contentHeight: 3000, viewportHeight: 600)
    let maxY = max(0, docH - 600)
    page(s, action: .end)
    let endY = s.contentView.bounds.origin.y
    check("End", abs(endY - maxY) < 0.5, "origin.y=\(endY) expected \(maxY) (true laid-out document end)")
    page(s, action: .home)
    check("Home", abs(s.contentView.bounds.origin.y) < 0.5, "origin.y=\(s.contentView.bounds.origin.y) expected 0")
}
// 5. Short content (no overflow) never moves — no crash, no negative origin.
do {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
    let doc = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 70))
    doc.string = "only\na few\nshort lines\nof text\nhere\n"
    scroll.documentView = doc
    page(scroll, action: .pageDown)
    page(scroll, action: .end)
    let y = scroll.contentView.bounds.origin.y
    check("No-overflow safety", y == 0, "origin.y=\(y) expected 0 (nothing to scroll)")
}
// 6. Pinned-visible resize (smaller viewport) still clamps correctly.
do {
    let (s, docH) = makeScrollView(contentHeight: 1200, viewportHeight: 300)
    let maxY = max(0, docH - 300)
    page(s, action: .end)
    let y = s.contentView.bounds.origin.y
    check("Small viewport End", abs(y - maxY) < 0.5, "origin.y=\(y) expected \(maxY) (docH=\(docH))")
}

print()
if failures == 0 {
    print("M7 HARNESS RESULTS: ALL PASSED")
} else {
    print("M7 HARNESS RESULTS: \(failures) FAILED")
    exit(1)
}
