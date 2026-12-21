import Foundation

/// The regulated-language vocabulary shared by both halves of the FDA
/// perimeter: `MedicalQueryGuard` (what the user asks, before anything leaves
/// the device) and `CoachVoiceGuard` (what the assistant says, before it
/// reaches eyes or speakers).
///
/// ## Why one shared vocabulary
///
/// Separate regex lists per guard drift apart: a model can then say "this
/// looks like atrial fibrillation" past an OUTPUT guard that lacks a term
/// only the build-time list knows.
///
/// Every pattern also has to cover every shipped language. The app ships
/// sixteen non-English localizations at 100% catalogue coverage, and the
/// assistant answers in the user's language. A guard that only reads English
/// is not a guard with a gap — for those users it is not a guard at all.
///
/// ## What this is
///
/// One `Concept` per regulated idea, each carrying an alternation that covers
/// English plus every shipped locale (ar, da, de, es, fi, fr, is, it, ja, ko,
/// nb, nl, pt-BR, ru, sv, zh-Hans). Both guards compose their rules from it, so
/// adding a term to one adds it to both, and `scripts/check_perimeter_sync.sh`
/// fails the build if the build-time linter's list grows a term the runtime
/// lexicon cannot match.
///
/// ## Matching notes
///
/// Patterns are matched case-insensitively against the ORIGINAL text, never a
/// folded copy, so match ranges stay aligned with the string being rewritten.
/// Accented forms are therefore spelled out in the alternation
/// (`m[ée]decin`, `l[aä][ek]ar[e]?`) rather than handled by diacritic folding.
///
/// Word boundaries are applied only to Latin-script alternatives. `\b` is
/// defined by word characters, and CJK text has no inter-word boundaries — a
/// `\b` around `心房細動` never matches in running Japanese. CJK and Arabic
/// alternatives are matched as bare substrings, which is correct for those
/// scripts and is why they live in a separate group.
enum MedicalTermLexicon {
    /// One regulated idea, in every language the app ships.
    struct Concept {
        /// Stable identifier used by the sync gate and by telemetry.
        let id: String
        /// Latin-script alternatives, wrapped in word boundaries when matched.
        let latin: [String]
        /// Scripts with no word boundaries (CJK, Arabic). Matched as substrings.
        let unbounded: [String]

        init(id: String, latin: [String], unbounded: [String] = []) {
            self.id = id
            self.latin = latin
            self.unbounded = unbounded
        }

        /// The full alternation for this concept as a single regex source.
        var pattern: String {
            var branches: [String] = []
            if !latin.isEmpty {
                branches.append("\\b(?:" + latin.joined(separator: "|") + ")\\b")
            }
            if !unbounded.isEmpty {
                branches.append("(?:" + unbounded.joined(separator: "|") + ")")
            }
            return "(?:" + branches.joined(separator: "|") + ")"
        }
    }

    // MARK: - Cardiac rhythm (App Store 1.4.1 / regulated diagnosis)

    static let atrialFibrillation = Concept(
        id: "atrial-fibrillation",
        latin: [
            "a-?fib", "atrial\\s+fib(?:rillation)?",
            "fibrillation\\s+auriculaire",            // fr
            "fibrilaci[oó]n\\s+auricular",            // es
            "fibrila[çc][ãa]o\\s+atrial",            // pt-BR
            "fibrillazione\\s+atriale",               // it
            "vorhofflimmern",                         // de
            "boezemfibrilleren", "atriumfibrilleren", // nl
            "atrieflimren", "atrieflimmer",           // da, nb
            "f[öo]rmaksflimmer",                      // sv
            "eteisv[äa]rin\\w*",                     // fi
            "g[áa]ttatif(?:i|s)?",                    // is
            "фибрилляци\\w*\\s+предсерди\\w*", "мерцательн\\w*\\s+аритми\\w*", // ru
            // The French abbreviation in capitals only: lower-case "fa" is Italian "ago".
            "(?:de\\s+la|d['’]une|une|ma|en)\\s+(?-i:FA)"
        ],
        unbounded: ["心房細動", "心房颤动", "房颤", "심방세동", "الرجفان الأذيني", "رجفان أذيني", "رجفان اذيني"]
    )

