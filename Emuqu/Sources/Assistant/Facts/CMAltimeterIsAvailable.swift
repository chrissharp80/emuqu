// Whether the device has a barometric altimeter, for the app.* namespace.

import CoreLocation
import CoreMotion
import Foundation
import os

// MARK: - CMAltimeter availability check
//
// Stand-alone helper so the app.* namespace can answer without
// importing CoreMotion into its own file.
func CMAltimeterIsAvailable() -> Bool {
    CMAltimeter.isRelativeAltitudeAvailable()
}
