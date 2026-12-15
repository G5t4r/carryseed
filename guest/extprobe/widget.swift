// SPDX-License-Identifier: GPL-3.0-or-later
// The widget half of extprobe (README.md): reads what the app left in the App Group container
// and the shared keychain group, shows it, and answers in the group container (widget.txt).
import Foundation
import Security
import SwiftUI
import WidgetKit

let group = "group.dev.carryseed.extprobe"
let keychainGroup = "PROBETEAM1.dev.carryseed.extprobe.shared"

func probe() -> String {
  var lines: [String] = []
  if let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
    let app = (try? String(contentsOf: dir.appendingPathComponent("app.txt"), encoding: .utf8)) != nil
    lines.append(app ? "group: app.txt" : "group: no app.txt")
    let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: "extprobe", kSecAttrAccount as String: "shared",
                                kSecAttrAccessGroup as String: keychainGroup, kSecReturnData as String: true]
    var out: CFTypeRef?
    let st = SecItemCopyMatching(query as CFDictionary, &out)
    lines.append("keychain: \(st)")
    try? (lines.joined(separator: ", ") + "\n").write(to: dir.appendingPathComponent("widget.txt"),
                                                      atomically: true, encoding: .utf8)
  } else {
    lines.append("group: no container")
  }
  return lines.joined(separator: "\n")
}

struct Entry: TimelineEntry {
  let date: Date
  let text: String
}

struct Provider: TimelineProvider {
  func placeholder(in context: Context) -> Entry { Entry(date: .now, text: "Extension Probe") }
  func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
    completion(Entry(date: .now, text: probe()))
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
    completion(Timeline(entries: [Entry(date: .now, text: probe())], policy: .after(.now + 60)))
  }
}

@main
struct ProbeWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "extprobe", provider: Provider()) { entry in
      Text(entry.text).font(.caption).containerBackground(.white, for: .widget)
    }
    .configurationDisplayName("Extension Probe")
    .description("Checks the App Group and keychain it shares with its app.")
    .supportedFamilies([.systemSmall, .systemMedium])
  }
}