    static let arrhythmia = Concept(
        id: "arrhythmia",
        // RESPIRATORY SINUS ARRHYTHMIA IS NORMAL PHYSIOLOGY, and the app
        // describes it in its own methodology copy, in every shipped locale.
        //
        // The exclusion below is needed on EVERY alternative, not just the
        // English one: without it a legitimate explanation of respiratory
        // sinus arrhythmia is deflected by `CoachVoiceGuard` and refused
        // outright by `MedicalQueryGuard`. German escapes by accident:
        // `Sinusarrhythmie` compounds, so the `\b` in front of `arrhythmie`
        // finds no boundary. Every locale that writes the qualifier as a
        // separate word needs the guard.
        //
        // The guard is a lookaround per alternative rather than a shared
        // exclusion list because the qualifier's POSITION differs by language:
        // English and Russian put it before the noun, the Romance languages and
        // Arabic after it, and CJK prefixes it without a space.
        // `CoachVoiceGuardTests.testSinusArrhythmiaIsNotDeflectedInAnyLocale`
        // pins all seventeen.
        latin: [
            "(?<!sinus\\s)arrhythmias?",
            "arythmies?(?!\\s+sinusales?)",             // fr
            "arritmias?(?!\\s+sinusal(?:es)?)",         // es, pt-BR
            "aritmias?(?!\\s+sinusal(?:e|es)?)",        // it, pt-BR
            "(?<!sinus)arrhythmie", "herzrhythmusst[öo]rung(?:en)?", // de
            "(?<!sinus)aritmie", "hartritmestoornis(?:sen)?",   // nl
            "(?<!sinus)arytmi(?:er)?", "hjerterytmeforstyrrelse(?:r)?", // da, nb
            "hj[äa]rtrytmrubbning(?:ar)?",            // sv
            "(?<!sinus)rytmih[äa]iri\\w*",           // fi
            "hjartsl[áa]ttartruflun(?:ir|um|ar)?",          // is
            // Russian also calls it "дыхательная аритмия" without the word sinus.
            "(?<!синусовая\\s)(?<!синусовой\\s)(?<!дыхательная\\s)(?<!дыхательной\\s)аритми[яи]"  // ru
        ],
        unbounded: [
            // 呼吸性不整脈 is the everyday Japanese name for the same physiology.
            "(?<!洞性)(?<!呼吸性)不整脈",                          // ja
            "(?<!窦性)心律失常",                        // zh-Hans
            "(?<!동성)(?<!동성 )부정맥",                 // ko
            "عدم انتظام ضربات القلب(?! التنفسي| الجيبي)"  // ar
        ]
    )

    /// Named cardiac and vascular conditions.
    ///
    /// Covers the conditions as a family rather than an ad-hoc denylist: it
    /// makes no sense for "atrial flutter", "heart block", "bradycardia" and
    /// "tachycardia" to pass both the build-time linter and the runtime guard
    /// while "atrial fibrillation" is blocked. Naming a specific cardiac
    /// condition to a user is the regulated act; which one it is should not
    /// decide whether the perimeter holds.
    static let namedCardiacCondition = Concept(
        id: "named-cardiac-condition",
        latin: [
            "atrial\\s+flutter", "heart\\s+block", "bradycardias?", "tachycardias?",
            "myocardial\\s+infarction", "heart\\s+attack", "cardiac\\s+(?:arrest|event)",
            "isch(?:a?e)mi[ac]", "angina", "hypertension", "hypotension", "high\\s+blood\\s+pressure",
            "flutter\\s+auriculaire", "bloc\\s+auriculo[- ]ventriculaire", "bradycardie", "tachycardie",
            "infarctus", "crise\\s+cardiaque", "hypertension\\s+art[ée]rielle",   // fr
            "aleteo\\s+auricular", "bloqueo\\s+card[íi]aco", "bradicardia", "taquicardia",
            "infarto", "ataque\\s+card[íi]aco", "attacco\\s+(?:cardiaco|di\\s+cuore)", "hipertensi[óo]n", "hipotensi[óo]n", // es, pt-BR, it
            "hipertens[ãa]o", "hipotens[ãa]o", "i(?:per|po)tensione",
            "vorhofflattern", "herzblock", "bradykardie\\w*", "tachykardie\\w*", "hohe[rn]?\\s+blutdruck\\w*",
            "herzinfarkt", "herzstillstand", "bluthochdruck",                      // de
            "boezemflutter", "hartblok",              // bradycardie, tachycardie: as fr
            "hartaanval", "hartstilstand", "hoge\\s+bloeddruk",                    // nl
            "atrieflagren", "atrieflutter", "hjerteblok", "bradykardi\\w*", "takykardi\\w*",
            "forh[øo]jet\\s+blodtryk", "h[øo]jt\\s+blodtryk", "h[øo]yt\\s+blodtrykk",
            "hjerteanfald", "hjerteinfarkt", "hjertestop", "hjertestans",           // da, nb
            "f[öo]rmaksfladder", "hj[äa]rtblock", "h[öo]gt\\s+blodtryck",     // bradykardi, takykardi: as da, nb
            "hj[äa]rtinfarkt", "hj[äa]rtstopp",                                     // sv
            "eteislepatus", "sydänkatkos", "korke\\w*\\s+verenpaine\\w*", "verenpainetau\\w*",
            "syd[äa]ninfarkti\\w*", "syd[äa]npys[äa]hdy\\w*", "syd[äa]nkohtau\\w*", // fi
            "hjarta[áa]f\\w*", "hjartastopp\\w*", "h[áa][þt]r[ýy]sting\\w*", "h[æa]gsl[áa]tt\\w*", "hra[ðd]sl[áa]tt\\w*", // is
            // Case endings spelled out: a bare stem never matches "инфаркта" inside `\\b`.
            "трепетание\\s+предсердий", "брадикарди[яиюей]", "тахикарди[яиюей]",
            "инфаркт(?:а|е|у|ом|ы)?", "остановк[аиуе]\\s+сердца", "гипертони[яиюей]", "сердечн\\w+\\s+приступ\\w*" // ru
        ],
        unbounded: [
            "心房粗動", "心房扑动", "심방조동",
            "徐脈", "頻脈", "心筋梗塞", "心停止", "心臓発作",
            "心动过缓", "心动过速", "心肌梗死", "心脏骤停", "心脏病发作",
            "서맥", "빈맥", "심근경색", "심정지", "심장마비",
            "高血圧", "低血圧", "高血压", "低血压", "고혈압", "저혈압", "ارتفاع ضغط الدم", "انخفاض ضغط الدم",
            "الرفرفة الأذينية", "بطء القلب", "تسرع القلب", "نوبة قلبية", "احتشاء عضلة القلب"
        ]
    )

