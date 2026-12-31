import CoreGraphics
import Foundation
import UIKit

/// The physiology pages of a workout report: the autonomic/HRV panel
/// (`+AutonomicHRV`), the cardiopulmonary panel (`+Cardiopulmonary`), the
/// effort and terrain page (`+EffortAndTerrain`) and the methodology
/// appendix (`+Methodology`). This file holds the page title and page-break
/// helpers they all use.
///
/// The layout primitives these share with the other pages are on the
/// renderer, in `WorkoutPDFRenderer+Layout.swift`.
///
/// Holds its owner strongly and is built on demand by the renderer — a
/// value with no state of its own, so nothing here can outlive what it
/// points at.
struct WorkoutPDFPhysiologyPages {
    let renderer: WorkoutPDFRenderer

    /// The report's data and page config, reached through the renderer.
    var report: WorkoutPDFReport { renderer.report }

}

// MARK: - Layout primitives

extension WorkoutPDFPhysiologyPages {
    /// Starts a new page — this one closed with its footer — when `needed`
    /// points would run into the footer at pageHeight − margin + 6.
    func ensureRoom(_ needed: CGFloat, y: inout CGFloat, ctx: UIGraphicsPDFRendererContext) {
        guard y + needed > report.config.pageSize.height - report.config.margin else { return }
        renderer.drawFooter()
        PDFReadingDirection.beginPage(ctx)
        y = report.config.margin
    }

    func drawPageTitle(_ text: String, at y: inout CGFloat) {
        renderer.drawText(text,
                 at: CGPoint(x: report.config.margin, y: y),
                 font: UIFont.systemFont(ofSize: 16, weight: .heavy),
                 color: report.config.textPrimary)
        y += 22
        let contentW = report.config.pageSize.width - 2 * report.config.margin
        renderer.drawDivider(at: y, width: contentW, strong: true)
        y += 10
    }
}
