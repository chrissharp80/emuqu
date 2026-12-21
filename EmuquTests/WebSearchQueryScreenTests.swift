@testable import Emuqu
import XCTest

/// No value of the user's reaches Tavily: a web-search query carrying a
/// figure, an age band or a sex is refused before anything is sent
/// (`WebSearchQueryScreen`), whichever assistant wrote it, on every path a
/// model's `web_search` call takes.
@MainActor
final class WebSearchQueryScreenTests: XCTestCase {
    // MARK: - The screen

    /// Queries carrying a value of the user's: digits in several scripts,
    /// Han numerals, numbers spelled out in the shipped languages (a German
    /// compound, a Korean native numeral among them), and a sex.
    private let personalQueries: [(query: String, refusal: WebSearchQueryScreen.Refusal)] = [
        ("is 6h12m sleep with SpO2 93% bad", .figure),
        ("HRV 45 ms normal", .figure),
        ("VO2max 48.5 good for my age", .figure),
        ("zone 2 heart rate", .figure),
        ("нормальный пульс ٥٥", .figure),
        ("睡眠六小时正常吗", .figure),
        ("睡眠八時間は十分", .figure),
        ("is sleeping six hours enough", .figure),
        ("huit heures de sommeil", .figure),
        ("acht Stunden Schlaf", .figure),
        ("einundzwanzig Atemzüge pro Minute", .figure),
        ("dormir seis horas", .figure),
        ("sei ore di sonno", .figure),
        ("frequência cardíaca de sessenta", .figure),
        ("søvn to timer", .figure),
        ("kahdeksan tuntia unta", .figure),
        ("átta tíma svefn", .figure),
        ("восемь часов сна", .figure),
        ("수면 여덟 시간", .figure),
        ("معدل ضربات القلب ستون", .figure),
        ("normal HRV for women", .sex),
        ("female resting heart rate", .sex),
        ("女性 心拍変動", .sex)
    ]

    /// Numbers ICU's cardinal spell-outs do not write, one or more per
    /// shipped language: ordinals, decades of life, compounds written as one
    /// word, inflected cases, Arabic with a clitic and in the oblique case,
    /// Korean with a counter attached.
    private let ordinalAndInflectedNumbers: [String] = [
        "HRV in my forties", "fortyfive minute run", "fifth decade of life",
        "HRV in den Vierzigern", "die fünfte Trainingswoche",
        "fréquence cardiaque à la quarantaine", "la cinquième semaine d'entraînement",
        "corredor cuarentón y frecuencia cardiaca",
        "la quinta settimana di allenamento",
        "o quinto mês de treino",
        "slaap in de veertiger jaren", "de vijfde trainingsweek",
        "sömn under fyrtiotalet", "den femte träningsveckan",
        "søvn i fyrrerne", "den femte træningsuge",
        "søvn i førtiårene", "den femte treningsuken",
        "uni neljänkymmenen vuoden iässä", "viides harjoitusviikko",
        "svefn hjá fertugum hlaupurum", "fimmta æfingavikan",
        "пульс после сорока", "восстановление после пятидесяти лет", "пятая неделя тренировок",
        "معدل ضربات القلب في الخمسين", "النوم بعد الأربعين",
        "사십대 수면", "여덟시간 수면"
    ]

    /// Age bands, in English and in languages that inflect them or write
    /// them without spaces.
    private let ageBands: [String] = [
        "HRV for teenagers", "middle-aged runners", "HRV bei Jugendlichen", "VFC des personnes âgées",
        "sueño en personas mayores", "пульс у пожилых людей", "中年人的心率", "청소년 수면", "نوم المراهقين",
        "teinien unen tarve"
    ]

    /// Sexes and life stages only one sex goes through, inflected, with
    /// clitics, and as a single Han character.
    private let sexes: [String] = [
        "HRV in pregnancy", "girls sprint training", "menopause sleep", "ВСР у женщин", "معدل ضربات القلب لدى المرأة",
        "男 心率", "女の人の睡眠", "Schwangerschaft und Laufen", "mujeres embarazadas y ejercicio", "naisten unen pituus",
        "konur og svefn"
    ]