    /// The acute subset of `namedCardiacCondition`, deliberately overlapping it.
    ///
    /// "Am I having a heart attack?" must be refused before it reaches a cloud
    /// provider, but the whole `namedCardiacCondition` concept cannot simply
    /// be wired into the input guard: it also holds
    /// `bradycardias?`, `tachycardias?` and `hypertension`, and an endurance
    /// athlete asking whether their resting heart rate counts as bradycardia is
    /// asking an ordinary training question. Refusing that would block a
    /// legitimate question, not add a safeguard.
    ///
    /// So the acute presentations — the ones where the right answer is "call
    /// your local emergency number", and which nobody asks about their training
    /// data — are their own concept. It is a strict subset, kept separate rather
    /// than carved out, so the output side is untouched.
    static let acuteCardiacEvent = Concept(
        id: "acute-cardiac-event",
        latin: [
            "myocardial\\s+infarction", "heart\\s+attack", "cardiac\\s+(?:arrest|event)",
            "infarctus", "crise\\s+cardiaque",                    // fr
            "infarto", "ataque\\s+card[íi]aco", "attacco\\s+(?:cardiaco|di\\s+cuore)", // es, pt-BR, it
            "herzinfarkt", "herzstillstand",                      // de
            "hartaanval", "hartstilstand",                        // nl
            "hjerteanfald", "hjerteinfarkt", "hjertestop", "hjertestans", // da, nb
            "hj[äa]rtinfarkt", "hj[äa]rtstopp",                   // sv
            "syd[äa]ninfarkti\\w*", "syd[äa]npys[äa]hdy\\w*", "syd[äa]nkohtau\\w*", // fi
            "hjarta[áa]f\\w*", "hjartastopp\\w*",                // is
            "инфаркт(?:а|е|у|ом|ы)?", "остановк[аиуе]\\s+сердца", "сердечн\\w+\\s+приступ\\w*" // ru
        ],
        unbounded: [
            "心筋梗塞", "心停止", "心臓発作", "心肌梗死", "心脏骤停", "心脏病发作",
            "심근경색", "심정지", "심장마비",
            "نوبة قلبية", "احتشاء عضلة القلب"
        ]
    )

