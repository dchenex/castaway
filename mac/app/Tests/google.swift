// Runs the Google Photos code against a stand-in for Google (google.js).
import Foundation

@main struct GoogleTest {
    static func main() async throws {
        let base = CommandLine.arguments[1]
        let client = GoogleClient(json: Data(#"{"installed":{"client_id":"id+1","client_secret":"s/2","redirect_uris":["http://localhost"]}}"#.utf8))!
        precondition(GoogleClient(json: Data("{}".utf8)) == nil)
        let google = GooglePhotos(client: client, endpoints: .init(signIn: base + "/auth", token: base + "/token", picker: base + "/v1")) { url in
            URLSession.shared.dataTask(with: url).resume() // stands in for the browser
        }
        let ids = try await google.pick()
        precondition(ids == ["p1", "p2", "p3"], "photos from both pages, in order, without the video: \(ids)")
        let first = try await google.photo("p1")
        precondition(String(decoding: first, as: UTF8.self) == "bytes of p1")
        let again = try await google.photo("p1") // the stand-in refuses a second download, so this must be the saved copy
        precondition(again == first)
        let renewed = try await google.photo("p2") // its first link is out of date
        precondition(String(decoding: renewed, as: UTF8.self) == "bytes of p2")
        let small = try await google.photo("p1", size: .thumbnail) // kept apart from the big copy
        precondition(String(decoding: small, as: UTF8.self) == "small p1")
        let saved = try FileManager.default.contentsOfDirectory(atPath: GooglePhotos.folder.path)
        precondition(saved.count == 3)
        await google.finish()
        precondition(!FileManager.default.fileExists(atPath: GooglePhotos.folder.path), "saved copies must be gone")
        print("google ok")
    }
}
