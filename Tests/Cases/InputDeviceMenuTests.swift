import Foundation

enum InputDeviceMenuTests {
    static var all: [TestCase] {
        [
            TestCase("InputDeviceMenu.alwaysStartsWithSystemDefault") {
                let choices = InputDeviceMenu.choices(
                    devices: [
                        AudioInputDeviceInfo(uid: "uid-a", name: "MacBook 麦克风"),
                        AudioInputDeviceInfo(uid: "uid-b", name: "USB 麦克风"),
                    ],
                    selectedUID: ""
                )
                expectEqual(choices.first, InputDeviceChoice(title: InputDeviceMenu.defaultTitle, uid: ""))
                expectEqual(choices.count, 3)
                expectEqual(choices[1].title, "MacBook 麦克风")
                expectEqual(choices[1].uid, "uid-a")
                expectEqual(choices[2].uid, "uid-b")
            },

            TestCase("InputDeviceMenu.selectedUIDSelectsMatchingIndex") {
                let devices = [
                    AudioInputDeviceInfo(uid: "uid-a", name: "MacBook 麦克风"),
                    AudioInputDeviceInfo(uid: "uid-b", name: "USB 麦克风"),
                ]
                let choices = InputDeviceMenu.choices(devices: devices, selectedUID: "uid-b")
                expectEqual(InputDeviceMenu.selectedIndex(choices: choices, uid: "uid-b"), 2)
                expectEqual(InputDeviceMenu.selectedIndex(choices: choices, uid: ""), 0)
                expectEqual(InputDeviceMenu.selectedIndex(choices: choices, uid: "unknown"), 0)
            },

            TestCase("InputDeviceMenu.unavailableConfiguredUIDStaysSelectable") {
                let choices = InputDeviceMenu.choices(
                    devices: [AudioInputDeviceInfo(uid: "uid-a", name: "MacBook 麦克风")],
                    selectedUID: "gone-device"
                )
                expectEqual(choices.last?.uid, "gone-device")
                expect(choices.last?.title.contains("当前不可用") == true)
                let index = InputDeviceMenu.selectedIndex(choices: choices, uid: "gone-device")
                expectEqual(index, choices.count - 1)
            },

            TestCase("InputDeviceMenu.duplicateNamesAreDisambiguatedWithUID") {
                let choices = InputDeviceMenu.choices(
                    devices: [
                        AudioInputDeviceInfo(uid: "uid-1", name: "USB Audio"),
                        AudioInputDeviceInfo(uid: "uid-2", name: "USB Audio"),
                        AudioInputDeviceInfo(uid: "uid-3", name: "Built-in"),
                    ],
                    selectedUID: ""
                )
                expectEqual(choices[1].title, "USB Audio (uid-1)")
                expectEqual(choices[2].title, "USB Audio (uid-2)")
                expectEqual(choices[3].title, "Built-in")
            },

            TestCase("InputDeviceMenu.skipsEmptyDeviceUIDs") {
                let choices = InputDeviceMenu.choices(
                    devices: [AudioInputDeviceInfo(uid: "", name: "Broken")],
                    selectedUID: ""
                )
                expectEqual(choices.count, 1)
                expectEqual(choices[0].uid, "")
            },
        ]
    }
}
