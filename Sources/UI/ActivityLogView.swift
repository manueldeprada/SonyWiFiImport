import AppKit
import SwiftUI

/// The activity log, shown in its own window so its list scrolls on its own.
struct ActivityLogView: View {
    private var log: ActivityLog { ActivityLog.shared }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                List(log.entries) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(entry.date.formatted(date: .omitted, time: .standard))
                            .foregroundStyle(.tertiary)
                        Text(entry.message)
                            .foregroundStyle(entry.level == .error ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                            .textSelection(.enabled)
                    }
                    .font(.system(.callout, design: .monospaced))
                    .id(entry.id)
                }
                .overlay {
                    if log.entries.isEmpty {
                        Text("No activity yet.").foregroundStyle(.secondary)
                    }
                }
                .onAppear { if let last = log.entries.last { proxy.scrollTo(last.id, anchor: .bottom) } }
                .onChange(of: log.entries.last?.id) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
            Divider()
            HStack {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(log.plainText, forType: .string)
                }
                .disabled(log.entries.isEmpty)
                Button("Clear") { log.clear() }
                    .disabled(log.entries.isEmpty)
                Spacer()
            }
            .padding(10)
        }
        .frame(minWidth: 560, minHeight: 320)
    }
}
