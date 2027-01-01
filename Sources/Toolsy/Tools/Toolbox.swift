import SwiftUI

/// The models behind the tools, made once at launch. Whether one of them does anything while nobody looks is its own to
/// decide; a debug run on scratch data gets ones that leave the Mac alone (`isSimulated`).
final class Toolbox {
    let clipboard: ClipboardModel
    let shelf: ShelfModel
    let notes: NotesModel
    let actions: SystemActions
    let network: NetworkModel
    let devices: DevicesModel
    let apps: AppsModel
    let files: LargeFilesModel
    let keys: HotKeys

    /// `root` is the folder of Toolsy's own files, `home` the user's, or a stand-in for it.
    init(root: URL, home: URL, isSimulated: Bool, panel: PanelState) {
        clipboard = ClipboardModel(folder: root.appending(path: "Clipboard", directoryHint: .isDirectory), panel: panel, isSimulated: isSimulated)
        shelf = ShelfModel(root: root, panel: panel, isSimulated: isSimulated)
        notes = NotesModel(file: root.appending(path: "Notes.json"), panel: panel, isSimulated: isSimulated)
        actions = SystemActions(panel: panel, isSimulated: isSimulated, shelf: shelf)
        network = NetworkModel(file: root.appending(path: "SpeedTests.json"), panel: panel, isSimulated: isSimulated)
        devices = DevicesModel(panel: panel, isSimulated: isSimulated)
        apps = AppsModel(home: home, panel: panel, isSimulated: isSimulated)
        files = LargeFilesModel(home: home, panel: panel, isSimulated: isSimulated)
        keys = HotKeys(file: root.appending(path: "Shortcuts.json"), isSimulated: isSimulated)
    }

    func start() {
        clipboard.start()
        keys.start()
    }

    /// Before Toolsy quits.
    func stop() {
        clipboard.stop()
        notes.save()
        network.cancel()
        devices.stop()
        actions.stop()
        keys.stop()
    }
}

extension View {
    func toolbox(_ toolbox: Toolbox) -> some View {
        environment(toolbox.clipboard)
            .environment(toolbox.shelf)
            .environment(toolbox.notes)
            .environment(toolbox.actions)
            .environment(toolbox.network)
            .environment(toolbox.devices)
            .environment(toolbox.apps)
            .environment(toolbox.files)
            .environment(toolbox.keys)
    }
}