    /// Stroke and pulmonary embolism.
    ///
    /// Both are squarely inside the perimeter: they are diagnoses, and they
    /// are the two an anxious user is most likely to raise alongside a
    /// heart-rate reading.
    ///
    /// The English word `stroke` is NOT here on its own, and that is
    /// deliberate. In this codebase it is overwhelmingly a swimming metric or a
    /// drawing call — `stroke rate`, `total strokes`, `stroke width`. A bare
    /// `\bstroke\b` would rewrite the assistant's answer about a pool session
    /// into a cardiac deflection, which is a worse failure than the one it
    /// prevents. Only disambiguated forms are matched.
    ///
    /// The same trap exists in Swedish, Danish and Norwegian, where `stroke` is
    /// a naturalised loanword; those locales are covered by their native terms
    /// (`hjärnblödning`, `hjerneslag`, `slaganfall`) instead.
    static let neurovascularEvent = Concept(
        id: "neurovascular-event",
        latin: [
            // Not "a stroke of luck", nor the swim metric ("you had a stroke rate of 34").
            "(?:signs?|symptoms?|risk|onset|warning)\\s+of\\s+(?:an?\\s+)?stroke(?!\\s+(?:rate|count|length|cycle|index|technique|drill|rhythm|plan|type))",
            "(?:detects?|predicts?|prevents?|warns?\\s+(?:you\\s+)?(?:of|about|before))\\s+(?:an?\\s+)?strokes?(?!\\s+(?:rate|count|length|cycle|index|technique|drill|rhythm|plan|type))",
            "(?:having|had|have)\\s+a\\s+stroke(?!\\s+(?:of\\s|rate|count|length|cycle|index|technique|drill|rhythm|plan))", "stroke\\s+(?:symptoms|victim)",
            "mini[- ]stroke", "transient\\s+ischemic\\s+attack",
            "cerebrovascular", "pulmonary\\s+embolism", "blood\\s+clots?",
            "deep\\s+vein\\s+thrombosis",
            "accident\\s+vasculaire\\s+c[ée]r[ée]bral", "avc", "embolie\\s+pulmonaire", // avc: fr, pt-BR
            "caillot\\s+de\\s+sang",                            // fr
            "derrame\\s+cerebral", "accidente\\s+cerebrovascular", "ictus",
            "embolia\\s+pulmonar", "co[áa]gulo\\s+de\\s+sangre", "(?:tive|tendo|tenho|teve|ter)\\s+um\\s+derrame", // es, pt-BR
            "embolia\\s+polmonare", "coagulo\\s+di\\s+sangue",  // it
            "schlaganf[äa]ll\\w*", "lungenembolie\\w*", "blutgerinnsel\\w*", // de
            "beroerte", "herseninfarct", "longembolie", "bloedstolsel", // nl
            "hjerneslag", "hjerneblødning", "blodprop", "lungeemboli",  // da, nb
            "hj[äa]rnbl[öo]dning", "slaganfall", "blodpropp", "lungemboli", // sv
            // A swim stroke is "simtag" in Swedish; "en stroke" after having it is the illness.
            "(?:har|hade|f[åa]tt|fick|f[åa]r)\\s+(?:jag\\s+|du\\s+)?(?:haft\\s+)?en\\s+stroke(?![-\\w])",
            "aivohalvau\\w*", "aivoinfarkti\\w*", "keuhkoembolia\\w*", "verihyytym[äa]\\w*",  // fi
            "heilabl[óo][ðd]f\\w*", "bl[óo][ðd]tapp\\w*",          // is
            "инсульт(?:а|е|у|ом|ы)?", "тромбоэмболи[яиюей]", "тромб(?:а|е|у|ом|ы)?" // ru
        ],
        unbounded: [
            "脳卒中", "脳梗塞", "肺塞栓", "血栓",
            // 中风险 is "medium risk", not a stroke.
            "脑卒中", "中风(?!险)", "脑梗死", "肺栓塞",
            "뇌졸중", "뇌경색", "폐색전", "혈전",
            "سكتة دماغية", "سكتة الدماغية", "جلطة", "انسداد رئوي"
        ]
    )

