import Contacts
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// "Santiago" in the share sheet of another app: the place in what was shared, in a small sheet. A share sheet may not open its app (iOS
/// offers it to no public call), so the place waits in the app group, the sheet says so, and Santiago plans the trip there when it is
/// opened within a quarter of an hour (`OutsideStore.takeWaiting`).
@objc(ShareController)
final class ShareController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let model = ShareModel(done: { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) })
        let host = UIHostingController(rootView: ShareScreen(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        Task { model.found(await SharedItems.read(items)) }
        // (an app that never hands over what it promised)
        Task {
            try? await Task.sleep(for: .seconds(ShareModel.readsS))
            model.giveUp()
        }
    }
}

/// What the other app handed over, as the title, the text and the link that `SharedPlace` reads.
enum SharedItems {
    static func read(_ items: [NSExtensionItem]) async -> SharedPlace.Shared {
        var titles: [String] = [], texts: [String] = [], links: [String] = []
        for item in items {
            if let t = item.attributedTitle?.string { titles.append(t) }
            if let t = item.attributedContentText?.string { texts.append(t) }
            for a in item.attachments ?? [] {
                if a.hasItemConformingToTypeIdentifier(UTType.vCard.identifier), let card = await data(a, .vCard) { add(
                    card,
                    &titles,
                    &texts,
                    &links
                ) } else if a.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                            let url = await url(a) { if !url.isFileURL { links.append(url.absoluteString) } }
                else if a.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                        let text = await text(a) { texts.append(text) }
            }
        }
        func one(_ all: [String]) -> String? {
            var seen = Set<String>()
            let s = all.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: "\n")
            return s.isEmpty ? nil : s
        }
        return .init(title: one(titles), text: one(texts), url: one(links))
    }

    /// A contact's card, also the one Apple Maps adds to a place: its name, address and map link.
    private static func add(_ card: Data, _ titles: inout [String], _ texts: inout [String], _ links: inout [String]) {
        guard let c = try? CNContactVCardSerialization.contacts(with: card).first else { return }
        let person = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
        titles.append(person.isEmpty ? c.organizationName : person)
        if let a = c.postalAddresses.first?
            .value
        {
            texts
                .append([a.street, "\(a.postalCode) \(a.city)"]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }.joined(separator: "\n"))
        }
        links += c.urlAddresses.map { $0.value as String }.filter { $0.contains("maps") }
    }

    private static func data(_ a: NSItemProvider, _ type: UTType) async -> Data? {
        await withCheckedContinuation { done in _ = a.loadDataRepresentation(for: type) { data, _ in
            done.resume(returning: data)
        } }
    }
    private static func url(_ a: NSItemProvider) async -> URL? {
        await withCheckedContinuation { done in _ = a.loadObject(ofClass: URL.self) { url, _ in
            done.resume(returning: url)
        } }
    }
    private static func text(_ a: NSItemProvider) async -> String? {
        await withCheckedContinuation { done in _ = a.loadObject(ofClass: String.self) { text, _ in
            done.resume(returning: text)
        } }
    }
}
