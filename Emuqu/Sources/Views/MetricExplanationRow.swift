// One metric's row on the metric explanations screen.

import SwiftUI
import UIKit

struct MetricExplanationRow: View {
    let metric: String
    let fullName: String
    let description: String
    let interpretation: String
    var action: String?

    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            metricHeaderButton

            metricDetail
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var metricDetail: some View {
        if isExpanded {
            VStack(alignment: .leading, spacing: 8) {
                Text(description)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)

                interpretationNote

                actionNote
            }
            .padding(.top, 4)
        }
    }

    @ViewBuilder
    private var actionNote: some View {
        if let action {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "arrow.forward.circle.fill")
                    .foregroundStyle(AppTheme.primaryGradient)
                    .font(.caption)
                Text(action)
                    .font(.caption)
                    .foregroundColor(AppTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(8)
            .background(AppTheme.primary.opacity(0.08))
            .cornerRadius(8)
        }
    }

    private var interpretationNote: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lightbulb.fill")
                .foregroundColor(.yellow)
                .font(.caption)
            Text(interpretation)
                .font(.caption)
                .foregroundColor(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .background(Color.yellow.opacity(0.1))
        .cornerRadius(8)
    }

    private var metricHeaderButton: some View {
        Button {
            withAnimation {
                isExpanded.toggle()
            }
        } label: {
            metricHeaderLabel
        }
    }

    private var metricHeaderLabel: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(metric)
                    .font(.headline)
                    .foregroundColor(.primary)
                Text(fullName)
                    .font(.caption)
                    .foregroundColor(AppTheme.textSecondary)
            }
            Spacer()
            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                .foregroundColor(AppTheme.textSecondary)
        }
    }
}
