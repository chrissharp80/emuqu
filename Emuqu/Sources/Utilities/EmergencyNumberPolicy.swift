// Which emergency number the Get Me Back SOS button dials and how the app words it: the
// country's own number, the handset-wide fallback, and the confirmation and failure messages.

import CoreLocation
import SwiftUI
import UIKit

@MainActor
enum EmergencyNumberPolicy {
    /// A country's emergency number — the one that reaches rescue and
    /// an ambulance, since a lost hiker needs both. `911` is used only in the
    /// regions listed — hardcoding it would dial a dead number for the app's
    /// international users. `112` is the GSM-standard fallback and routes to
    /// local emergency services on cellular in most countries.
    ///
    /// Official sources for the numbers that differ from 112:
    /// - US and its territories 911: https://www.911.gov/
    /// - CA 911 (police, fire and ambulance):
    ///   https://rcmp.ca/en/bc/corporate-information/newcomers-guide/contact-police
    /// - MX 911 (the single number for medical, security and civil-protection
    ///   emergencies): https://www.gob.mx/911/articulos/numero-unico-de-emergencias-9-1-1
    /// - GB 999 (112 also works): https://www.nhs.uk/nhs-services/urgent-and-emergency-care-services/when-to-call-999/
    /// - IE 999 and 112 run in parallel: https://www.citizensinformation.ie/en/health/health-system/emergency-health-services-in-ireland/
    /// - HK 999 (police, fire and ambulance):
    ///   https://www.hkengage.gov.hk/en/essentials/basics/emergency-ambulance-services
    /// - NZ 111 (police, fire and ambulance):
    ///   https://www.govt.nz/browse/law-crime-and-justice/crimes-and-emergencies/111-emergency-service/
    /// - PH 911 (the unified national hotline for police, fire and medical
    ///   emergencies, run by the Emergency 911 National Office):
    ///   https://e911.gov.ph/emergency-hotline-numbers/ and
    ///   https://pia.gov.ph/news/one-number-for-all-emergencies-unified-911-to-launch-nationwide/
    /// - BR 193 (Corpo de Bombeiros: search for missing people, rescue in
    ///   hostile terrain, falls and other injuries; SAMU 192 takes illness such
    ///   as heart or breathing problems; 112 reaches the military police):
    ///   https://www.defesacivil.pr.gov.br/servicos/APMG/Emergencia/Acionar-Corpo-de-Bombeiros-193-0A30a4rk
    /// - JP 119 (fire and ambulance; police is 110), Fire and Disaster
    ///   Management Agency: https://www.fdma.go.jp/publication/portal/items/portal001_pamphiet_english.pdf
    /// - KR 119 (National Fire Agency: fire, rescue and EMS):
    ///   https://english.seoul.go.kr/seoul-citizens-call-119-every-12-8-seconds/
    /// - TW 119 (fire and ambulance; police is 110):
    ///   https://english.gov.taipei/News_Content.aspx?n=2991F84A4FAF842F&sms=CDDB6BFF96C676A7&s=58A14F503DDDA3D7
    /// - CN 120 (national medical emergency number):
    ///   https://en.nhc.gov.cn/2019-03/05/c_74520.htm
    /// - AU 000 (police, fire and ambulance; 112 reaches the same service):
    ///   https://www.infrastructure.gov.au/emergency-calls
    ///
    /// Poland is not listed: its 112 centres pass each call to the police,
    /// fire service or medical rescue (https://www.nik.gov.pl/aktualnosci/bezpieczenstwo-narodowe/telefon-alarmowy-112.html),
    /// so the default applies.
    static func emergencyNumber(region: String?) -> String {
        switch region {
        case "US", "CA", "MX", "AS", "GU", "PR", "VI", "PH": return "911"
        case "GB", "IE", "HK": return "999"
        case "AU": return "000"
        case "NZ": return "111"
        case "JP", "KR", "TW": return "119"
        case "CN": return "120"
        case "BR": return "193"
        default: return "112"
        }
    }

    /// Numbers every mobile phone treats as an emergency call wherever it is,
    /// with or without a SIM: 3GPP TS 22.101 §10.1.1 requires 112 and 911.
    static let handsetEmergencyNumbers: Set<String> = ["112", "911"]

