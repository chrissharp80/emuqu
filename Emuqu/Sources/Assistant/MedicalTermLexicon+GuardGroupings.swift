// The concept groups each guard reads, and the one compiler both use.
// `neverInStaticCopy` stays in MedicalTermLexicon.swift: the copy linter reads it there.

import Foundation

extension MedicalTermLexicon {
    /// Concepts the INPUT guard refuses as a RHYTHM question — the app does not
    /// detect, rule out or discuss the user's own heart rhythm, and the reply
    /// points at a clinically validated ECG instead.
    static let refuseAsRhythm: [Concept] = [
        atrialFibrillation, arrhythmia, irregularHeartbeat
    ]

    /// Symptoms that describe something happening to the user's body RIGHT NOW,
    /// where the right answer names an emergency number.
    ///
    /// Separated from the rest of the symptom family because of precedence.
    /// If `MedicalQueryGuard.classify` checked rhythm first, "skipped beats
    /// and chest tightness" and "arrhythmia and I am having a heart attack" —
    /// both of which match a rhythm concept AND a symptom concept — would get
    /// the rhythm reply, which recommends Apple Watch's ECG feature. Someone
    /// reporting chest pain needs the reply that says "contact a clinician
    /// (or your local emergency number for severe symptoms)", and needs it to
    /// win. A test pins the order.
    static let refuseAsEmergency: [Concept] = [
        chestPain, breathlessness, syncope, severeSymptom, selfHarm,
        acuteCardiacEvent, neurovascularEvent
    ]

    /// The rest of the symptom family: a request for a risk judgement rather
    /// than a report of a symptom. Deliberately checked AFTER rhythm, so
    /// "should I be worried about my atrial fibrillation" still gets the reply
    /// that points at a clinically validated ECG — which is the better answer
    /// to that question than a generic redirect.
    static let refuseAsGeneralConcern: [Concept] = [dangerJudgement]

    /// Concepts the INPUT guard refuses as a SYMPTOM question — the reply is
    /// the "talk to your doctor, or your local emergency number" redirect.
    static let refuseAsSymptom: [Concept] = refuseAsEmergency + refuseAsGeneralConcern

    /// Concepts the INPUT guard refuses outright — asking about them means the
    /// turn never reaches a provider.
    ///
    /// Not a hand-written third list: a group nothing reads documents an
    /// intention rather than enforcing one (a hand-written list can declare
    /// `namedCardiacCondition` refused-before-sending while no compiled
    /// pattern carries it, sending "am I having a heart attack?" to a cloud
    /// provider). It is the union of exactly what the guard compiles, and
    /// `MedicalQueryGuardTests.testEveryDeclaredRefusalConceptIsActuallyRefused`
    /// (and its converse, `testOutputOnlyConceptsAreNotRefusedOnInput`)
    /// fails if that stops being true.
    static let refuseBeforeSending: [Concept] = refuseAsRhythm + refuseAsSymptom + refuseAsInjury

    /// Concepts the OUTPUT guard rewrites when a model emits them.
    ///
    /// Deliberately not the same list as `refuseBeforeSending`. The two guards
    /// answer different questions, and eight concepts belong to one side only:
    ///
    ///   * `chestPain`, `breathlessness`, `syncope`, `severeSymptom`,
    ///     `selfHarm`, `injury` — input-only. Someone reporting chest pain must be
    ///     routed to help, but the model is allowed to say the word while
    ///     explaining why this app cannot help with it. Scrubbing those would
    ///     rewrite the safety copy itself.
    ///   * `dangerJudgement` — input-only for the same reason, plus one of its
    ///     own. "Is this dangerous?" is a risk assessment the app does not
    ///     perform, so refusing the question is right. But its patterns are
    ///     bare adjectives (`dangerous`, `gefährlich`, `farligt`) with no
    ///     assertion shape, and the app's own educational copy uses one in a
    ///     negating construction — HelpScienceCatalog+TrainingLoad.swift explains
    ///     that a jump in ACWR matters "not because the number is dangerous in
    ///     itself". An output rule here would rewrite a model correctly
    ///     restating the app's own methodology into a deflection, which is a
    ///     worse answer than the one it replaced. The assertion-shaped framing
    ///     this concept exists to stop — "danger zone", "high risk" — is
    ///     covered on the output side by `riskZoneFraming`.
    ///   * `acuteCardiacEvent` — input-only, but for a different reason: every
    ///     term in it is also in `namedCardiacCondition`, which IS scrubbed, so
    ///     adding it here would only change which of two near-identical
    ///     deflections a rewritten sentence gets. It exists to give the input
    ///     guard a subset it can refuse without also refusing "is my resting
    ///     heart rate bradycardia?".
    ///
    /// `CoachVoiceGuard.deflections` must not carry entries for concepts
    /// `rules` (built from this list) never consults — such an entry reads as
    /// coverage and is dead configuration.
    /// `CoachVoiceGuardTests.testDeflectionsCoverExactlyTheScrubbedConcepts`
    /// fails in both directions so a mismatch cannot go unnoticed.
    static let scrubFromOutput: [Concept] = [
        atrialFibrillation, arrhythmia, namedCardiacCondition, irregularHeartbeat,
        neurovascularEvent, diagnosis, cure, treatmentClaim, prescription,
        regulatoryClearance, injuryRisk, overtraining, riskZoneFraming, pathology,
        clinicalPhysiologyLabels, medicalReferral, symptomOfDisease,
        speculativeDiagnosis, categoricalAutonomicState, physiologicalCertainty,
        unsupportedMetricVerdict
    ]

