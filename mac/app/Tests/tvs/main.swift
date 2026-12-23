// Finds a TV and sends it the page twice, for lg.js. The second time, the TV must not have to ask again.
import Foundation
let store = UserDefaults(suiteName: "tvs-test")!
if CommandLine.arguments[1] == "fresh" { store.removePersistentDomain(forName: "tvs-test") }
Task { @MainActor in
    let tvs = TVs(store: store)
    var last = ""
    tvs.start()
    for _ in 0..<200 {
        try? await Task.sleep(nanoseconds: 100_000_000)
        guard let tv = tvs.list.first else { continue }
        if last.isEmpty { print("found \(tv.name), remembered: \(tv.key != nil)"); tvs.send(tv, path: CommandLine.arguments[2]) }
        let note = tvs.notes[tv.id] ?? ""
        if note != last { print(note); last = note }
        if !last.isEmpty && !tvs.busy.contains(tv.id) { exit(last == "Opened on the TV." ? 0 : 1) }
    }
    print("no TV found"); exit(1)
}
RunLoop.main.run()