    /// How far the user may have moved from the point last reverse-geocoded
    /// before its country no longer counts as where they are. A border can be
    /// close, and a national number such as Brazil's 193 does nothing in the
    /// next country.
    static let countryFixRadiusMeters: CLLocationDistance = 5_000

    /// The number the SOS button dials.
    ///
    /// Where the user is decides, not the phone's Region setting: a Region
    /// of Brazil would otherwise dial 193 on a hike in Portugal. With the
    /// current country known (`currentCountry`), its own number. Without it,
    /// the Region's number only when every phone routes it anywhere (911),
    /// and otherwise 112, which does too.
    static func emergencyNumber(
        currentCountry: String?, region: String? = Locale.current.region?.identifier
    ) -> String {
        if let currentCountry { return emergencyNumber(region: currentCountry) }
        let home = emergencyNumber(region: region)
        return handsetEmergencyNumbers.contains(home) ? home : "112"
    }

    /// The country of the last reverse geocode, while the user is still near
    /// the point it was made at. Nil without a fix or a geocode.
    static func countryCode(of context: RoadGeocodingService.RoadContext?, at location: CLLocation?) -> String? {
        guard let context, let location,
              context.isValid(at: location, maxDistanceMeters: countryFixRadiusMeters) else { return nil }
        return context.countryCode?.uppercased()
    }

    /// The number dialled, plus 112 when they differ: 112 reaches local
    /// emergency services from a mobile phone almost everywhere, so it is
    /// the number to try if the first does not connect.
    static func emergencyNumbersShown(dialling number: String) -> String {
        number == "112" ? number : "\(number) / 112"
    }

    /// The SOS confirmation's message: the number dialled and the side-button
    /// Emergency SOS fallback, with satellite SOS stated as conditional. On
    /// hardware that cannot call (`canPlaceCalls` false) it says to call from
    /// a phone instead: an iPad or Mac has no Emergency SOS gesture.
    static func sosConfirmMessage(dialling number: String, canPlaceCalls: Bool = deviceCanPlaceCalls) -> String {
        guard canPlaceCalls else { return callFromAPhoneMessage(dialling: number) }
        return String(format: String(
            localized: """
            This calls emergency services (%@) directly. If you can't place a call, press and hold the side button + a volume button on your iPhone to trigger Emergency SOS. \
            On iPhone 14 or later, Emergency SOS via satellite may work where there's no cellular or Wi-Fi coverage, \
            in supported countries and regions and with a clear view of the sky.
            """,
            bundle: LanguageManager.appBundle
        ), Self.emergencyNumbersShown(dialling: number))
    }

    /// Shown when the call could not be placed. On an iPhone it points to the
    /// side-button Emergency SOS; on hardware that cannot call, to a phone.
    static func dialFailedMessage(dialling number: String, canPlaceCalls: Bool = deviceCanPlaceCalls) -> String {
        guard canPlaceCalls else { return callFromAPhoneMessage(dialling: number) }
        return String(format: String(
            localized: """
            This device can't dial automatically. Dial %@ manually, or press and hold the side button + a volume button to trigger Emergency SOS. \
            On iPhone 14 or later, Emergency SOS via satellite may work where there's no cellular or Wi-Fi coverage, \
            in supported countries and regions and with a clear view of the sky.
            """,
            bundle: LanguageManager.appBundle
        ), Self.emergencyNumbersShown(dialling: number))
    }

    /// The emergency advice for an iPad or Mac, which has no phone and no
    /// Emergency SOS.
    static func callFromAPhoneMessage(dialling number: String) -> String {
        String(format: String(
            localized: "This device can't place phone calls. Call emergency services (%@) from a phone.",
            bundle: LanguageManager.appBundle
        ), Self.emergencyNumbersShown(dialling: number))
    }

    /// False on an iPad or a Mac. This iPhone app runs on iPad in
    /// compatibility mode, where `userInterfaceIdiom` still reports `.phone`,
    /// so the hardware `model` decides; `isiOSAppOnMac` covers a Mac.
    static var deviceCanPlaceCalls: Bool {
        !(ProcessInfo.processInfo.isiOSAppOnMac || UIDevice.current.model.hasPrefix("iPad"))
    }
}
