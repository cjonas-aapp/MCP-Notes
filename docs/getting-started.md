# Getting Started

← [Documentation index](README.md)

## Requirements

| | Version |
|---|---|
| macOS (to develop) | 26 or later |
| Xcode | 26 or later |
| Run targets | macOS 26+, iOS 26+, iPadOS 26+ |

Dependencies are Swift packages and are resolved automatically by Xcode (Swift Package Manager) when you open the project. You don't need CocoaPods or Carthage.

## Prepare Xcode

```bash
sudo xcode-select -s /Applications/Xcode.app
```
Makes the full Xcode installation the active developer toolchain. Without this, `xcodebuild` may use the smaller Command Line Tools, which can't build apps. `sudo` is needed because the setting applies system-wide.

```bash
xcodebuild -runFirstLaunch
```
Installs the extra system components Xcode needs and accepts the license. Run it once after installing or updating Xcode.

Then, under Xcode → Settings → **Components**, download an **iOS Simulator** runtime. You only need it to run the iOS app.

## Clone and open

```bash
git clone https://github.com/sergeydi/MCP-Notes.git
```
Downloads the repository into a new `MCP-Notes` folder. If you want to contribute, clone your own fork instead (see [Contributing](contributing.md)).

```bash
cd MCP-Notes
```
Moves into the project folder. All later commands are run from here.

```bash
open mcpnotes-mac.xcodeproj
```
Opens the project in Xcode. On first open, Xcode downloads the Swift packages, which can take a minute.

## Signing

1. Under Xcode → Settings → **Accounts**, add your Apple ID.
2. Select target `mcpnotes-app` → **Signing & Capabilities** and choose your team. If the bundle ID is taken, change it locally, and don't commit that change.
3. iCloud capabilities need a paid Apple Developer account. Without iCloud, the app falls back to a local folder (see [Notes & Storage](storage-and-sync.md)).

## Build and run

In Xcode, pick the scheme **`mcpnotes-app`**, choose **My Mac** or an iPhone/iPad simulator, and press **⌘R**.

You can also build from the command line. Each `xcodebuild` call names the project (`-project`), what to build (`-scheme`) and where it runs (`-destination`):

```bash
xcodebuild -project mcpnotes-mac.xcodeproj -scheme mcpnotes-app -destination 'platform=macOS' build
```
Builds the Mac app. Use it to check that your change compiles on macOS. To start the app, use ⌘R in Xcode.

```bash
xcodebuild -project mcpnotes-mac.xcodeproj -scheme mcpnotes-app -destination 'generic/platform=iOS Simulator' build
```
Builds the iOS app for the simulator, without picking a specific device. The same build runs on iPhone and iPad. Run both builds before you push, because some files compile only on one platform.

## Run tests

```bash
xcodebuild test -project mcpnotes-mac.xcodeproj -scheme mcpnotes-appTests -destination 'platform=macOS'
```
Runs the app's unit tests on macOS. This is the main test suite.

```bash
xcodebuild test -project mcpnotes-mac.xcodeproj -scheme mcpnotes-appTests -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M4)'
```
Runs the same tests in an iOS simulator. The `name=` must match a simulator installed on your Mac; `xcrun simctl list devices` shows them.

```bash
xcodebuild test -project mcpnotes-mac.xcodeproj -scheme mcpnotes-serverTests -destination 'platform=macOS'
```
Runs the tests of the MCP server, which is a separate program (see [MCP Server](mcp-server.md)).

```bash
xcodebuild test -project mcpnotes-mac.xcodeproj -scheme mcpnotes-appTests \
  -destination 'platform=macOS' -only-testing:mcpnotes-appTests/NoteStoreTests
```
Runs only one test suite (or one test, if you add `/testName`). Much faster while working on one component. The `\` continues the command on the next line.

See [Testing](testing.md) for conventions and mocks.

## Install on a physical iPhone or iPad

```bash
xcrun devicectl list devices
```
Lists the iPhones and iPads paired with this Mac, with their ids. Copy the id of the device you want to use.

```bash
xcodebuild -project mcpnotes-mac.xcodeproj -scheme mcpnotes-app -destination 'id=<device-id>' build
```
Builds the app for that specific device. Using the real id (not `generic/platform=iOS`) makes Xcode sign it with a matching provisioning profile.

```bash
APP_PATH="$(find "$HOME/Library/Developer/Xcode/DerivedData" -maxdepth 1 -iname 'mcpnotes-mac-*' | head -1)/Build/Products/Debug-iphoneos/MCP Notes.app"
```
Finds the built `.app` and stores its path in the variable `APP_PATH`. Xcode puts build output in `DerivedData` under a folder name with a random suffix (`mcpnotes-mac-abc123…`), so `find` looks it up. Don't put quotes around the `mcpnotes-mac-*` pattern itself, or the `*` stops working.

```bash
xcrun devicectl device install app --device <device-id> "$APP_PATH"
```
Installs the app on the device. The quotes around `$APP_PATH` matter because the path contains a space (`MCP Notes.app`).

```bash
xcrun devicectl device process launch --device <device-id> mcp-notes
```
Starts the app on the device. It's identified by its bundle id (`mcp-notes`), not by its display name.

## Adding files

The project uses **synchronized folders** (`PBXFileSystemSynchronizedRootGroup`). A new `.swift` file placed in a target's folder is compiled automatically for both macOS and iOS, and you don't need to edit `project.pbxproj`. The exception is a file that must be limited to one platform; see [Platforms](platforms.md#platform-filtering).