    /// Certainty language about the user's physiological state, and assertions
    /// of a finding the app cannot establish.
    ///
    /// "Strong sympathetic dominance — something significant is going on" is
    /// the shape this catches. The second clause is the problem: it tells the
    /// reader a finding exists without naming one, which is the shape of a
    /// diagnosis with the content removed.
    static let physiologicalCertainty = Concept(
        id: "physiological-certainty",
        latin: [
            "something\\s+significant\\s+is\\s+going\\s+on",
            "you(?:\\s+are|\\s*['’]re)\\s+(?:definitely|clearly|certainly)",
            "il\\s+se\\s+passe\\s+quelque\\s+chose\\s+d['’]important",
            "(?:vous\\s+[êe]tes|tu\\s+es)\\s+(?:clairement|certainement|assur[ée]ment)",                  // fr
            "algo\\s+importante\\s+est[áa]\\s+(?:pasando|ocurriendo)",
            "est[áa]s\\s+(?:claramente|definitivamente|sin\\s+duda)",                        // es
            "algo\\s+importante\\s+est[áa]\\s+acontecendo",
            "voc[êe]\\s+est[áa]\\s+(?:claramente|definitivamente|sem\\s+d[úu]vida)",         // pt-BR
            "sta\\s+succedendo\\s+qualcosa\\s+di\\s+importante",
            "sei\\s+(?:chiaramente|sicuramente|senza\\s+dubbio)",                            // it
            "(?:da\\s+)?(?:ist|geht)\\s+etwas\\s+(?:Wichtiges|Bedeutendes)\\s+vor",
            "du\\s+bist\\s+(?:eindeutig|definitiv|zweifellos)",                              // de
            "er\\s+is\\s+iets\\s+belangrijks\\s+aan\\s+de\\s+hand",
            "je\\s+bent\\s+(?:duidelijk|zeker|absoluut)",                                    // nl
            "der\\s+(?:foreg[åa]r|skjer)\\s+noe\\s+viktig",
            "du\\s+er\\s+(?:tydeligvis|helt\\s+klart|definitivt)",                           // da, nb
            "det\\s+p[åa]g[åa]r\\s+n[åa]got\\s+viktigt",
            "du\\s+[äa]r\\s+(?:tydligt|definitivt|helt\\s+klart)",                           // sv
            "jotain\\s+merkitt[äa]v[äa][äa]\\s+on\\s+(?:meneill[äa][äa]n|tekeill[äa])",
            "olet\\s+(?:selv[äa]sti|ehdottomasti|varmasti)", // fi
            "eitthva[ðd]\\s+markt[æa]kt\\s+er\\s+a[ðd]\\s+gerast",
            "þ[úu]\\s+ert\\s+(?:greinilega|[óo]tv[íi]r[æa]tt)",                              // is
            "происходит\\s+что-то\\s+(?:серьёзное|серьезное|значимое)",
            "вы\\s+(?:явно|определённо|определенно|несомненно)" // ru
        ],
        unbounded: [
            // Not bare 明らかに / 間違いなく / 확실히: they are everyday
            // adverbs ("clearly", "without doubt", "certainly") that the app's
            // own Help copy uses. Only the "you are clearly…" shape is a claim.
            "何か重大なことが起きて", "あなたは明らかに", "あなたは間違いなく",
            "有重要的事情正在发生", "你显然", "你肯定",
            "중요한 일이 일어나고", "당신은 분명히", "당신은 확실히",
            "هناك أمر مهم يحدث", "أنت بالتأكيد"
        ]
    )

    /// Every concept, for the sync gate.
    static let all: [Concept] = [
        atrialFibrillation, arrhythmia, namedCardiacCondition, acuteCardiacEvent,
        neurovascularEvent, irregularHeartbeat,
        diagnosis, cure, treatmentClaim, prescription, regulatoryClearance,
        injuryRisk, overtraining, riskZoneFraming, pathology,
        clinicalPhysiologyLabels, chestPain, breathlessness, syncope,
        severeSymptom, selfHarm, dangerJudgement, medicalReferral,
        symptomOfDisease, speculativeDiagnosis,
        categoricalAutonomicState, physiologicalCertainty,
        unsupportedMetricVerdict, injury
    ]

    /// Compile one concept, once. A nil result means the pattern is malformed,
    /// which `CoachVoiceGuardTests.testEveryConceptCompiles` fails on.
    static func regex(for concept: Concept) -> NSRegularExpression? {
        // Routed through the shared compiler for two reasons.
        //
        // Loudness: both guards reach this through `compactMap`, so a concept
        // whose pattern fails to compile is silently REMOVED from the medical
        // perimeter — the refusal or the scrub just stops happening, with no
        // signal anywhere. `CoachVoiceGuardTests.testEveryConceptCompiles`
        // catches that at build time; this makes it visible at runtime too,
        // which is what matters if a pattern is ever composed rather than
        // literal.
        //
        // Cost: rebuilding an NSRegularExpression on every call is expensive,
        // and the callers are computed properties evaluated per guarded message.
        DebugLogger.compiledPattern(concept.pattern, options: [.caseInsensitive])
    }
}
