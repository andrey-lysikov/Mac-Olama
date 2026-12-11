//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import SwiftUI

// Shared token usage card: one row per period plus the all-time total, as in the cloud section.
struct TokenUsageCard: View {
    var title = String(localized: "Token Usage", table: "System")
    let stats: CloudTokenStatistics
    let intervals: [CloudUsageInterval]
    var showsCache = true
    let totals: (CloudUsageInterval) -> CloudTokenTotals
    let onReset: () -> Void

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
            HStack(spacing: 12) {
                Color.clear.frame(width: 100, height: 0)
                header(String(localized: "Input", table: "System"))
                header(String(localized: "Output", table: "System"))
                if showsCache { header(String(localized: "From cache", table: "System")) }
            }
            ForEach(intervals, id: \.self) { interval in
                row(interval.title, totals: totals(interval))
                Divider()
            }
            row(String(localized: "All time", table: "System"), totals: stats.total)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .glassCard(radius: 22)
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.caption2).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func row(_ title: String, totals: CloudTokenTotals) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.callout)
                .frame(width: 100, alignment: .leading)
            cell(totals.input)
            cell(totals.output)
            if showsCache { cell(totals.cached) }
        }
    }

    private func cell(_ value: Int) -> some View {
        Text(verbatim: ChatMessageView.compact(value))
            .font(.callout.monospacedDigit())
            .help(value.formatted())
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}
