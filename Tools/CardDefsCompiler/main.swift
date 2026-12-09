//
//  main.swift
//  CardDefsCompiler
//
//  Created by Francisco Moraes on 8/21/26.
//  Copyright © 2026 Benjamin Michotte. All rights reserved.
//
//  Build-time tool: transcodes HearthSim's CardDefs XML into the binary blob
//  Database.loadDatabase reads. Run from the "Compile CardDefs" build phase.
//  The app uses the same transcoder for client-side updates.
//
//  hsdata used to ship every card in a single CardDefs.xml, but as of its
//  "split CardDefs.xml by card set" commit the Battlegrounds and Mercenaries
//  entities live in CardDefs.Bacon.xml and CardDefs.Lettuce.xml. All of them go
//  into one blob, so the tool takes any number of sources and concatenates them
//  in the order given; the card sets are disjoint, so nothing collides.
//
//  usage: CardDefsCompiler <CardDefs.xml>... <CardDefs.bin>
//

import Foundation

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    FileHandle.standardError.write(Data("usage: CardDefsCompiler <CardDefs.xml>... <CardDefs.bin>\n".utf8))
    exit(2)
}
let sources = arguments[1..<(arguments.count - 1)].map { URL(fileURLWithPath: $0) }
let destination = URL(fileURLWithPath: arguments[arguments.count - 1])

let started = Date()
let transcoder = CardDefsTranscoder()
let outputBytes: Int
do {
    for source in sources {
        try transcoder.addSource(source)
    }
    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    outputBytes = try transcoder.write(to: destination)
} catch {
    FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
    exit(1)
}

print(String(format: "CardDefsCompiler: %d files, %d entities, %d tags, %d localized tags, %.1f MB -> %.1f MB in %.1fs",
             sources.count, transcoder.entities, transcoder.tags, transcoder.localized,
             Double(transcoder.inputBytes) / 1_048_576, Double(outputBytes) / 1_048_576,
             -started.timeIntervalSinceNow))
