// The effort and terrain page: the route map and its legend.

import CoreGraphics
import CoreLocation
import Foundation
import MapKit
import PDFKit
import UIKit

extension WorkoutPDFPhysiologyPages {
    func drawEffortAndTerrainPage(ctx: UIGraphicsPDFRendererContext, mapImage: WorkoutPDFRenderer.RouteMapImage) {
        PDFReadingDirection.beginPage(ctx)
        var y = report.config.margin
        let contentW = report.config.pageSize.width - 2 * report.config.margin
        drawPageTitle(String(localized: "EFFORT & TERRAIN", bundle: LanguageManager.appBundle), at: &y)
        drawRouteMap(mapImage, at: &y, contentW: contentW)
        drawRouteLegend(at: &y)
        renderer.drawFooter()
    }

    /// The map is drawn at the snapshot's own aspect ratio, so the polyline
    /// projected by the snapshot stays on its roads. Map and route keep
    /// their geography on a mirrored page.
    func drawRouteMap(_ map: WorkoutPDFRenderer.RouteMapImage, at y: inout CGFloat, contentW: CGFloat) {
        let bundle = LanguageManager.appBundle
        renderer.drawSectionHeading(String(localized: "ROUTE (coloured by α1 band)", bundle: bundle), at: &y)
        let size = map.image.size
        let height = size.width > 0 ? contentW * size.height / size.width : 320
        let mapRect = CGRect(x: report.config.margin, y: y, width: contentW, height: height)
        PDFReadingDirection.drawingLeftToRight(minX: mapRect.minX, width: mapRect.width) {
            map.image.draw(in: mapRect)
            report.config.divider.setStroke()
            UIBezierPath(rect: mapRect).stroke()
            renderer.drawColouredPolyline(map, in: mapRect)
        }
        y += height + 10
    }

    /// What the three polyline colours mean.
    func drawRouteLegend(at y: inout CGFloat) {
        let bundle = LanguageManager.appBundle
        let legendItems: [(UIColor, String)] = [
            (report.config.sage, String(localized: "Easy · below aerobic threshold (α1 ≥ 0.75)", bundle: bundle)),
            (.systemYellow, String(localized: "Threshold · between LT1 and LT2 (0.50–0.75)", bundle: bundle)),
            (.orange, String(localized: "Hard · above anaerobic threshold (< 0.50)", bundle: bundle)),
            // `alphaBandLookup`'s colour before the first α1 reading.
            (report.config.textTertiary, String(localized: "No α1 reading for this stretch", bundle: bundle))
        ]
        for item in legendItems {
            let box = CGRect(x: report.config.margin, y: y + 4, width: 14, height: 4)
            item.0.setFill()
            UIBezierPath(rect: box).fill()
            renderer.drawText(item.1,
                     at: CGPoint(x: report.config.margin + 20, y: y),
                     font: report.config.captionFont,
                     color: report.config.textSecondary)
            y += 14
        }
    }
}
