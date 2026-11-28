import AppKit

/// A main menu is never shown for an `LSUIElement` app, but AppKit still routes key equivalents through
/// it while skey is active. Without it ⌘C / ⌘V / ⌘A would not work in the settings text fields and ⌘W
/// would not close windows.
@MainActor
enum MainMenu {
    static func make(target: AnyObject, showSettings: Selector, showAbout: Selector) -> NSMenu {
        let main = NSMenu(title: "Main Menu")

        let appMenu = NSMenu(title: "skey")
        appMenu.addItem(item("About skey", showAbout, "", target: target))
        appMenu.addItem(.separator())
        appMenu.addItem(item("Settings…", showSettings, ",", target: target))
        appMenu.addItem(.separator())
        appMenu.addItem(item("Hide skey", #selector(NSApplication.hide(_:)), "h"))
        appMenu.addItem(.separator())
        appMenu.addItem(item("Quit skey", #selector(NSApplication.terminate(_:)), "q"))
        main.addItem(submenuItem(appMenu))

        let edit = NSMenu(title: "Edit")
        edit.addItem(item("Undo", Selector(("undo:")), "z"))
        let redo = item("Redo", Selector(("redo:")), "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
        edit.addItem(item("Copy", #selector(NSText.copy(_:)), "c"))
        edit.addItem(item("Paste", #selector(NSText.paste(_:)), "v"))
        edit.addItem(item("Select All", #selector(NSText.selectAll(_:)), "a"))
        main.addItem(submenuItem(edit))

        let window = NSMenu(title: "Window")
        window.addItem(item("Close", #selector(NSWindow.performClose(_:)), "w"))
        window.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        main.addItem(submenuItem(window))

        return main
    }

    private static func item(_ title: String, _ action: Selector, _ key: String, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target
        return item
    }

    private static func submenuItem(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}
