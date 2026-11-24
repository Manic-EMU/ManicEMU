//
//  ContentProvider.swift
//  ManicEmuTVTopShelf
//
//  Created by Daiuno on 2026/11/24.
//  Copyright © 2026 Manic EMU. All rights reserved.
//

import TVServices

class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent() async -> (any TVTopShelfContent)? {
        guard let snapshot = TopShelfSnapshot.load() else { return nil }
        var sections: [TVTopShelfItemCollection<TVTopShelfSectionedItem>] = []
        if let history = historySection(snapshot) {
            sections.append(history)
        }
        if let library = librarySection(snapshot) {
            sections.append(library)
        }
        guard !sections.isEmpty else { return nil }
        return TVTopShelfSectionedContent(sections: sections)
    }

    private func historySection(_ snapshot: TopShelfSnapshot) -> TVTopShelfItemCollection<TVTopShelfSectionedItem>? {
        let items = snapshot.recents.prefix(TopShelfSnapshot.recentLimit).compactMap { recent in
            item(identifier: "history-\(recent.wide ? "wide" : "square")-\(recent.library)-\(recent.hostId ?? "")-\(recent.id)-\(recent.imageToken.topShelfToken)",
                 title: recent.title,
                 shape: recent.wide ? .hdtv : .square,
                 image1x: recent.image1x,
                 image2x: recent.image2x,
                 url: TopShelfLink.play(id: recent.id, library: recent.library, hostId: recent.hostId).url)
        }
        guard !items.isEmpty else { return nil }
        let section = TVTopShelfItemCollection(items: items)
        section.title = snapshot.historyTitle
        return section
    }

    private func librarySection(_ snapshot: TopShelfSnapshot) -> TVTopShelfItemCollection<TVTopShelfSectionedItem>? {
        let items = snapshot.libraries.compactMap { card in
            item(identifier: "library-\(card.name)-\(card.imageToken.topShelfToken)",
                 title: card.title,
                 shape: .square,
                 image1x: card.image1x,
                 image2x: card.image2x,
                 url: TopShelfLink.library(name: card.name).url)
        }
        guard !items.isEmpty else { return nil }
        let section = TVTopShelfItemCollection(items: items)
        section.title = snapshot.libraryTitle
        return section
    }

    private func item(identifier: String,
                      title: String,
                      shape: TVTopShelfSectionedItem.ImageShape,
                      image1x: String,
                      image2x: String,
                      url: URL) -> TVTopShelfSectionedItem? {
        guard let url1x = existingFileURL(named: image1x),
              let url2x = existingFileURL(named: image2x) else { return nil }
        let item = TVTopShelfSectionedItem(identifier: identifier)
        item.imageShape = shape
        item.title = title
        item.setImageURL(url1x, for: .screenScale1x)
        item.setImageURL(url2x, for: .screenScale2x)
        let action = TVTopShelfAction(url: url)
        item.playAction = action
        item.displayAction = action
        return item
    }

    private func existingFileURL(named name: String) -> URL? {
        guard let url = TopShelfSnapshot.fileURL(named: name),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }
}