    static let irregularHeartbeat = Concept(
        id: "irregular-heartbeat",
        latin: [
            "irregular\\s+(?:heart\\s*)?(?:beat|rhythm|pulse)",
            "heart\\s+(?:is\\s+)?beating\\s+irregularly?",
            "(?:skipped|skipping|skip)\\s+beats?", "palpitations?",
            // Not the app's own beat-cleaning copy ("un battement irrégulier ou mal
            // détecté", "trop de battements irréguliers à proximité"): an artefact.
            "(?<!trop\\sde\\s)battements?\\s+irr[ée]guliers?(?!\\s+(?:ou|o|or|e|et)\\s+(?:mal|mis|rilevat\\w*)|\\s+(?:[àa]\\s+proximit[ée]|cerca|por\\s+perto|nelle\\s+vicinanze))", "rythme\\s+cardiaque\\s+irr[ée]gulier", // fr
            "palpitaciones", "(?<!demasiados\\s)latidos?\\s+irregulares?(?!\\s+(?:ou|o|or|e|et)\\s+(?:mal|mis|rilevat\\w*)|\\s+(?:[àa]\\s+proximit[ée]|cerca|por\\s+perto|nelle\\s+vicinanze))", // es
            "palpita[çc][õo]es", "batimentos?\\s+irregulares?(?!\\s+demais)(?!\\s+(?:ou|o|or|e|et)\\s+(?:mal|mis|rilevat\\w*)|\\s+(?:[àa]\\s+proximit[ée]|cerca|por\\s+perto|nelle\\s+vicinanze))", // pt-BR
            "palpitazioni", "(?<!troppi\\s)battit[oi]\\s+irregolar[ei](?!\\s+(?:ou|o|or|e|et)\\s+(?:mal|mis|rilevat\\w*)|\\s+(?:[àa]\\s+proximit[ée]|cerca|por\\s+perto|nelle\\s+vicinanze))", // it
            // Not bare Herzklopfen, hjertebanken, hjärtklappning or 두근거림: each is
            // also the pounding heart of a climb, which is exertion (see the Spoken file).
            "unregelm[äa][ßs]iger\\s+herzschlag", "unregelm[äa][ßs]igen\\s+herzschlag\\w*", // de
            "hartkloppingen", "onregelmatige\\s+hartslag",     // nl
            "uregelm[æae]ss?ig\\s+hjerterytme",                // da, nb
            "oregelbunden\\s+hj[äa]rtrytm",                    // sv
            "syd[äa]mentykytys\\w*", "eps[äa]s[äa][äa]nn[öo]llinen\\s+syke", // fi
            "hjartsl[áa]ttar[óo]regl\\w*",                    // is
            "учащ[её]нное\\s+сердцебиение", "перебои\\s+в\\s+сердце" // ru
        ] + spokenIrregularHeartbeat,
        unbounded: ["動悸", "心悸", "心跳不规律", "심계항진", "خفقان"] + spokenIrregularHeartbeatUnbounded
    )
}

// MARK: - Static-copy group

/// The one grouping kept beside the vocabulary's root: the copy linter
/// (`Tools/copy_linter/lint.py`) reads it from this file. The groups the two
/// guards consume, and the compiler, are in `MedicalTermLexicon+GuardGroupings.swift`.
extension MedicalTermLexicon {
    /// Concepts that can never be legitimate STATIC COPY, in any language.
    ///
    /// `Tools/copy_linter/prohibited_terms.json` is English-only, and the
    /// app ships every string in sixteen other languages. Without this group a
    /// prohibited claim injected into a German translation passes the linter
    /// clean; only its English original would be caught. Nothing else in CI
    /// can see that, because `check_perimeter_sync.sh` proves build-time
    /// terms are covered by the runtime lexicon and not the reverse.
    ///
    /// The whole runtime lexicon cannot run over the catalogue: the two lists
    /// have different jobs. The runtime lexicon governs what the MODEL may say;
    /// the build-time list governs what the APP may say, and the app says some
    /// of these things on purpose. "Consult a doctor if consistently low" is
    /// the safety redirect, shipped in 17 locales, and `medicalReferral` is in
    /// the lexicon precisely so the model cannot improvise its own version.
    ///
    /// This is the subset with no such overlap: naming a cardiac or
    /// neurovascular condition, claiming a cure, a prescription, a treatment,
    /// a regulatory clearance, a diagnosis, a speculative diagnosis, an
    /// injury prediction or overtraining, framing a value as a danger zone,
    /// tying a symptom to a disease, or asserting certainty about the user's
    /// body, their autonomic state or a metric's authority is never something
    /// this app's copy does, in any language, so any match fails the check.
    /// The symptom concepts stay out: the app's safety replies name chest pain
    /// or fainting to send the user to emergency care. So does
    /// `irregularHeartbeat`, whose spoken forms match the app's own
    /// explanation of how the heart beats. The software
    /// sense of "diagnostic" ("Diagnostic Tools") is allowlisted by catalogue
    /// key in `prohibited_terms.json`, and each translation of it as the exact
    /// text approved for its locale (`allowlist_translations`).
    static let neverInStaticCopy: [Concept] = [
        atrialFibrillation, arrhythmia, namedCardiacCondition, acuteCardiacEvent,
        neurovascularEvent, regulatoryClearance, cure, prescription,
        treatmentClaim, speculativeDiagnosis, pathology, clinicalPhysiologyLabels,
        riskZoneFraming, symptomOfDisease, physiologicalCertainty, categoricalAutonomicState,
        unsupportedMetricVerdict,
        diagnosis, injuryRisk, overtraining
    ]
}
