//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import SwiftUI

// Shared token usage card: one row per period plus the all-time total, as in the cloud section.
struct TokenUsageCard: View {
    var title = String(localized: "Token Usage", table: "System")
    let stats: CloudTokenStatistics
    let intervals: [CloudUsageInterval]
    var showsCache = false
    let totals: (CloudUsageInterval) -> CloudTokenTotals
    let onReset: () -> Void

    private var columns: Int { showsCache ? 4 : 3 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button(String(localized: "Reset", table: "System")) { onReset() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .disabled(stats.total.isEmpty)
            }
            Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                    Color.clear.frame(height: 0)
                    header(String(localized: "Input", table: "System"))
                    header(String(localized: "Output", table: "System"))
                    if showsCache { header(String(localized: "From cache", table: "System")) }
                }
                ForEach(intervals, id: \.self) { interval in
                    GridRow {
                        rowTitle(interval.title)
                        cell(totals(interval).input)
                        cell(totals(interval).output)
                        if showsCache { cell(totals(interval).cached) }
                    }
                    Divider().gridCellColumns(columns)
                }
                GridRow {
                    rowTitle(String(localized: "All time", table: "System"))
                    cell(stats.total.input)
                    cell(stats.total.output)
                    if showsCache { cell(stats.total.cached) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .glassCard(radius: 22)
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.caption2).foregroundStyle(.secondary)
    }

    private func rowTitle(_ title: String) -> some View {
        Text(title).font(.callout).gridColumnAlignment(.leading)
    }

    private func cell(_ value: Int) -> some View {
        Text(verbatim: ChatMessageView.compact(value))
            .font(.callout.monospacedDigit())
            .help(value.formatted())
    }
}