    /// General questions with no value of the user's: the names of the
    /// measures and straps the app works with, an English "to" (two in
    /// Danish and Norwegian), and the indefinite articles that also spell
    /// one.
    private let generalQueries = [
        "normal blood oxygen during sleep",
        "DFA alpha1 lactate threshold validation",
        "Polar H10 battery life",
        "VO2max training adaptations",
        "how to train for a marathon",
        "is it bad to run every day",
        "un buen sueño",
        "ein guter Schlaf",
        "en god søvn"
    ]

    /// Ordinary words that start like a number, an age or a sex word in
    /// another language or in their own: "venti" (twenty) in "ventilatory",
    /// "sette" (seven) beside "settimanale" (weekly), семь (seven) in семья
    /// (family), "acht" (eight) in "Achtsamkeit" (mindfulness), Finnish
    /// "raskas" (heavy) beside "raskaus" (pregnancy), Icelandic "konar"
    /// (kinds) beside "kona" (woman), Kona the Ironman race, French
    /// "musculation" beside "masculin", Arabic الحمل (the load) beside حامل
    /// (pregnant), and العصبي (the nervous) holding صبي (boy).
    private let ordinaryLookalikes = [
        "ventilatory threshold test", "how far can I run", "lactate threshold test", "Garmin vs Polar", "Kona Ironman heat training",
        "allenamento settimanale", "soglia ventilatoria", "семья и сон", "Achtsamkeit und Herzfrequenzvariabilität",
        "raskas harjoitus", "alls konar æfingar", "musculation et sommeil", "الحمل التدريبي",
        "الجهاز العصبي وتقلب نبض القلب", "회복 수면"
    ]

    /// Third-person pronouns that say the person's sex, one or more per
    /// shipped language that has them.
    private let pronouns: [String] = [
        "is her resting heart rate high", "how much sleep does she need", "his HRV dropped after the race",
        "should he run with a cold", "does HRV drop for him after alcohol", "¿cuánto debe dormir ella?",
        "¿por qué él duerme mal?", "quanto ela deve dormir por noite", "a frequência cardíaca dele é alta",
        "quanto deve dormire lei ogni notte", "perché lui dorme male", "elle dort mal après la course",
        "wie viel Schlaf braucht er", "hoeveel slaap heeft hij nodig", "hur mycket sömn behöver hon",
        "hvor meget søvn har hun brug for", "hvor mye søvn trenger hun", "hversu mikinn svefn þarf hún",
        "сколько ей нужно спать", "почему он плохо спит", "她的心率正常吗", "그녀의 수면 시간", "彼の心拍数は正常ですか",
        "how should a man train for a marathon"
    ]

    /// Counting words that are not spell-outs, and Roman numerals.
    private let countingWordsAndRomanNumerals: [String] = [
        "half a dozen sprints", "fourscore years of running", "et snes intervaller", "ett tjog intervaller",
        "tusina intervalleja", "tylft spretta", "دزينة من التمارين", "una decena de series", "uma dezena de séries",
        "una ventina di ripetute", "半ダースのスプリント",
        "type II diabetes and HRV", "marathon plan week XII", "zone IV training intervals", "HRV in the XL years"
    ]

    /// Ordinary queries holding a word that is a pronoun, "man" or a Roman
    /// numeral elsewhere: Danish and Norwegian "her" (here) and "er" (is),
    /// Spanish "he" (I have), Finnish "he" (they), "man" (one) in German,
    /// Swedish and Norwegian, "vi" (we; I saw) and "li" (I read), French
    /// impersonal "il", German "sie" (it, for HRV), Arabic هو and هي in
    /// "what is", Chinese 其他 (other) and 彼此 (each other), a single "V",
    /// and "score", the app's own word.
    private let ordinaryPronounLookalikes = [
        "hvordan sover jeg bedst her i Danmark", "hvordan sover man best her i Norge", "er det normalt at pulsen stiger",
        "he dormido mal esta semana", "he juoksevat aamulla", "wie schläft man besser", "hur sover man bäst",
        "hur sover vi bäst", "hvordan sover vi bedst", "eu li um estudo sobre o sono", "ontem vi um estudo sobre o sono",
        "lo vi ieri sera", "il fait chaud pour courir", "wie messe ich die HRV, wenn sie sinkt",
        "ما هو معدل ضربات القلب الطبيعي", "ما هي فوائد النوم", "其他运动对心率的影响", "彼此的睡眠习惯",
        "Polar Vantage V review", "what is a good recovery score", "sleep score and HRV", "mix of running and cycling",
        "civil twilight running"
    ]

