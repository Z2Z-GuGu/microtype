import Foundation

/// Bundle registration keys required for macOS to list the app under Input Sources.
enum InfoPlistTests {
    private static let bundleID = "com.microtype.inputmethod.microtype"
    private static let modeID = "com.microtype.inputmethod.microtype.dictation"

    static var all: [TestCase] {
        [
            TestCase("InfoPlist.requiredInputMethodKeys") {
                let plist = try loadInfoPlist()
                expectEqual(plist["CFBundleIdentifier"] as? String, bundleID)
                expectEqual(AppInfo.bundleIdentifier, bundleID)
                expect(bundleID.contains(".inputmethod."), "IMKit only discovers bundle ids containing '.inputmethod.'")
                expectEqual(plist["InputMethodConnectionName"] as? String, bundleID + "_Connection")
                expectEqual(AppInfo.connectionName, bundleID + "_Connection")
                expectEqual(plist["InputMethodServerControllerClass"] as? String, "MicrotypeInputController")
                expect(NSClassFromString("MicrotypeInputController") != nil, "controller class must be visible to IMK by its ObjC name")
                expectEqual(plist["LSUIElement"] as? Bool, true)
                expect((plist["LSBackgroundOnly"] as? Bool) != true, "UI input method must not be background-only")
                expectEqual(
                    plist["TICapsLockLanguageSwitchCapable"] as? Bool,
                    true,
                    "without this key macOS ignores Caps Lock and keeps toggling uppercase instead of switching to ABC"
                )
                let repertoire = plist["tsInputMethodCharacterRepertoireKey"] as? [String] ?? []
                expect(repertoire.contains("Hans"), "Chinese input must be discoverable under Simplified Chinese")
                expect(
                    !repertoire.contains("Latn"),
                    "a Latn repertoire entry makes macOS treat the IME as Latin-capable and disables Caps Lock switch to ABC"
                )
            },

            TestCase("InfoPlist.componentInputModeDictRegistersVisibleMode") {
                let plist = try loadInfoPlist()
                guard let component = plist["ComponentInputModeDict"] as? [String: Any],
                      let list = component["tsInputModeListKey"] as? [String: Any],
                      let mode = list[modeID] as? [String: Any] else {
                    expect(false, "ComponentInputModeDict.tsInputModeListKey must contain \(modeID)")
                    return
                }
                expectEqual(mode["TISInputSourceID"] as? String, modeID)
                expectEqual(mode["TISIntendedLanguage"] as? String, "zh-Hans")
                expectEqual(mode["tsInputModeIsVisibleKey"] as? Bool, true)
                expectEqual(mode["tsInputModeScriptKey"] as? String, "smSimpChinese")
                expectEqual(mode["tsInputModeMenuIconFileKey"] as? String, "menu_icon.pdf")
                let ordered = component["tsVisibleInputModeOrderedArrayKey"] as? [String] ?? []
                expect(ordered.contains(modeID), "visible ordered array must list the mode")
            },

            TestCase("InfoPlist.menuIconAndLocalizedModeNameExist") {
                let plist = try loadInfoPlist()
                let icon = plist["tsInputMethodIconFileKey"] as? String
                expectEqual(icon, "menu_icon.pdf")
                let resources = resourcesDir()
                expect(FileManager.default.fileExists(atPath: resources.appendingPathComponent("menu_icon.pdf").path))
                let stringsURL = resources.appendingPathComponent("InfoPlist.strings")
                let strings = (try? String(contentsOf: stringsURL, encoding: .utf8)) ?? ""
                expect(strings.contains("\"\(modeID)\" = \"Microtype\";"), "InfoPlist.strings must localize the mode id so Input Sources shows a name")
                expect(strings.contains("\"CFBundleDisplayName\" = \"Microtype\";"))
            },
        ]
    }

    private static func resourcesDir() -> URL {
        if let raw = ProcessInfo.processInfo.environment["MICROTYPE_RESOURCES_DIR"], !raw.isEmpty {
            return URL(fileURLWithPath: raw, isDirectory: true)
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources", isDirectory: true)
    }

    private static func loadInfoPlist() throws -> [String: Any] {
        let url = resourcesDir().appendingPathComponent("Info.plist")
        let data = try Data(contentsOf: url)
        guard let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            throw NSError(domain: "InfoPlistTests", code: 1)
        }
        return plist
    }
}
