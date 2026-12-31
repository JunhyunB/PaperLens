import Foundation

/// The addresses a page or a paper may ask the app for. They come from outside.
/// In web page mode the page's own scripts run, and they can ask without a click.
public enum OutsideLink {
    /// Web and mail addresses only. Another scheme starts whatever app answers to it, and `file:` opens or runs a local file.
    public static func opens(_ url: URL) -> Bool {
        ["http", "https", "mailto"].contains(url.scheme?.lowercased())
    }

    /// What a view may load in itself while it shows a page: the web, a file the app gave it, and what a page makes for its own frames.
    /// The app has to turn the rest down. Left to itself, WebKit hands an address it cannot load to the system.
    public static func loads(_ url: URL) -> Bool {
        ["http", "https", "file", "about", "data", "blob"].contains(url.scheme?.lowercased())
    }
}
