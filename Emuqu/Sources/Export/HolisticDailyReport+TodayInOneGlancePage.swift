// Page 1, "Today, in one glance": the header, the readiness hero, the
// morning and workout columns, the loop paragraph and tomorrow's action.

import CoreLocation
import Foundation
import PDFKit
import UIKit

extension HolisticDailyReport {
    func drawTodayInOneGlancePage(ctx: UIGraphicsPDFRendererContext) {
        PDFReadingDirection.beginPage(ctx)
        var y = config.margin
        let contentW = config.pageSize.width - 2 * config.margin
        let bundle = LanguageManager.appBundle
        y = drawGlanceHeader(y: y, contentW: contentW, bundle: bundle)
        y = drawGlanceHero(y: y, contentW: contentW, bundle: bundle)
        drawGlanceColumns(y: y, contentW: contentW, bundle: bundle)
    }

    /// Title strip and the date line under it.
    func drawGlanceHeader(y: CGFloat, contentW: CGFloat, bundle: Bundle) -> CGFloat {
        var y = y
        // Header strip
        drawText(String(localized: "EMUQU · DAILY REPORT", bundle: LanguageManager.appBundle),
                 at: CGPoint(x: config.margin, y: y),
                 font: UIFont.systemFont(ofSize: 9, weight: .semibold),
                 color: config.textTertiary)
        y += 14
        drawDivider(at: y, width: contentW, strong: true)
        y += 14

        drawText(Self.headerDate(workoutSession.startDate),
                 at: CGPoint(x: config.margin, y: y),
                 font: UIFont.systemFont(ofSize: 14, weight: .semibold),
                 color: config.textSecondary)
        drawLoadAsOf(y: y, contentW: contentW)
        y += 26
        return y
    }

    /// Right of the date: which era the training-load numbers in this PDF
    /// are from, so a reader comparing them with the dashboard knows they
    /// are its live values. Absent for a past day, whose load is the one
    /// frozen with its sessions.
    func drawLoadAsOf(y: CGFloat, contentW: CGFloat) {
        guard let asOf = loadAsOfDisplay() else { return }
        let font = UIFont.systemFont(ofSize: 9, weight: .regular)
        let width = ceil((asOf as NSString).size(withAttributes: [.font: font]).width)
        drawText(asOf, at: CGPoint(x: config.margin + contentW - width, y: y + 4), font: font, color: config.textTertiary)
    }

    /// The full date in the app's language, upper-cased for the header.
    static func headerDate(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = LanguageManager.appLocale
        df.dateStyle = .full
        df.timeStyle = .none
        return df.string(from: date).uppercased(with: LanguageManager.appLocale)
    }

    /// The loop verdict — the one line a reader takes away from the page.
    func drawGlanceHero(y: CGFloat, contentW: CGFloat, bundle: Bundle) -> CGFloat {
        let analysis = self.analysis()
        let heroColor = toneColor(analysis.verdictTone)
        // At least 96 pt, taller when a long or translated blurb needs it.
        let blurbHeight = wrappedTextHeight(
            analysis.verdict.blurb, width: contentW - 44, font: UIFont.systemFont(ofSize: 12, weight: .regular), lineHeight: 15
        )
        let heroRect = CGRect(x: config.margin, y: y, width: contentW, height: max(96, 48 + blurbHeight + 16))
        heroColor.withAlphaComponent(0.10).setFill()
        UIBezierPath(roundedRect: heroRect, cornerRadius: 12).fill()
        heroColor.setFill()
        UIBezierPath(rect: CGRect(x: heroRect.minX, y: heroRect.minY, width: 6, height: heroRect.height)).fill()
        drawGlanceHeroText(analysis.verdict, heroColor: heroColor, in: heroRect)
        return y + heroRect.height + 22
    }

    func drawGlanceHeroText(_ v: (label: String, blurb: String), heroColor: UIColor, in heroRect: CGRect) {
        drawText(v.label,
                 at: CGPoint(x: heroRect.minX + 22, y: heroRect.minY + 16),
                 font: UIFont.systemFont(ofSize: 22, weight: .heavy),
                 color: heroColor)
        _ = drawWrappedText(v.blurb,
                            at: CGPoint(x: heroRect.minX + 22, y: heroRect.minY + 48),
                            width: heroRect.width - 44,
                            font: UIFont.systemFont(ofSize: 12, weight: .regular),
                            color: config.textPrimary,
                            lineHeight: 15)
    }

    /// This Morning on the left, Today's Workout on the right, then the loop
    /// paragraph and tomorrow's line across the full width beneath them.
    func drawGlanceColumns(y: CGFloat, contentW: CGFloat, bundle: Bundle) {
        // Two columns: This Morning | Today's Workout
        let colGap: CGFloat = 18
        let colW = (contentW - colGap) / 2
        let rightX = config.margin + colW + colGap
        let leftY = drawGlanceMorningColumn(y: y, colW: colW, bundle: bundle)
        let rightY = drawGlanceWorkoutColumn(y: y, colW: colW, rightX: rightX, bundle: bundle)
        var y = max(leftY, rightY)
        y = drawGlanceLoopParagraph(y: y, contentW: contentW, bundle: bundle)
        drawGlanceTomorrow(y: y, contentW: contentW, bundle: bundle)
    }