    func testAQueryCarryingAFigureOrASexIsRefused() {
        for (query, expected) in personalQueries {
            XCTAssertThrowsError(try WebSearchQueryScreen.screened(query), query) { error in
                XCTAssertEqual(error as? WebSearchQueryScreen.Refusal, expected, query)
            }
        }
    }

    func testAGeneralQueryPasses() throws {
        for query in generalQueries + ordinaryLookalikes + ordinaryPronounLookalikes {
            XCTAssertEqual(try WebSearchQueryScreen.screened(query).text, query)
        }
    }

    func testOrdinalsDecadesAndInflectedNumbersAreFigures() {
        for query in ordinalAndInflectedNumbers {
            XCTAssertEqual(WebSearchQueryScreen.refusal(for: query), .figure, query)
        }
    }

    func testAnAgeBandIsRefused() {
        for query in ageBands {
            XCTAssertEqual(WebSearchQueryScreen.refusal(for: query), .age, query)
        }
    }

    func testASexOrASexSpecificLifeStageIsRefused() {
        for query in sexes {
            XCTAssertEqual(WebSearchQueryScreen.refusal(for: query), .sex, query)
        }
    }

    func testAPronounThatSaysASexIsRefused() {
        for query in pronouns {
            XCTAssertEqual(WebSearchQueryScreen.refusal(for: query), .sex, query)
        }
    }

    func testCountingWordsAndRomanNumeralsAreFigures() {
        for query in countingWordsAndRomanNumerals {
            XCTAssertEqual(WebSearchQueryScreen.refusal(for: query), .figure, query)
        }
    }

    /// Roman numerals are read from 2 to 89 in their standard form: no
    /// single letter, no C, D or M ("cm", "mm", "mix"), and not "vi" in a
    /// Swedish query, where it is "we".
    func testRomanNumeralsAreReadInTheirStandardFormOnly() {
        let english = SpelledNumberWords.languages(of: "how to train for a marathon")
        for numeral in ["ii", "iv", "ix", "xii", "xl", "xlix", "lxxxix"] {
            XCTAssertTrue(SpelledNumberWords.isRomanNumeral(numeral, in: english), numeral)
        }
        for word in ["i", "v", "x", "l", "iiii", "vx", "il", "cm", "mm", "mix", "xc", "civ"] {
            XCTAssertFalse(SpelledNumberWords.isRomanNumeral(word, in: english), word)
        }
        let swedish = SpelledNumberWords.languages(of: "hur sover vi bäst")
        XCTAssertFalse(SpelledNumberWords.isRomanNumeral("vi", in: swedish), "\(swedish)")
        XCTAssertTrue(SpelledNumberWords.isRomanNumeral("vi", in: english))
    }

    /// English is always a likely language, since the tool asks for English
    /// queries and the recognizer misreads short ones ("fortyfive minute
    /// run" as Danish at 0.84); and a query the recognizer is not sure of is
    /// read in every shipped language.
    func testAShortOrMisreadQueryIsReadInEnglishAndInEveryLanguage() {
        let misread = SpelledNumberWords.languages(of: "fortyfive minute run")
        XCTAssertTrue(misread.likely.contains(SpelledNumberWords.toolQueryLanguage), "\(misread)")
        XCTAssertEqual(Set(misread.read), Set(SpelledNumberWords.vocabularies.keys), "\(misread)")
        let confident = SpelledNumberWords.languages(of: "how to train for a marathon")
        XCTAssertEqual(confident.read, confident.likely)
        XCTAssertFalse(confident.read.contains("nb"), "\(confident)")
        XCTAssertFalse(SpelledNumberWords.languages(of: "hvordan sover vi bedst").written.contains("en"), "English was read as written")
    }

    /// The model is told to search again without the user's details and to
    /// tell the user they were kept out.
    func testTheRefusalNoteAsksTheModelToTellTheUser() {
        for refusal in [WebSearchQueryScreen.Refusal.figure, .age, .sex] {
            XCTAssertTrue(refusal.modelNote.contains("Search again with a general query"), refusal.logLabel)
            XCTAssertTrue(refusal.modelNote.contains("tell the user"), refusal.logLabel)
        }
    }

