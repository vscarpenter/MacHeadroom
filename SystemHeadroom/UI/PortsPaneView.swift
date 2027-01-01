import AppKit
import SwiftUI

/// The classic skin's Network pane: live throughput above listening ports.
/// Rows are uniform height so the pane's ideal height can never depend on content.
struct PortsPaneView: View {
  let store: MonitorStore
  var filterQuery: String = ""

  var body: some View {
    if store.lastUpdated == nil {
      Text("No data yet")
        .foregroundStyle(.secondary)
        .padding(.vertical, 20)
    } else {
      StatRowView(row: NetworkPresentation.throughputRow(store.networkThroughput))

      Text("Listening ports")
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
        .accessibilityAddTraits(.isHeader)

      if let rawRows = store.portGroups {
        if rawRows.isEmpty {
          Text("No listening ports")
            .foregroundStyle(.secondary)
            .padding(.vertical, 20)
        } else {
          let rows = PopoverFilter.filterPortGroups(rawRows, query: filterQuery)
          if rows.isEmpty {
            Text("No matches for “\(PopoverFilter.normalizedQuery(filterQuery))”")
              .foregroundStyle(.secondary)
              .padding(.vertical, 20)
          } else {
            ForEach(rows) { row in
              PortRowView(group: row, store: store)
            }
          }
        }
      } else {
        Text("Ports unavailable")
          .foregroundStyle(.secondary)
          .padding(.vertical, 20)
      }
    }
  }
}

struct PortRowView: View {
  let group: PortGroup
  let store: MonitorStore
  var handler: PortActionHandler = .live

  private var glossaryEntry: ProcessGlossary.Entry? {
    PortRowPresentation.glossaryEntry(for: group)
  }

  var body: some View {
    HStack(spacing: 8) {
      HStack(spacing: 8) {
        Image(nsImage: PortRowPresentation.icon(for: group))
          .resizable()
          .frame(width: 18, height: 18)
          .accessibilityHidden(true)

        if let entry = glossaryEntry {
          VStack(alignment: .leading, spacing: 1) {
            Text(entry.friendlyName)
              .lineLimit(1)
            Text(group.name)
              .font(.caption2)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        } else {
          Text(group.name)
            .lineLimit(1)
        }

        if group.isSystem {
          Text("system")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(.quaternary, in: Capsule())
        }

        Spacer(minLength: 8)

        PortBadgesView(ports: group.ports)
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(PortRowPresentation.accessibilityLabel(for: group))

      PortRowMenuButton(
        group: group,
        store: store,
        handler: handler,
        accessibilityName: PortRowPresentation.displayName(for: group))
    }
    .frame(minHeight: 26)
    .contentShape(Rectangle())
    .help(PortRowPresentation.helpText(for: group))
    .accessibilityElement(children: .contain)
    .portRowMenu(for: group, store: store, handler: handler)
  }
}

/// Shared port badge strip for both popover skins, matching `PortRowActions.flatItemLimit`.
struct PortBadgesView: View {
  let ports: [ListeningPort]
  var overflowColor: Color = .secondary

  var body: some View {
    HStack(spacing: 4) {
      ForEach(ports.prefix(PortRowActions.flatItemLimit), id: \.self) { port in
        PortBadge(port: port)
      }
      if ports.count > PortRowActions.flatItemLimit {
        Text("+\(ports.count - PortRowActions.flatItemLimit)")
          .font(.system(.caption2, design: .monospaced))
          .foregroundStyle(overflowColor)
          .lineLimit(1)
          .fixedSize()
      }
    }
  }
}

struct PortBadge: View {
  let port: ListeningPort

  var body: some View {
    Text(port.transport == .udp ? "\(String(port.number)) udp" : String(port.number))
      .font(.system(.caption2, design: .monospaced))
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, 5)
      .padding(.vertical, 2)
      .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
  }
}