    func drawGlanceMorningColumn(y: CGFloat, colW: CGFloat, bundle: Bundle) -> CGFloat {
        var leftY = y
        // Left column header
        drawText(String(localized: "THIS MORNING", bundle: LanguageManager.appBundle),
                 at: CGPoint(x: config.margin, y: leftY),
                 font: UIFont.systemFont(ofSize: 11, weight: .bold),
                 color: config.primary)
        leftY += 18
        drawDivider(at: leftY - 4, width: colW, strong: false)
        leftY += 4
        return drawGlanceRecoveryRows(leftY: leftY, colW: colW, bundle: bundle)
    }

    func drawGlanceRecoveryRows(leftY: CGFloat, colW _: CGFloat, bundle _: Bundle) -> CGFloat {
        drawGlanceStatRows(morningRecoveryRows(), x: config.margin, y: leftY)
    }

    /// One stat block per row: small label, big value, optional coloured
    /// sub-line. Both glance columns draw the same shape at different x — the
    /// two copies had already been kept in step by hand.
    func drawGlanceStatRows(_ rows: [GlanceRow], x: CGFloat, y: CGFloat) -> CGFloat {
        var y = y
        for row in rows {
            drawText(row.label,
                     at: CGPoint(x: x, y: y),
                     font: UIFont.systemFont(ofSize: 9, weight: .regular),
                     color: config.textTertiary)
            y += 11
            drawText(row.value,
                     at: CGPoint(x: x, y: y),
                     font: UIFont.systemFont(ofSize: 18, weight: .semibold),
                     color: config.textPrimary)
            y += drawGlanceStatSubline(row, x: x, y: y)
            y += 6
        }
        return y
    }

    /// Height consumed by the row's value line plus its sub-line, if any.
    func drawGlanceStatSubline(_ row: GlanceRow, x: CGFloat, y: CGFloat) -> CGFloat {
        guard let sub = row.sub else { return 22 }
        drawText(sub,
                 at: CGPoint(x: x + 4, y: y + 22),
                 font: UIFont.systemFont(ofSize: 9, weight: .regular),
                 color: row.subColour ?? config.textSecondary)
        return 22 + 12
    }

    func drawGlanceWorkoutColumn(y: CGFloat, colW: CGFloat, rightX: CGFloat, bundle: Bundle) -> CGFloat {
        var rightY = y
        // Right column header
        drawText(String(localized: "TODAY'S WORKOUT", bundle: LanguageManager.appBundle),
                 at: CGPoint(x: rightX, y: rightY),
                 font: UIFont.systemFont(ofSize: 11, weight: .bold),
                 color: config.primary)
        rightY += 18
        return drawGlanceWorkoutRows(rightY: rightY, colW: colW, rightX: rightX, bundle: bundle)
    }

    func drawGlanceWorkoutRows(rightY: CGFloat, colW: CGFloat, rightX: CGFloat, bundle _: Bundle) -> CGFloat {
        var rightY = rightY
        drawDivider(at: rightY - 4, x: rightX, width: colW, strong: false)
        rightY += 4
        return drawGlanceStatRows(workoutOutputRows(), x: rightX, y: rightY)
    }

    /// The cause-and-effect sentence tying the morning reading to the session.
    func drawGlanceLoopParagraph(y: CGFloat, contentW: CGFloat, bundle: Bundle) -> CGFloat {
        var y = y
        // The Loop — the cause-and-effect paragraph
        drawText(String(localized: "THE LOOP", bundle: LanguageManager.appBundle),
                 at: CGPoint(x: config.margin, y: y),
                 font: UIFont.systemFont(ofSize: 11, weight: .bold),
                 color: config.primary)
        y += 18
        let loopProse = loopParagraph()
        y = drawWrappedText(loopProse,
                            at: CGPoint(x: config.margin, y: y),
                            width: contentW,
                            font: UIFont.systemFont(ofSize: 12, weight: .regular),
                            color: config.textPrimary,
                            lineHeight: 16)
        y += 18
        return y
    }

    func drawGlanceTomorrow(y: CGFloat, contentW: CGFloat, bundle: Bundle) {
        drawText(String(localized: "TOMORROW", bundle: bundle),
                 at: CGPoint(x: config.margin, y: y),
                 font: UIFont.systemFont(ofSize: 11, weight: .bold),
                 color: config.primary)
        drawTomorrowAction(y: y + 18, contentW: contentW)
        drawFooter(pageNumber: 1)
    }

    /// The arrow plus the single specific thing to do tomorrow.
    func drawTomorrowAction(y: CGFloat, contentW: CGFloat) {
        let tom = tomorrowAction()
        drawText(PDFReadingDirection.bullet,
                 at: CGPoint(x: config.margin, y: y),
                 font: UIFont.systemFont(ofSize: 12, weight: .bold),
                 color: config.sage)
        _ = drawWrappedText(tom,
                            at: CGPoint(x: config.margin + 16, y: y),
                            width: contentW - 16,
                            font: UIFont.systemFont(ofSize: 12, weight: .regular),
                            color: config.textPrimary,
                            lineHeight: 16)
    }

    /// The dashboard pill's colour for this score: the `ScoreVerdict` ladder
    /// (90/75/60/45 on the rounded 0–100 score) and its palette.
    func readinessBandColour(_ value: Double) -> UIColor {
        UIColor(ScoreVerdict(score: value * 10).color)
    }
}
