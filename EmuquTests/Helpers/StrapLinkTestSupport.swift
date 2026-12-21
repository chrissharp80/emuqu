@testable import Emuqu
import Foundation
import PolarBleSdk

/// Puts a `PolarManager` in the link state the SDK's callbacks leave, for a
/// test that exercises what follows a connect or a drop without a strap.
extension PolarManager {
    /// Connected to `id` (of `type`), or disconnected when `id` is nil.
    func connectForTest(id: String?, type: PolarDeviceType? = nil) {
        linkState.connectedDeviceId = id
        linkState.connectedDeviceType = type
        linkState.connectionState = id == nil ? .disconnected : .connected
    }
}