    /// Every language the app ships has number words read from its own
    /// spell-out rules, and none counts a word that spells one.
    func testEveryShippedLanguageHasNumberWords() {
        let shipped = Set(Bundle.main.localizations.filter { $0 != "Base" }.map { Locale.Components(identifier: $0).languageComponents.languageCode?.identifier ?? $0 })
        let read = Set(SpelledNumberWords.vocabularies.keys.map { Locale.Components(identifier: $0).languageComponents.languageCode?.identifier ?? $0 })
        XCTAssertEqual(read, shipped)
        for (language, words) in SpelledNumberWords.vocabularies {
            XCTAssertFalse(words.isEmpty, language)
        }
        XCTAssertTrue(SpelledNumberWords.vocabularies["en"]?.contains("hundred") == true)
        XCTAssertFalse(SpelledNumberWords.vocabularies["en"]?.contains("one") ?? true)
        XCTAssertFalse(SpelledNumberWords.vocabularies["es"]?.contains("y") ?? true, "a joining word counted as a number")
    }

    // MARK: - Every path a web_search call takes

    private let reply = Data(#"{"results":[{"title":"Sleep","url":"https://pubmed.ncbi.nlm.nih.gov/1","content":"Excerpt","score":0.9}]}"#.utf8)
    private let personalCall = #"{"query":"is 6h12m sleep with SpO2 93% bad"}"#
    private let generalCall = #"{"query":"normal blood oxygen during sleep"}"#

    private struct World {
        let viewModel: AssistantViewModel
        let dependencies: AppDependencies
        let tavily: StubHTTPTransport
        let consent: ProviderConsentTracker
        let settings: SettingsManager
        let keys: APIKeyStore
    }

    /// A chat with web search on, a Tavily key in a Keychain service of the
    /// test's own, consent kept in a defaults suite of its own, and Tavily
    /// replaced by a stub that records what it is sent.
    private func world() throws -> World {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("WebSearchQueryScreenTests-\(UUID().uuidString)", isDirectory: true)
        let suiteName = "WebSearchQueryScreenTests.\(UUID().uuidString)"
        let consent = ProviderConsentTracker(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
        let settings = SettingsManager(settingsURL: directory.appendingPathComponent("user_settings.json"))
        settings.settings.enableWebSearch = true
        let keys = APIKeyStore(keychainService: "WebSearchQueryScreenTests.\(UUID().uuidString)")
        XCTAssertTrue(keys.setServiceKey("test-key", for: .tavilyWebSearch))
        let tavily = StubHTTPTransport(body: reply)
        let dependencies = AppDependencies()
        dependencies.overrides.sessionArchive = SessionArchive(directory: directory)
        dependencies.overrides.settingsManager = settings
        dependencies.overrides.apiKeyStore = keys
        dependencies.overrides.providerConsentTracker = consent
        dependencies.overrides.webSearchService = WebSearchService(
            settingsManager: settings, apiKeyStore: keys,
            claudeMayReceive: { AIProviderServices(dependencies).maySend(to: .anthropic) }, transport: tavily.transport
        )
        let viewModel = AssistantViewModel(
            services: ChatServices(dependencies),
            store: ConversationStore(fileURL: directory.appendingPathComponent("conversation.json")),
            factsStore: UserFactsStore(fileURL: directory.appendingPathComponent("user_facts.json"))
        )
        dependencies.overrides.assistantViewModel = viewModel
        let scope = AppDependencies.install(dependencies)
        addTeardownBlock { @MainActor in
            scope.end()
            XCTAssertTrue(keys.removeServiceKey(for: .tavilyWebSearch))
            XCTAssertTrue(keys.removeKey(for: .anthropic))
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            _ = settings.flushPendingWritesSynchronously()
            attempt("WebSearchQueryScreenTests.cleanUp") { try FileManager.default.removeItem(at: directory) }
        }
        return World(viewModel: viewModel, dependencies: dependencies, tavily: tavily, consent: consent, settings: settings, keys: keys)
    }

    private func isRefusal(_ value: FactValue) -> Bool {
        guard case let .missing(reason, detail) = value else { return false }
        return reason == .invalidParameter && detail?.contains("web search refused") == true
    }

    // MARK: - Web search without a Tavily key

    /// A user who turned web search on and has no Tavily key and no Claude
    /// key keeps the setting but has no route: Flo reads web search as
    /// unavailable, and the tool's answer says a Tavily key or Claude is
    /// needed, not that the switch is off. Nothing is sent.
    func testWithTheSettingOnAndNoTavilyKeyFloIsToldAKeyIsNeeded() async throws {
        let world = try world()
        XCTAssertTrue(world.keys.removeServiceKey(for: .tavilyWebSearch))
        XCTAssertTrue(world.settings.settings.enableWebSearch)
        let registry = world.viewModel.factRegistry(for: .allData)
        guard case let .boolean(available) = registry.resolve("web.available") else {
            return XCTFail("web.available is not a Bool")
        }
        XCTAssertFalse(available)
        let answer = await registry.resolveTool(name: "web_search", argsJSON: generalCall)
        guard case let .missing(_, detail) = answer else { return XCTFail("a search ran without a Tavily key: \(answer)") }
        XCTAssertTrue(detail?.contains("Tavily API key, or Claude set up") == true, "\(answer)")
        XCTAssertFalse(detail?.contains("switched off") == true, "\(answer)")
        let sent = await world.tavily.requests.count
        XCTAssertEqual(sent, 0)
    }

    /// With no route, the missing key is what a search reports, whatever the
    /// setting; with a key and the setting off, the switch.
    func testAMissingTavilyKeyIsReportedBeforeTheSetting() async throws {
        let world = try world()
        let service = WebSearchService(settingsManager: world.settings, apiKeyStore: world.keys, claudeMayReceive: { false }, transport: world.tavily.transport)
        world.settings.settings.enableWebSearch = false
        XCTAssertTrue(world.keys.removeServiceKey(for: .tavilyWebSearch))
        let withoutKey = await searchError(service)
        guard case .noRoute? = withoutKey else { return XCTFail("expected noRoute, got \(String(describing: withoutKey))") }
        XCTAssertTrue(world.keys.setServiceKey("test-key", for: .tavilyWebSearch))
        let switchedOff = await searchError(service)
        guard case .notEnabled? = switchedOff else { return XCTFail("expected notEnabled, got \(String(describing: switchedOff))") }
    }

    // MARK: - Web search through the Claude key

    /// A Claude-shaped reply: one result, cited once.
    private let claudeReply = Data("""
    {"content": [
      {"type": "web_search_tool_result", "tool_use_id": "s", "content": [
        {"type": "web_search_result", "url": "https://pubmed.ncbi.nlm.nih.gov/1", "title": "Sleep", "encrypted_content": "Eq"}
      ]},
      {"type": "text", "text": "Normal is high.", "citations": [
        {"type": "web_search_result_location", "url": "https://pubmed.ncbi.nlm.nih.gov/1", "cited_text": "Excerpt"}
      ]}
    ]}
    """.utf8)

    /// The app's search for `world`, its Claude gate the app's own
    /// (`AIProviderServices.maySend(to:)`), sending to `stub`.
    private func claudeRoutedService(_ world: World, stub: StubHTTPTransport) -> WebSearchService {
        let dependencies = world.dependencies
        return WebSearchService(
            settingsManager: world.settings, apiKeyStore: world.keys,
            claudeMayReceive: { AIProviderServices(dependencies).maySend(to: .anthropic) }, transport: stub.transport
        )
    }

    /// With no Tavily key, a Claude key and Claude's notice accepted, a
    /// search goes to Anthropic with the general query, the personal one is
    /// refused before anything is sent, and Flo reads web search as
    /// available.
    func testWithoutATavilyKeyClaudeSearchesWithItsKeyAndConsent() async throws {
        let world = try world()
        enableProviders([.providerAnthropicEnabled])
        XCTAssertTrue(world.keys.removeServiceKey(for: .tavilyWebSearch))
        XCTAssertTrue(world.keys.setKey("test-claude-key", for: .anthropic))
        world.consent.acknowledge(.anthropic)
        let stub = StubHTTPTransport(body: claudeReply)
        let service = claudeRoutedService(world, stub: stub)
        XCTAssertEqual(service.currentRoute, .claude(apiKey: "test-claude-key"))
        do {
            _ = try await service.search(query: "is 6h12m sleep with SpO2 93% bad")
            XCTFail("a query holding the user's figures was not refused")
        } catch WebSearchService.SearchError.queryRefused {
            // Refused before anything was sent.
        }
        let afterPersonal = await stub.requests.count
        XCTAssertEqual(afterPersonal, 0, "a query holding the user's figures reached Anthropic")
        let results = try await service.search(query: "normal blood oxygen during sleep")
        XCTAssertEqual(results.map(\.url), ["https://pubmed.ncbi.nlm.nih.gov/1"])
        let sent = await stub.requests
        XCTAssertEqual(sent.map { $0.url?.absoluteString }, ["https://api.anthropic.com/v1/messages"])
        let body = try XCTUnwrap(sent.first?.httpBody.flatMap { String(bytes: $0, encoding: .utf8) })
        XCTAssertTrue(body.contains("normal blood oxygen during sleep"), body)
        world.settings.settings.enableWebSearch = true
        guard case let .boolean(available) = world.viewModel.factRegistry(for: .allData).resolve("web.available") else {
            return XCTFail("web.available is not a Bool")
        }
        XCTAssertTrue(available)
    }

    /// A Claude key without Claude's notice accepted, or with Claude
    /// switched off, is no route: the search reports the missing key and
    /// nothing is sent, and Flo reads web search as unavailable.
    func testAClaudeKeyWithoutConsentOrWithClaudeOffDoesNotSearch() async throws {
        let world = try world()
        enableProviders([.providerAnthropicEnabled])
        XCTAssertTrue(world.keys.removeServiceKey(for: .tavilyWebSearch))
        XCTAssertTrue(world.keys.setKey("test-claude-key", for: .anthropic))
        world.consent.revoke(.anthropic)
        let stub = StubHTTPTransport(body: claudeReply)
        let service = claudeRoutedService(world, stub: stub)
        guard case .noRoute? = await searchError(service) else { return XCTFail("searched without Claude consent") }
        world.consent.acknowledge(.anthropic)
        FeatureFlags.shared.set(false, for: .providerAnthropicEnabled)
        guard case .noRoute? = await searchError(service) else { return XCTFail("searched with Claude switched off") }
        let sent = await stub.requests.count
        XCTAssertEqual(sent, 0)
        guard case let .boolean(available) = world.viewModel.factRegistry(for: .allData).resolve("web.available") else {
            return XCTFail("web.available is not a Bool")
        }
        XCTAssertFalse(available)
    }

    /// With both keys saved and Claude allowed, Tavily searches and nothing
    /// goes to Anthropic.
    func testTavilyIsPreferredWhenBothKeysAreSaved() async throws {
        let world = try world()
        enableProviders([.providerAnthropicEnabled])
        XCTAssertTrue(world.keys.setKey("test-claude-key", for: .anthropic))
        world.consent.acknowledge(.anthropic)
        let service = WebSearchService(
            settingsManager: world.settings, apiKeyStore: world.keys,
            claudeMayReceive: { true }, transport: world.tavily.transport
        )
        XCTAssertEqual(service.currentRoute, .tavily(apiKey: "test-key"))
        _ = try await service.search(query: "normal blood oxygen during sleep")
        let sent = await world.tavily.requests
        XCTAssertEqual(sent.map { $0.url?.absoluteString }, ["https://api.tavily.com/search"])
    }

    /// The error a search for a general query ends in, or nil when it ran.
    private func searchError(_ service: WebSearchService) async -> WebSearchService.SearchError? {
        do {
            _ = try await service.search(query: "normal blood oxygen during sleep")
            return nil
        } catch {
            return error as? WebSearchService.SearchError
        }
    }

    /// The registry's own dispatch of the `web.search` action, for a
    /// provider given Apple Health data and one that is not.
    func testTheRegistryRefusesAPersonalQueryForEveryProvider() async throws {
        let world = try world()
        for sharing in [HealthDataSharing.allData, .withoutAppleHealth] {
            let refused = await world.viewModel.factRegistry(for: sharing).resolveTool(name: "web_search", argsJSON: personalCall)
            XCTAssertTrue(isRefusal(refused), "\(sharing): \(refused)")
        }
        let sentBefore = await world.tavily.requests.count
        XCTAssertEqual(sentBefore, 0, "a query holding the user's figures reached Tavily")
        let control = await world.viewModel.factRegistry(for: .withoutAppleHealth).resolveTool(name: "web_search", argsJSON: generalCall)
        XCTAssertFalse(control.isMissing, "the control search did not run: \(control)")
        let sent = await world.tavily.requests.count
        XCTAssertEqual(sent, 1)
    }

    /// The compact router every cloud round and Apple's dispatcher resolve
    /// through.
    func testTheCompactRouterRefusesAPersonalQuery() async throws {
        let world = try world()
        let router = CompactToolRouter(registry: world.viewModel.factRegistry(for: .allData))
        let refused = await router.resolveTool(name: "web_search", argsJSON: personalCall)
        XCTAssertTrue(isRefusal(refused), "\(refused)")
        let general = await router.resolveTool(name: "web_search", argsJSON: generalCall)
        XCTAssertFalse(general.isMissing, "a general query was refused: \(general)")
        let sent = await world.tavily.requests
        XCTAssertEqual(sent.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(sent.first?.httpBody)) as? [String: Any])
        XCTAssertEqual(body["query"] as? String, "normal blood oxygen during sleep")
    }

    /// The cloud tool loop, which runs every hosted round: a typed or spoken
    /// turn, a fallback and a web-search escalation from Apple. Claude,
    /// ChatGPT and DeepSeek each have the personal query refused and the
    /// general one sent.
    func testTheCloudToolLoopScreensEveryProvider() async throws {
        let world = try world()
        enableProviders([.providerAnthropicEnabled, .providerOpenAIEnabled, .providerDeepSeekEnabled])
        var expected = 0
        for provider in [ProviderID.anthropic, .openai, .deepseek] {
            world.consent.acknowledge(provider)
            try await runToolLoop(on: provider, calling: personalCall, in: world)
            let afterPersonal = await world.tavily.requests.count
            XCTAssertEqual(afterPersonal, expected, "\(provider.rawValue)'s query holding the user's figures reached Tavily")
            try await runToolLoop(on: provider, calling: generalCall, in: world)
            expected += 1
            let afterGeneral = await world.tavily.requests.count
            XCTAssertEqual(afterGeneral, expected, "\(provider.rawValue)'s general query did not go out")
        }
    }

    /// Apple's tool path never sends a query to Tavily: `web_search` either
    /// ends the Apple attempt so a cloud model answers, through the loop
    /// above, or gets the refusal note.
    func testApplesToolPathSendsNoQuery() async throws {
        let world = try world()
        let dispatcher = world.dependencies.providers.appleToolDispatcher
        defer { dispatcher.setRegistry(nil) }
        dispatcher.setRegistry(world.viewModel.factRegistry(for: .allData))
        dispatcher.armWebSearchEscalation(false)
        let note = try await dispatcher.dispatch(name: "web_search", argumentsJSON: generalCall)
        XCTAssertTrue(note.contains("web search isn't available on the on-device model"), note)
        dispatcher.setRegistry(world.viewModel.factRegistry(for: .allData))
        dispatcher.armWebSearchEscalation(true)
        do {
            _ = try await dispatcher.dispatch(name: "web_search", argumentsJSON: personalCall)
            XCTFail("an armed web_search did not end the Apple attempt")
        } catch is AppleWebSearchEscalation {
            // The turn moves to a cloud model, whose round the loop screens.
        }
        let sent = await world.tavily.requests.count
        XCTAssertEqual(sent, 0)
    }

    /// One tool round on `provider` calling `web_search` with `call`, then a
    /// closing reply, through the chat's own registries.
    private func runToolLoop(on provider: ProviderID, calling call: String, in world: World) async throws {
        let question = ChatTurn(role: .user, text: "Is my sleep bad?")
        let reply = ChatTurn(role: .assistant, text: "", providerID: provider)
        world.viewModel.turns = [question, reply]
        let scripted = ScriptedRoundsProvider(id: provider, rounds: [
            [.toolUse(id: "1", name: "web_search", inputJSON: call), .done],
            [.textDelta("Done."), .done]
        ], requests: RequestCounter())
        _ = try await world.viewModel.tools.runToolUseLoop(
            provider: scripted, model: AppleFoundationProvider.model, outbound: [question], systemPrompt: "",
            tools: [], factRegistries: TurnFactRegistries { world.viewModel.factRegistry(for: $0) }, turnID: reply.id
        )
    }

    /// Switches `flags` on for the test and back afterwards.
    private func enableProviders(_ flags: [FeatureFlags.Key]) {
        let featureFlags = FeatureFlags.shared
        for flag in flags {
            let wasOn = featureFlags.value(for: flag)
            featureFlags.set(true, for: flag)
            addTeardownBlock { featureFlags.set(wasOn, for: flag) }
        }
    }
}
