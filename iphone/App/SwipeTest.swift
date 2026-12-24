#if targetEnvironment(simulator)
import SwiftUI

/// For the simulator test: opens the photos of a folder as if they had been chosen, and moves through them as a finger does.
@MainActor
enum SwipeTest {
    static func run(_ show: PhotoShow) {
        guard let folder = ProcessInfo.processInfo.environment["CASTAWAY_SWIPE"] else { return }
        let files = ((try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "jpg" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        Task {
            while show.viewers == 0 { await pause(0.2) }
            show.start(files.map(PhotoShow.Source.file))
            await pause(5)
            let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            guard !files.isEmpty, let pages = windows.lazy.compactMap({ find($0) }).first else { return show.notes.add("Swipe test: no pages found, \(files.count) files") }
            show.notes.add("Swipe test: just over halfway to photo 2, and holding")
            await slide(pages, from: 0, to: 0.6, 0.2)
            await pause(2)
            show.notes.add("Swipe test: phone at photo \(show.index + 1), letting go")
            await slide(pages, from: 0.6, to: 1, 0.2)
            pages.delegate?.scrollViewDidEndDecelerating?(pages)
            await pause(2)
            show.notes.add("Swipe test: fast, to the last photo")
            await slide(pages, from: 1, to: Double(files.count - 1), Double(files.count - 2) * 0.25)
            pages.delegate?.scrollViewDidEndDecelerating?(pages)
            await pause(3)
            show.notes.add("Swipe test: done, phone at photo \(show.index + 1). Holding it and going back to photo 9")
            show.hold()
            await slide(pages, from: Double(files.count - 1), to: 8, 0.75)
            pages.delegate?.scrollViewDidEndDecelerating?(pages)
            await pause(4)
            show.notes.add("Swipe test: letting go at photo \(show.index + 1)")
            show.letGo()
            await pause(2)
            show.hold() // the test goes on in Safari
        }
    }

    private static func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    private static func find(_ view: UIView) -> UIScrollView? {
        if let pages = view as? UIScrollView, pages.isPagingEnabled { return pages }
        return view.subviews.lazy.compactMap { find($0) }.first
    }

    private static func slide(_ pages: UIScrollView, from: Double, to: Double, _ seconds: Double) async {
        let start = Date()
        while true {
            let share = min(1, Date().timeIntervalSince(start) / seconds)
            pages.contentOffset.x = pages.bounds.width * (from + (to - from) * share)
            if share == 1 { return }
            await pause(0.016)
        }
    }
}
#endif
