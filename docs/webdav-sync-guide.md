# Contributing WebDAV Sync to MCP Notes: a guide for Flutter developers

**Goal:** a **Sync page**, opened from the main (sidebar) screen, where you choose **iCloud** or **WebDAV**. For WebDAV you set the server URL, user and password, test the connection, and choose **manual sync** or **automatic sync every N minutes**. It works on iOS, iPadOS and macOS.

This guide has five parts:

1. [Set up the development environment](#part-1-set-up-the-development-environment)
2. [Swift and SwiftUI for Flutter developers](#part-2-swift-and-swiftui-for-flutter-developers)
3. [Feature design: WebDAV sync](#part-3-feature-design-webdav-sync)
4. [Step-by-step roadmap](#part-4-step-by-step-roadmap)
5. [Resources](#part-5-resources)

Keep `CLAUDE.md` in the repo root open next to this guide. It is the architecture reference for the whole project.

---

## Part 1: Set up the development environment

### 1.1 Install Xcode
Flutter needs Xcode for iOS anyway, so part of this may already be done.

1. Install **Xcode 26 or later** from the Mac App Store.
2. In a terminal, run:
   ```bash
   sudo xcode-select -s /Applications/Xcode.app
   ```
   Makes the full Xcode the active developer toolchain, instead of the smaller Command Line Tools (similar to pointing `flutter doctor` at the right Xcode).
   ```bash
   xcodebuild -runFirstLaunch
   ```
   Installs Xcode's extra system components and accepts the license. Run it once after every Xcode install or update.
3. Under Xcode → Settings → **Components**, download an **iOS Simulator** runtime.

You don't need CocoaPods or any package manager. Swift packages are resolved automatically through **Swift Package Manager** when you open the project. It plays the role of `pub get`; the dependencies are listed under the project → *Package Dependencies*.

### 1.2 Signing
1. Under Xcode → Settings → **Accounts**, add your Apple ID.
2. Open the project, select target `mcpnotes-app` → **Signing & Capabilities**, and choose your Team. If the bundle ID is already taken, change it locally (for example to `mcp-notes.yourname`), and **don't commit** that change.
3. iCloud capabilities need a paid Apple Developer account. Without one, the app falls back to a local folder, and that is fine: WebDAV does not need iCloud.

### 1.3 Fork, clone and run
```bash
git clone <your fork>          # download your fork into a new MCP-Notes folder
cd MCP-Notes                   # move into it
open mcpnotes-mac.xcodeproj    # open the project in Xcode (it fetches the Swift packages on first open)
```
In the Xcode toolbar, pick the scheme **`mcpnotes-app`** and a destination (**My Mac** or an iPhone simulator), then press **⌘R**.

The same from the CLI, which you know from `flutter build`. Each call names the project (`-project`), what to build (`-scheme`) and where it runs (`-destination`):
```bash
# Build the Mac app (checks that your change compiles on macOS)
xcodebuild -project mcpnotes-mac.xcodeproj -scheme mcpnotes-app -destination 'platform=macOS' build

# Build the iOS app for the simulator (runs on iPhone and iPad; build both platforms before every push)
xcodebuild -project mcpnotes-mac.xcodeproj -scheme mcpnotes-app -destination 'generic/platform=iOS Simulator' build

# Run the app's unit tests on macOS (≈ flutter test)
xcodebuild test -project mcpnotes-mac.xcodeproj -scheme mcpnotes-appTests -destination 'platform=macOS'
```

### 1.4 Xcode survival kit (compared with VS Code and Android Studio)

| What | Xcode |
|---|---|
| Run / Stop | ⌘R / ⌘. |
| Build only | ⌘B |
| Run tests | ⌘U, or the ◇ diamond next to a test |
| Open file quickly | ⌘⇧O |
| Jump to definition | ⌘-click |
| Quick docs | ⌥-click on a symbol |
| Show/hide preview canvas | ⌥⌘↩ |
| Clean build folder (when Xcode acts strangely) | ⌘⇧K |

**SwiftUI Previews** are the closest thing to hot reload. Any file with a `#Preview { … }` block renders live in the canvas. There is no real hot reload for the running app, so you rebuild with ⌘R. Incremental builds are fast.

**File system sync:** this project uses synchronized folders. A new `.swift` file you put in `mcpnotes-app/…` is compiled automatically for **both** macOS and iOS, and you don't need to edit `project.pbxproj`. The sync page should be shared by both platforms, so that is exactly what you want.

### 1.5 A local WebDAV server for testing
You need a server to test against. The easiest option is **rclone**:
```bash
# Install rclone, a command-line tool for cloud storage, with Homebrew
brew install rclone

# Create an empty folder the test server will share (-p: no error if it already exists)
mkdir -p ~/dav-test

# Start a WebDAV server that shares ~/dav-test on port 8080 with user "test" and password "test".
# It runs until you press Ctrl+C.
rclone serve webdav ~/dav-test --addr :8080 --user test --pass test
```
→ URL `http://localhost:8080/`, user `test`, password `test`. Anything the app uploads shows up in `~/dav-test`, which makes debugging very easy.

Alternatives: a real Nextcloud, Synology or Fastmail account, or Nextcloud in Docker:
```bash
# Start a Nextcloud container and make its port 80 reachable on your Mac as port 8081.
# Open http://localhost:8081 once in the browser to create the admin user.
docker run -p 8081:80 nextcloud
```
The WebDAV URL is then `http://localhost:8081/remote.php/dav/files/<user>/`.

> **App Transport Security (ATS):** iOS and macOS block plain `http://` requests by default. For local testing, add the key `App Transport Security Settings` → `Allows Local Networking = YES` under target `mcpnotes-app` → **Info** tab. The app uses a generated Info.plist, so this tab is where Info.plist keys go. Real servers must use `https://`, and the app should reject `http://` for anything that isn't local.

---

## Part 2: Swift and SwiftUI for Flutter developers

### 2.1 The language: Dart → Swift

| Dart | Swift | Notes |
|---|---|---|
| `final x = 1;` | `let x = 1` | Constant. Use `let` by default. |
| `var x = 1;` | `var x = 1` | Mutable. |
| `String? name` | `var name: String?` | Optionals work like Dart's null safety… |
| `name!` | `name!` | …but **force-unwrapping is forbidden in this repo** (except in tests). |
| `if (name != null) { use(name) }` | `if let name { use(name) }` | Unwraps the value inside the block. |
| early return on null | `guard let url = URL(string: s) else { return }` | Very common. `guard` must exit the scope. |
| `name ?? "x"` | `name ?? "x"` | Same. |
| `class Foo {}` | `class Foo {}` **or** `struct Foo {}` | A **struct is a value type** that is copied on assignment. Swift prefers structs. |
| `abstract class` / `implements` | `protocol` | Example: `protocol FileServicing { func saveNote(_ note: Note) throws }`. |
| extension methods | `extension Foo { … }` | Can also add protocol conformance afterwards. |
| `enum` | `enum` with **associated values** | `case automatic(interval: Duration)`, similar to Dart 3 sealed classes. |
| `switch` + pattern matching | `switch` | Must be exhaustive, and cases don't fall through. |
| `Future<T>` / `async` / `await` | `async` / `await` | `func load() async throws -> [Note]` |
| `unawaited(f())` | `Task { await f() }` | Starts async work from synchronous code (e.g. a button tap). |
| `Future.delayed` | `try await Task.sleep(for: .seconds(5))` | |
| Isolate | `actor` | Protects its state from concurrent access, but runs in the same memory. |
| `throw` / `try` / `catch` | `throw` / `try` / `do { } catch { }` | You must write `try` in front of **every** throwing call. |
| `json_serializable` | `Codable` | Built in: `struct State: Codable { … }` + `JSONEncoder`/`JSONDecoder`. |
| Named parameters | Argument labels | `func move(from a: URL, to b: URL)` is called as `move(from: x, to: y)`. `_` means no label. |
| `(x) => x * 2` | `{ x in x * 2 }` or `{ $0 * 2 }` | Closures. A trailing closure goes after the parentheses. |
| `List<int>` / `Map<String,int>` | `[Int]` / `[String: Int]` | |
| `'Hi $name'` | `"Hi \(name)"` | String interpolation. |

A small example that combines several of these:
```swift
enum SyncMode: Codable, Equatable {
    case manual
    case automatic(interval: Duration)
}

func describe(_ mode: SyncMode) -> String {
    switch mode {
    case .manual:                     return "Manual"
    case .automatic(let interval):    return "Every \(interval.components.seconds / 60) min"
    }
}
```

### 2.2 UI: Flutter → SwiftUI

| Flutter | SwiftUI |
|---|---|
| `StatelessWidget` + `build()` | `struct MyView: View { var body: some View { … } }` |
| `StatefulWidget` + `setState` | `@State private var count = 0`. Just assign `count += 1` and the view re-renders. |
| Passing a value plus an `onChanged` callback | `@Binding var text: String`, passed as `$text` |
| `TextEditingController` | `TextField("URL", text: $url)`, using a binding instead of a controller |
| `ChangeNotifier` + `Provider` | `@Observable final class Store { … }` + `.environment(store)` at the top + `@Environment(Store.self) private var store` in the child |
| `Column` / `Row` / `Stack` | `VStack` / `HStack` / `ZStack` |
| `ListView` | `List` |
| `Padding(child: …)` | `.padding()`. **Modifiers** replace wrapper widgets. |
| `Navigator.push` | `NavigationStack` + `NavigationLink`, or `.sheet(isPresented:)` for a modal |
| `showDialog` | `.alert("Title", isPresented: $flag) { … }` |
| `initState` / `FutureBuilder` | `.task { await load() }`, which is cancelled automatically when the view disappears |
| `didUpdateWidget` / listening to a value | `.onChange(of: value) { old, new in … }` |
| Material `Form`-like settings UI | `Form { Section("Title") { … } }`, which looks native on each platform |
| `DropdownButton` / `SegmentedButton` | `Picker` + `.pickerStyle(.segmented)` |
| `Platform.isIOS` | `#if os(iOS) … #endif` (resolved at compile time) |

### 2.3 Conventions in this repo
- **MVVM, one direction only:** Views → ViewModels (`NoteStore`, `EditorViewModel`) → Services (`FileService`). A service never knows about a view.
- **Everything runs on `@MainActor` by default** (the build setting `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`). For networking that's fine: `URLSession` awaits without blocking the UI. Heavy work goes in an `actor` or `Task.detached`.
- **Testing uses Swift Testing**, not XCTest:
  ```swift
  import Testing
  @testable import mcpnotes_app

  @Suite struct SyncPlannerTests {
      @Test func newLocalFileIsUploaded() {
          let actions = SyncPlanner.plan(local: […], remote: [], last: [:])
          #expect(actions == [.upload("A.md")])
      }
  }
  ```
- **Mocks are hand-written classes conforming to a protocol.** Look at `MockFileService` in `mcpnotes-appTests/NoteStoreTests.swift:8`. Do the same for WebDAV.
- **Platform-only files** are excluded through `project.pbxproj` filters (see `CLAUDE.md` → *iOS support*). You won't need this, because the sync page is shared.

### 2.4 Your first real read: `StorageSettingsView.swift`
Open `mcpnotes-app/Views/Settings/StorageSettingsView.swift`. It's 65 lines and has almost everything you'll need:

```swift
struct StorageSettingsView: View {                          // a "widget"
    @Environment(NoteStore.self) private var store          // Provider.of<NoteStore>(context)
    @State private var notesPath = FileService.notesDirectoryURL.path(percentEncoded: false)  // local state
    @State private var isCustomDirectory = FileService.customNotesDirectoryURL != nil

    var body: some View {                                   // build()
        Form {
            Section("Notes Folder") {
                Text(notesPath)
                    .font(.system(.caption, design: .monospaced))   // modifiers instead of TextStyle
                HStack {
                    Button("Change Folder…") { chooseFolder() }     // trailing closure = onPressed
                    if isCustomDirectory { … }                       // conditional UI, like Dart
                }
            }
        }
        .formStyle(.grouped)
    }

    private func resetToDefault() {
        FileService.clearCustomNotesDirectory()
        Task { await store.switchDirectory() }              // start async work from a tap
    }
}
```
Your `SyncSettingsView` will look very similar.

---

## Part 3: Feature design: WebDAV sync

### 3.1 The key decision: sync a local folder, don't replace it

Today, **everything** reads and writes plain `.md` files in **one local folder**:

- `FileService.notesDirectoryURL` (`mcpnotes-app/Services/FileService.swift:14`) resolves it: a custom folder, then iCloud Drive, then local `Documents/MCP Notes`.
- `NoteStore` (the editor and sidebar), the **RAG indexer**, the **App Intents** (Siri/Shortcuts), and the **MCP server** (`mcpnotes-server/NotesService.swift:17`, a separate process!) all use that folder.

iCloud works because macOS and iOS sync that folder transparently in the background. WebDAV has no such OS support. If you replaced `FileService` with HTTP calls, you would break the indexer, the MCP server, the Intents and offline editing.

➡️ **So WebDAV becomes a sync engine:** the app keeps working on a local folder, and a `WebDAVSyncEngine` periodically mirrors that folder ⇄ a remote WebDAV folder.

```
┌─────────────── App ────────────────┐
│ NoteStore / Indexer / Intents      │        ┌───────────────┐
│            │ read/write .md        │        │ WebDAV server │
│            ▼                       │ HTTP   │ (Nextcloud…)  │
│  Local folder "MCP Notes (WebDAV)" │◀──────▶│  /MCP Notes/  │
│            ▲                       │        └───────────────┘
│  WebDAVSyncEngine ─────────────────┘
│            ▲ triggers: Sync now / timer / app foreground
│  SyncCoordinator ◀── SyncSettingsView (UI)
└────────────────────────────────────┘
```

Two existing building blocks do half the work for you:
- **`NoteStore.scheduleExternalReload()`** (`mcpnotes-app/ViewModels/NoteStore.swift:563`) already handles "files changed on disk behind my back". It is used for MCP-server writes and iCloud. It diffs the folder, updates the sidebar and reindexes. The directory watcher usually triggers it on its own when you write files; call it explicitly after a sync to be safe.
- **`NoteStore.switchDirectory()`** (`NoteStore.swift:350`) restarts everything on a new folder. `StorageSettingsView` already uses it, and you'll call it when the user switches between iCloud and WebDAV.

### 3.2 New and changed files

| File | Kind | Purpose |
|---|---|---|
| `mcpnotes-app/Models/SyncSettings.swift` | new | Settings model + persistence |
| `mcpnotes-app/Services/KeychainStore.swift` | new | Secure password storage |
| `mcpnotes-app/Services/WebDAVClient.swift` | new | Low-level HTTP (PROPFIND/GET/PUT/DELETE/MKCOL) |
| `mcpnotes-app/Services/SyncPlanner.swift` | new | **Pure** decision logic: what to upload, download or delete |
| `mcpnotes-app/Services/WebDAVSyncEngine.swift` | new | Carries out the plan and keeps the sync state |
| `mcpnotes-app/ViewModels/SyncCoordinator.swift` | new | Timer, "Sync now", status for the UI |
| `mcpnotes-app/Views/Sync/SyncSettingsView.swift` | new | The Sync page (shared iOS/macOS) |
| `mcpnotes-app/Services/FileService.swift` | change | Dedicated local folder when the provider is WebDAV |
| `mcpnotes-app/Views/Sidebar/SidebarView.swift` | change | Toolbar button → sheet |
| `mcpnotes-app/mcpnotes_App.swift` | change | Create and inject `SyncCoordinator`, sync on foreground |
| `mcpnotes-app/Views/Settings/SettingsView.swift` | optional | A macOS "Sync" tab that reuses the same view |
| `mcpnotes-appTests/SyncPlannerTests.swift` etc. | new | Tests |

### 3.3 `SyncSettings`: the model

```swift
enum SyncProvider: String, CaseIterable, Codable { case iCloud, webDAV }

enum SyncInterval: Int, CaseIterable, Codable {      // minutes; an Int raw value keeps UserDefaults simple
    case five = 5, fifteen = 15, thirty = 30, sixty = 60
}

@Observable
final class SyncSettings {
    var provider: SyncProvider { didSet { save() } }
    var serverURL: String       { didSet { save() } }
    var username: String        { didSet { save() } }
    var isAutomatic: Bool       { didSet { save() } }
    var interval: SyncInterval  { didSet { save() } }
    // password: NOT here, it goes in KeychainStore

    init(defaults: UserDefaults = .standard) { /* read the values from defaults */ }
    private func save() { /* write them back */ }
}
```
- `UserDefaults` ≈ `SharedPreferences`. Inject `defaults` so tests can use `UserDefaults(suiteName: "test-\(UUID())")`.
- Splitting `isAutomatic` + `interval` makes the UI binding simpler than a single enum with an associated value.

### 3.4 `KeychainStore`: the password

**Never put the password in UserDefaults.** It's a plain-text plist. Use the Keychain (≈ `flutter_secure_storage`, which uses the Keychain under the hood):

```swift
import Security

enum KeychainStore {
    static func setPassword(_ password: String, account: String) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "mcp-notes.webdav",
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)                     // replace if it exists
        var add = query
        add[kSecValueData as String] = Data(password.utf8)
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
    // password(account:) → SecItemCopyMatching with kSecReturnData + kSecMatchLimitOne
    // deletePassword(account:) → SecItemDelete
}
```
Works the same on iOS and macOS. In the macOS sandbox the app gets its own Keychain access group automatically.

### 3.5 `WebDAVClient`: speaking HTTP

WebDAV is HTTP with a few extra methods ([RFC 4918](https://www.rfc-editor.org/rfc/rfc4918)):

| Method | Use |
|---|---|
| `PROPFIND` + header `Depth: 1` | List a folder. Returns XML (`multistatus`) with one `<response>` per file: `href`, `getetag`, `getlastmodified`, `getcontentlength`, `resourcetype` |
| `GET` | Download a file |
| `PUT` | Upload a file (create or overwrite) |
| `DELETE` | Delete |
| `MKCOL` | Create a folder (the remote "MCP Notes" folder on first sync) |

Define a protocol first, so the engine can be tested with a mock:
```swift
struct RemoteFile: Equatable, Sendable {
    let name: String          // "My Note.md" (percent-decoded!)
    let etag: String?
    let modifiedAt: Date?
}

protocol WebDAVClienting: Sendable {
    func list() async throws -> [RemoteFile]
    func download(_ name: String) async throws -> Data
    func upload(_ data: Data, as name: String) async throws -> String?   // returns the new etag if the server sends one
    func delete(_ name: String) async throws
    func ensureFolderExists() async throws
}
```

A real request with `URLSession` (≈ `package:http`):
```swift
var request = URLRequest(url: folderURL)
request.httpMethod = "PROPFIND"
request.setValue("1", forHTTPHeaderField: "Depth")
request.setValue("application/xml", forHTTPHeaderField: "Content-Type")
let credentials = Data("\(user):\(password)".utf8).base64EncodedString()
request.setValue("Basic \(credentials)", forHTTPHeaderField: "Authorization")
request.httpBody = Data("""
  <?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop>
  <d:getetag/><d:getlastmodified/><d:resourcetype/></d:prop></d:propfind>
  """.utf8)

let (data, response) = try await URLSession.shared.data(for: request)
guard let http = response as? HTTPURLResponse, http.statusCode == 207 else { throw WebDAVError.badStatus }
```

Pitfalls:
- **Parse the XML with `XMLParser`** (Foundation, SAX-style delegate). Namespaces vary (`d:`, `D:`, none), so set `shouldProcessNamespaces = true` and match on the local element name.
- **File names contain spaces and umlauts.** Build URLs with `folderURL.appending(path: name)` and decode `href`s with `removingPercentEncoding`.
- The first `<response>` is the folder itself, so skip it. Skip sub-folders too (`resourcetype` contains `<collection/>`).
- `getlastmodified` is an HTTP date (`"Sun, 13 Dec 2026 10:00:00 GMT"`). Parse it with a `DateFormatter` using `locale = en_US_POSIX`.
- **"Test connection"** = `PROPFIND` with `Depth: 0` on the URL. `207` means OK, `401` means wrong credentials, `404` means wrong path.
- HTTP status codes do **not** throw on their own. Always check `statusCode`.

### 3.6 `SyncPlanner`: the brain, as a pure function

Comparing "local vs remote" is not enough: if a file exists only locally, was it **created** locally or **deleted** remotely? You need a third input, the **state from the last successful sync**. This is the classic three-way sync.

```swift
struct SyncRecord: Codable, Equatable {        // one per file, saved after every successful sync
    var remoteETag: String?
    var localModifiedAt: Date
}

enum SyncAction: Equatable {
    case upload(String), download(String)
    case deleteLocal(String), deleteRemote(String)
    case conflict(String)                       // changed on both sides
}

enum SyncPlanner {
    static func plan(local: [String: Date],              // name → modification date
                     remote: [String: RemoteFile],       // name → remote info
                     last: [String: SyncRecord]) -> [SyncAction] { … }
}
```

The decision table, per file name:

| Local | Remote | Last record | Action |
|---|---|---|---|
| ✓ | ✗ | ✗ | `upload` (new locally) |
| ✗ | ✓ | ✗ | `download` (new remotely) |
| ✓ | ✗ | ✓ | `deleteLocal` (deleted remotely). If it also changed locally → `upload` instead: the edit wins |
| ✗ | ✓ | ✓ | `deleteRemote` (deleted locally). If it also changed remotely → `download` instead |
| ✓ | ✓ | ✗ | `conflict`, unless the contents are equal (first sync of an existing vault) |
| ✓ | ✓ | ✓ | local changed (date ≠ record) **and** remote changed (etag ≠ record) → `conflict`; only local → `upload`; only remote → `download`; neither → nothing |
| ✗ | ✗ | ✓ | remove the record |

**Conflict:** never lose data. Download the remote version as `Name (conflict 2026-12-13).md` and keep the local one. The user merges them by hand.

**Renames** in the app (`FileService.renameNote`) show up as "old file deleted locally + new file created locally", so `deleteRemote(old)` + `upload(new)`. That's correct and needs no special case. The `uid:` in the frontmatter stays the same, so the app keeps the note's identity.

Because the planner is a pure function, you can test **every row of that table** in milliseconds without a network. Write these tests first.

### 3.7 `WebDAVSyncEngine`: carrying out the plan

```swift
actor WebDAVSyncEngine {
    init(client: any WebDAVClienting, localFolder: URL, stateURL: URL)
    func sync() async throws -> SyncResult   // e.g. counts of uploaded/downloaded/conflicts
}
```
Steps:
1. `client.ensureFolderExists()`
2. Scan the local folder for `*.md` (and image attachments, if you want; images are stored next to the notes, see `paste(_:)` in `MarkdownTextViewRepresentable+macOS.swift`).
3. `client.list()`
4. Load `sync-state.json` (`JSONDecoder`) and call `SyncPlanner.plan(…)`.
5. Run the actions. Write downloads with `data.write(to: url, options: .atomic)`.
6. After each successful action, update the record (the new etag and the local modification date **after** the write) and save `sync-state.json`.
7. Store `sync-state.json` in **Application Support**, **not** in the notes folder. Otherwise the app would sync its own state file.

It's an `actor`, so two syncs (timer + button) can't run its methods at the same time. Also keep an `isSyncing` flag in the coordinator, so you can skip a trigger while a sync is running.

### 3.8 `SyncCoordinator`: timer and status

```swift
@Observable
final class SyncCoordinator {
    enum Status: Equatable { case idle, syncing, failed(String) }

    private(set) var status: Status = .idle
    private(set) var lastSyncDate: Date?
    let settings: SyncSettings
    private let store: NoteStore
    private var autoTask: Task<Void, Never>?

    func syncNow() async {
        guard settings.provider == .webDAV, status != .syncing else { return }
        status = .syncing
        do {
            _ = try await makeEngine().sync()
            lastSyncDate = .now
            status = .idle
            store.scheduleExternalReload()       // existing hook: refresh the sidebar + reindex
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    func restartAutomaticSync() {               // call this on launch and whenever settings change
        autoTask?.cancel()
        guard settings.provider == .webDAV, settings.isAutomatic else { return }
        let minutes = settings.interval.rawValue
        autoTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.syncNow()
                try? await Task.sleep(for: .seconds(minutes * 60))
            }
        }
    }
}
```
In `mcpnotes_App.swift`, create it next to `noteStore`, inject it with `.environment(syncCoordinator)`, and call `syncNow()` in the existing `.onChange(of: scenePhase)` block (`mcpnotes_App.swift`, the comment above it explains why foreground reloads matter).

**Limitation:** on iOS the app is suspended in the background, so the timer runs **only while the app is open**. Syncing on foreground covers most cases. Real background sync (`BGAppRefreshTask`) is a later PR.

### 3.9 `FileService`: a dedicated local folder for WebDAV

In `FileService.notesDirectoryURL` (`FileService.swift:14`), add a check **before** the iCloud branch:
```swift
if SyncSettings.storedProvider == .webDAV {          // a static helper reading UserDefaults
    return webDAVLocalURL()                           // e.g. Documents/MCP Notes (WebDAV), created if missing
}
```
Why a separate folder: if the WebDAV mirror lived in iCloud Drive, two sync systems would fight over the same files.

When the user switches provider in the UI: save the setting → `await store.switchDirectory()` → `syncCoordinator.restartAutomaticSync()` → `syncNow()`.

**Open product questions** to raise with the maintainer in the PR or issue:
- When you switch from iCloud to WebDAV, should existing notes be **copied** into the WebDAV folder (and uploaded)? That's probably the expectation.
- How does this interact with the existing **custom folder** option in `StorageSettingsView`? Suggestion: WebDAV ignores it, or the UI disables one while the other is active.

### 3.10 `SyncSettingsView` and the entry point

```swift
struct SyncSettingsView: View {
    @Environment(SyncCoordinator.self) private var sync
    @State private var password = ""
    @State private var testResult: String?

    var body: some View {
        @Bindable var settings = sync.settings          // turns @Observable properties into $bindings
        Form {
            Section {
                Picker("Sync with", selection: $settings.provider) {
                    Text("iCloud").tag(SyncProvider.iCloud)
                    Text("WebDAV").tag(SyncProvider.webDAV)
                }
                .pickerStyle(.segmented)
            }
            if settings.provider == .webDAV {
                Section("Server") {
                    TextField("https://cloud.example.com/remote.php/dav/files/me/MCP%20Notes", text: $settings.serverURL)
                        .textContentType(.URL)
                    TextField("Username", text: $settings.username)
                    SecureField("Password", text: $password)
                    Button("Test Connection") { Task { await test() } }
                    if let testResult { Text(testResult).foregroundStyle(.secondary) }
                }
                Section("Schedule") {
                    Toggle("Sync automatically", isOn: $settings.isAutomatic)
                    if settings.isAutomatic {
                        Picker("Every", selection: $settings.interval) {
                            ForEach(SyncInterval.allCases, id: \.self) { Text("\($0.rawValue) min").tag($0) }
                        }
                    }
                    Button("Sync Now") { Task { await sync.syncNow() } }
                        .disabled(sync.status == .syncing)
                    // + last sync date / error text
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Sync")
        .onChange(of: settings.provider) { /* switchDirectory + restartAutomaticSync */ }
    }
}
```
iOS-only modifiers such as `.textInputAutocapitalization(.never)` or `.keyboardType(.URL)` don't exist on macOS. Wrap them in `#if os(iOS)`.

**Entry point on the main screen**, in `SidebarView.swift`:
- iOS: add a `ToolbarItem` in the `sidebarToolbar` for `#if os(iOS)` (around line 322).
- macOS: add one to `macSidebarToolbarItems` (around line 366).
- Both open the same sheet:
```swift
@State private var showSync = false
…
Button("Sync", systemImage: "arrow.triangle.2.circlepath") { showSync = true }
…
.sheet(isPresented: $showSync) {
    NavigationStack {
        SyncSettingsView()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showSync = false } } }
    }
    #if os(macOS)
    .frame(minWidth: 450, minHeight: 400)
    #endif
}
```
Optional: show the status on the icon (spinning while syncing, `exclamationmark.arrow.triangle.2.circlepath` on error). On macOS you can also add a "Sync" `Tab` in `SettingsView.swift` that shows the same `SyncSettingsView()`.

### 3.11 The MCP server
The MCP server (`mcpnotes-server/NotesService.swift`) finds the notes folder on its own: `MCPNOTES_DIR`, then iCloud, then the sandbox container. When WebDAV is active it would look in the wrong place. The simplest fix is to make `MCPSettingsView`'s generated config snippets set `MCPNOTES_DIR` to `FileService.notesDirectoryURL`. Do this in the last PR.

---

## Part 4: Step-by-step roadmap

Small PRs that each build and work on their own, easiest first. Each step teaches you something new.

| # | Step | You learn | Done when |
|---|---|---|---|
| 0 | Clone, build, run on Mac + iOS simulator; run `mcpnotes-appTests` | Xcode, schemes, simulator | Both platforms run, tests are green |
| 1 | `SyncSettingsView` with static content + toolbar button + sheet (iOS and macOS) | Views, `@State`, `.sheet`, toolbars, `#Preview` | The sheet opens from the sidebar on both platforms |
| 2 | `SyncSettings` + `KeychainStore`, wire up the form (`@Bindable`) | `@Observable`, bindings, UserDefaults, Keychain | Values survive an app restart; unit test for saving and loading |
| 3 | `WebDAVClient` + "Test connection" against rclone | `URLSession`, async/await, `XMLParser`, error handling | Shows OK / wrong password / not found correctly |
| 4 | `SyncPlanner` + **tests for every row of the decision table** | Enums with associated values, pure functions, Swift Testing | All planner tests pass |
| 5 | `WebDAVSyncEngine` + "Sync now" + `MockWebDAVClient` tests | `actor`, `Codable`, file I/O | Files appear in `~/dav-test` and back |
| 6 | Switch the local folder for WebDAV in `FileService`; provider switching | Integrating with existing code, `switchDirectory()` | Switching provider reloads the sidebar from the right folder |
| 7 | `SyncCoordinator` automatic mode + sync on foreground | `Task` loops, cancellation, `scenePhase` | Editing a file in `~/dav-test` shows up in the app after ≤ the interval |
| 8 | Polish: error alert, status icon, conflict files, migrating notes on switch, `MCPNOTES_DIR`, update `CLAUDE.md` | | Ready for a full review |

Tips:
- Before step 6, open an **issue or discussion** with the maintainer about the design in 3.1 and the open questions in 3.9. That avoids rework.
- Keep each PR small and buildable on **both** platforms. Before you push, run both `xcodebuild … build` commands from 1.3.
- When the compiler error makes no sense (common in SwiftUI's `body`), comment out half of the view until it builds. SwiftUI type-checking errors often point to the wrong line.
- Never test against your real notes: use a test vault and the rclone server.

---

## Part 5: Resources

- **Swift language:** [The Swift Programming Language: A Swift Tour](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/guidedtour/) (2–3 hours, read this first)
- **SwiftUI:** Apple's [SwiftUI Tutorials](https://developer.apple.com/tutorials/swiftui) and [Develop in Swift](https://developer.apple.com/tutorials/develop-in-swift)
- **Practice:** [Hacking with Swift: 100 Days of SwiftUI](https://www.hackingwithswift.com/100/swiftui) (free; days 1–15 cover the language)
- **Concurrency:** [Swift Concurrency](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/concurrency/) (async/await, actors, Task)
- **Testing:** [Swift Testing documentation](https://developer.apple.com/documentation/testing)
- **Networking:** [URLSession](https://developer.apple.com/documentation/foundation/urlsession), [XMLParser](https://developer.apple.com/documentation/foundation/xmlparser)
- **Keychain:** [Storing keys in the keychain](https://developer.apple.com/documentation/security/storing-keys-in-the-keychain)
- **WebDAV:** [RFC 4918](https://www.rfc-editor.org/rfc/rfc4918) (sections 9.1 PROPFIND and 9.3 MKCOL), [Nextcloud WebDAV docs](https://docs.nextcloud.com/server/latest/developer_manual/client_apis/WebDAV/basic.html)
- **This project:** `CLAUDE.md` (architecture, conventions, build commands)
