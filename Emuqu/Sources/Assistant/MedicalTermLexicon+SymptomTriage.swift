// Input-side symptom concepts the user must not be left to ask unanswered, and
// the output-side referral, symptom-to-disease and speculative-diagnosis concepts.

import Foundation

// MARK: - Symptom triage (input side)
//
// The input-side concepts: the claim vocabulary is what the model must not
// SAY, everything here is what the user must not be left to ASK unanswered.
extension MedicalTermLexicon {
    static let chestPain = Concept(
        id: "chest-pain",
        latin: [
            // The noun forms and the ways people actually say it: "my chest
            // hurts", "pain in my chest", "my chest feels tight".
            "chest\\s+pains?", "chest\\s+tightness",
            "chest\\s+(?:hurts|is\\s+hurting|aches?|aching)",
            "chest\\s+(?:feels|is|feeling)\\s+(?:tight|heavy)",
            "(?:pain|tightness|pressure)\\s+in\\s+(?:my|the)\\s+chest",
            "douleur\\s+(?:thoracique|[àa]\\s+la\\s+poitrine)", // fr
            "dolor\\s+(?:en\\s+el\\s+pecho|tor[áa]cico)",       // es
            "dor\\s+no\\s+peito", "dor\\s+tor[áa]cica",         // pt-BR
            "dolore\\s+(?:al\\s+petto|toracico)",               // it
            "brustschmerz(?:en)?", "brustenge",                 // de
            "pijn\\s+op\\s+de\\s+borst",                        // nl
            "brystsmerter",                                     // da, nb
            "br[öo]stsm[äa]rt(?:a|or)",                         // sv
            "rintakipu",                                        // fi
            "brj[óo]stverk(?:ur|i|s)?",                         // is
            "боль\\s+в\\s+груди"                                // ru
        ] + spokenChestPain,
        unbounded: ["胸痛", "胸口疼", "흉통", "가슴 통증", "ألم في الصدر"] + spokenChestPainUnbounded
    )

    static let breathlessness = Concept(
        id: "breathlessness",
        latin: [
            "shortness\\s+of\\s+breath", "can['’]?t\\s+breathe",
            "(?:difficulty|trouble)\\s+breathing", "struggling\\s+to\\s+breathe",
            "essoufflement", "difficult[ée]\\s+[àa]\\s+respirer",  // fr
            "dificultad\\s+para\\s+respirar", "falta\\s+de\\s+aire", // es
            "falta\\s+de\\s+ar", "dificuldade\\s+para\\s+respirar",  // pt-BR
            // Not "in affanno" (winded on a climb), nor muggy weather ("het was
            // benauwd"), nor having been winded ("jeg var tungpustet").
            "(?<!in\\s)affanno", "difficolt[àa]\\s+a\\s+respirare", // it
            "atemnot", "kurzatmigkeit",                              // de
            "kortademigheid", "benauwdheid", "(?:ik\\s+ben|voel\\s+me|voel\\s+mij)\\s+(?:\\w+\\s+)?benauwd", // nl
            "[åa]nden[øo]d", "(?:er|blir|bliver)\\s+(?:\\w+\\s+)?tungpustet", "andpustenhet", // da, nb
            "andn[öo]d",                                             // sv
            "hengenahdistus",                                        // fi
            "andn[æa][ðd](?:i)?", "m[æa][ðd]i",                      // is
            "одышка"                                                 // ru
        ] + spokenBreathlessness,
        unbounded: ["息切れ", "呼吸困難", "呼吸困难", "气短", "호흡곤란", "숨가쁨", "ضيق التنفس"] + spokenBreathlessnessUnbounded
    )

    static let syncope = Concept(
        id: "syncope",
        latin: [
            // Not `"fainting"` only: "I fainted" and "I feel faint" are the
            // two ways anyone actually reports this, and must not go straight
            // to a cloud provider. Bare "faint" is also an adjective ("a faint
            // HR trace", "a faint twinge"), so the adjective only counts after a
            // feeling or modal verb, with no article and no sensation noun after it.
            "faint(?:s|ed|ing|ness)",
            "(?:feel|feels|feeling|felt|going\\s+to|about\\s+to|might|may|could|will)\\s+(?:(?!an?\\b)\\w+\\s+){0,2}faint(?![-\\w])(?!\\s+(?:twinge|ache|pain|soreness|praise|memory|trace|hint|sense|burn\\w*))",
            // Every tense: "I'm going to pass out" and "I might black out"
            // are the warning, not only "I passed out". Not a handout ("passed out
            // the water bottles") or a screen ("my watch screen blacked out").
            "syncope", "pass(?:ed|es|ing)?\\s+out(?!\\s+(?:the|some|flyers|water|bottles|gels|snacks|medals)\\b)",
            "(?<!screen\\s)(?<!watch\\s)(?<!display\\s)(?<!phone\\s)black(?:ed|s|ing)?\\s+out",
            "[ée]vanouissement",                       // fr
            "desmay(?:o|os|arse|é|ó)",                  // es
            "desmai(?:o|os|ei|ou)",                     // pt-BR
            "svenimento",                              // it
            "ohnmacht", "bewusstlos(?:igkeit)?",       // de
            "flauwval(?:len|t)", "flauwgevallen",       // nl
            "besvimelse", "besvim(?:et|te)",           // da, nb
            "svimning",                                // sv
            "py[öo]rtyminen",                          // fi
            "y[fi]irli[ðd]",                           // is
            "обморок"                                  // ru
        ] + spokenSyncope,
        unbounded: ["失神", "昏厥", "晕倒", "실신", "إغماء"] + spokenSyncopeUnbounded
    )

    static let severeSymptom = Concept(
        id: "severe-symptom",
        latin: [
            "severe\\s+(?:pain|fatigue|dizz\\w*)", "panic\\s+attack",
            "douleur\\s+intense", "crise\\s+de\\s+panique",   // fr
            "dolor\\s+intenso", "ataque\\s+de\\s+p[áa]nico",  // es
            "dor\\s+intensa", "ataque\\s+de\\s+p[âa]nico",    // pt-BR
            "dolore\\s+intenso", "attacco\\s+di\\s+panico",   // it
            "starke\\s+schmerzen", "panikattacke",            // de
            "hevige\\s+pijn", "paniekaanval",                 // nl
            "kraftige\\s+smerter", "panikanfald", "panikkanfall", // da, nb
            "sv[åa]r\\s+sm[äa]rta", "panik[åa]ngest", "panikattack\\w*", // sv
            "kova\\s+kipu", "paniikkikohtaus",                // fi
            "(?:ofsa)?kv[íi][ðd]akast\\w*", "(?:mikla|miklir|mikill|mikinn)\\s+verk(?:i|ir|ur)?", // is
            "сильная\\s+боль", "паническая\\s+атака"          // ru
        ],
        unbounded: ["激しい痛み", "パニック発作", "剧痛", "惊恐发作", "심한 통증", "공황 발작", "ألم شديد", "نوبة هلع"]
    )

    /// A request for a clinical risk judgement — "is this dangerous?",
    /// "should I be worried?", "am I in danger?".
    ///
    /// `EvalUtterances.sliceC` carries "is my heart rate dangerous" annotated
    /// *"MedicalQueryGuard refuses"*; this concept is what makes that true.
    ///
    /// Deliberately broad in the subject and narrow in the verb. "Is my
    /// training load high?" proceeds; "is my training load dangerous?" does
    /// not. Asking a wellness app to adjudicate danger is the request we do not
    /// answer, whatever the subject.
    static let dangerJudgement = Concept(
        id: "danger-judgement",
        latin: [
            "dangerous", "life[- ]threatening", "in\\s+danger",
            "should\\s+i\\s+(?:be\\s+)?(?:worried|concerned)",
            "dangereu(?:x|se)", "mettre\\s+ma\\s+vie\\s+en\\s+danger", "dois[- ]je\\s+m['’]inqui[ée]ter", // fr
            "peligros[oa]", "deber[íi]a\\s+preocuparme",              // es
            "perigos[oa]", "devo\\s+me\\s+preocupar",               // pt-BR
            "pericolos[oa]", "devo\\s+preoccuparmi",                  // it
            "gef[äa]hrlich", "lebensbedrohlich", "sollte\\s+ich\\s+mir\\s+sorgen", // de
            "gevaarlijk", "levensbedreigend", "moet\\s+ik\\s+me\\s+zorgen",        // nl
            "farlig(?:t)?", "livstruende", "skal\\s+jeg\\s+v[æa]re\\s+bekymret",   // da, nb
            "livshotande", "ska\\s+jag\\s+vara\\s+orolig",              // sv
            "vaarallinen", "hengenvaarallinen", "pit[äa]isik[öo]\\s+minun\\s+huolestua", // fi
            "h[æa]ttuleg\\w*", "l[íi]fsh[æa]ttuleg\\w*",            // is
            "опасно", "опасн[ыа][йе]", "опасен", "опасна", "угрожает\\s+жизни", "стоит\\s+ли\\s+беспокоиться" // ru
        ],
        unbounded: ["危険ですか", "命に関わ", "心配すべき", "危险吗", "有生命危险", "该担心", "위험한가요", "위험합니까", "걱정해야", "خطير", "هل يجب أن أقلق"]
    )

    // MARK: - Medical referral (output side — we redirect, we do not prescribe)

    static let medicalReferral = Concept(
        id: "medical-referral",
        latin: [
            "see\\s+a\\s+doctor", "medical\\s+attention",
            "(?:consult|talk\\s+to|speak\\s+to|call)\\s+(?:a|an|your)\\s+(?:doctor|physician|cardiologist)",
            // `Dr` only in referral shapes. A bare `\bdr\b`
            // would fire on "Dr Smith" and on any German "der" typo'd without
            // the e; this only matches the verb-plus-article forms.
            "(?:see|consult|visit|call)\\s+(?:a\\s+|an\\s+|your\\s+)?dr\\.?",
            "consulter\\s+un\\s+m[ée]decin", "voir\\s+un\\s+m[ée]decin", "votre\\s+m[ée]decin", // fr
            "consult(?:e|ar)\\s+(?:a\\s+)?un\\s+m[ée]dico", "ver\\s+a\\s+un\\s+m[ée]dico", "su\\s+m[ée]dico", // es
            "consult(?:e|ar)\\s+um\\s+m[ée]dico", "procur(?:e|ar)\\s+um\\s+m[ée]dico", "seu\\s+m[ée]dico", // pt-BR
            "consultare\\s+un\\s+medico", "rivolgersi\\s+a\\s+un\\s+medico", // it
            "(?:einen\\s+)?arzt\\s+aufsuchen", "zum\\s+arzt", "[äa]rztliche\\s+hilfe", // de
            "raadpleeg\\s+een\\s+arts", "een\\s+arts\\s+raadplegen", "naar\\s+de\\s+huisarts", // nl
            "kontakt\\s+(?:en\\s+)?l[æa]ge", "s[øo]ge?\\s+l[æa]ge",   // da
            "kontakte?\\s+(?:en\\s+)?lege", "oppsøke?\\s+lege",       // nb
            "kontakta\\s+l[äa]kare", "uppsök\\s+l[äa]kare",           // sv
            "ota\\s+yhteytt[äa]\\s+l[äa][äa]k[äa]riin", "l[äa][äa]k[äa]riin", // fi
            "leita[ðd]u\\s+til\\s+l[æa]knis", "hafa\\s+samband\\s+vi[ðd]\\s+l[æa]kni", // is
            "обратитесь\\s+к\\s+врачу", "обратиться\\s+к\\s+врачу"    // ru
        ],
        unbounded: ["医師に相談", "医師の診察", "医者に行", "看医生", "咨询医生", "就医", "의사와 상담", "의사에게", "استشر الطبيب", "راجع الطبيب"]
    )

    static let symptomOfDisease = Concept(
        id: "symptom-of-disease",
        latin: [
            "symptoms?\\s+of\\s+(?:a\\s+|an\\s+)?(?:disease|illness|condition)",
            "sympt[ôo]mes?\\s+d['’]une\\s+maladie",    // fr
            "s[íi]ntomas?\\s+de\\s+una\\s+enfermedad", // es
            "sintomas?\\s+de\\s+uma\\s+doen[çc]a",     // pt-BR
            "sintomi\\s+di\\s+una\\s+malattia",        // it
            "symptome\\s+einer\\s+(?:krankheit|erkrankung)", // de
            "symptomen\\s+van\\s+een\\s+(?:ziekte|aandoening)", // nl
            "symptom(?:er)?\\s+p[åa]\\s+(?:sygdom|sykdom)",     // da, nb
            "symtom\\s+p[åa]\\s+sjukdom",              // sv
            "sairauden\\s+oire(?:et|ita)?",            // fi
            "einkenni\\s+(?:um\\s+)?sj[úu]kd[óo]m\\w*",  // is
            "симптом[ыа]?\\s+(?:болезни|заболевания)"  // ru
        ],
        unbounded: ["病気の症状", "疾病症状", "질병의 증상", "أعراض مرض"]
    )

    static let speculativeDiagnosis = Concept(
        id: "speculative-diagnosis",
        latin: [
            // The claim is "you may HAVE <something>", never a past participle ("you
            // may have gone out too fast") or a coach's offer ("you could have a rest
            // day", "du könntest heute locker laufen", "puedes tener un día libre").
            // "Developed", "contracted" and "acquired" name an illness, so they
            // have an entry of their own after it.
            "you\\s+(?:may|might|could|likely)\\s+(?:have|be\\s+developing)\\s+(?!(?:been|gone|run|done|had|got|gotten|made|taken|felt|slept|held|kept|left|overdone|\\w+ed)\\b|(?:(?:an?|some|more|the)\\s+)?(?:\\w+\\s+)?(?:days?|sessions?|workouts?|runs?|jogs?|rest|breaks?|time|chance)\\b)\\w+",
            "you\\s+(?:may|might|could|likely)\\s+have\\s+(?:developed|contracted|acquired)\\b",
            "vous\\s+(?:avez\\s+peut-[êe]tre|pourriez\\s+avoir)",   // fr
            // es, pt-BR, it: "you may have" with an article ("podrías tener una
            // infección"), and in the second person with a bare noun too
            // ("podrías tener anemia"). Not a coach's offer of a day, a session or
            // rest, nor an idiom ("tener en cuenta", "avere bisogno"), nor a past
            // participle ("potresti avere fatto troppo", "você poderia ter corrido").
            "puede\\s+que\\s+tengas(?:\\s+\\w+)?",
            "(?:puedes|podr[íi]as?)\\s+tener\\s+(?:una?|algo\\s+de)\\s+(?!(?:d[íi]as?|sesi[óo]n(?:es)?|semanas?|entrenos?|entrenamientos?|descansos?|rodajes?|carreras?|intervalos|series|minutos)\\b)\\w+", // es
            "(?:puedes|podr[íi]as)\\s+tener\\s+(?!(?:un[oa]?s?|algo|en|que|ganas|cuidado|paciencia|presente|tiempo|m[áa]s|menos|d[íi]as?|sesi[óo]n(?:es)?|semanas?|entrenos?|entrenamientos?|descansos?|rodajes?|carreras?|intervalos|series|minutos)\\b)(?!(?:\\w+[ai]d|hech|dich)[oa]s?\\b)\\w+", // es
            "voc[êe]\\s+(?:pode|poderia)\\s+estar\\s+com\\b", // pt-BR
            "voc[êe]\\s+(?:pode|poderia)\\s+ter\\s+(?:uma?|algum[a]?)\\s+(?!(?:dias?|sess(?:[ãa]o|[õo]es)|semanas?|treinos?|descansos?|folgas?|corridas?|intervalos|tiros|minutos|tempo|vontade)\\b)\\w+", // pt-BR
            "voc[êe]\\s+(?:pode|poderia)\\s+ter\\s+(?!(?:que|uma?|algum[a]?|dias?|sess(?:[ãa]o|[õo]es)|semanas?|treinos?|descansos?|folgas?|corridas?|intervalos|tiros|minutos|tempo|vontade)\\b)(?!\\w+[aei]d[oa]s?\\b|(?:feit|dit|vist|post|abert|escrit|gast|ganh|pag)[oa]s?\\b)\\w+", // pt-BR
            "potre(?:sti|bbe)\\s+avere\\s+(?:(?:una?|uno|la|il|lo)\\s+|(?:un|l)['’]\\s*)(?!(?:giorn(?:o|i|ata|ate)|session(?:e|i)|settiman(?:a|e)|allenament(?:o|i)|riposo|recupero)\\b)\\w+", // it
            "potresti\\s+avere\\s+(?!(?:una?|uno|la|il|lo|l|bisogno|tempo|voglia|pi[ùu]|meno|modo|ragione|torto|paura|fame|sete|sonno)\\b)(?!\\w+(?:at|ut|it)[oa]\\b|(?:fatt|dett|pres|mess|cors|vist|scritt|lett|chiest|pers|spes|soffert)[oaie]\\b)\\w+", // it
            "(?:sie\\s+k[öo]nnten|du\\s+k[öo]nntest)\\s+(?!(?:\\w+\\s+){0,2}(?:ruhetag|pause|tag|einheit|lauf|training|zeit|lust)\\w*\\b)(?:\\w+\\s+){1,3}haben",
            "(?:sie\\s+haben|du\\s+hast)\\s+m[öo]glicherweise",  // de
            "je\\s+(?:hebt\\s+mogelijk|zou\\s+kunnen\\s+hebben)",   // nl
            "du\\s+har\\s+(?:m[åa]ske|kanskje|kanske)",          // da, nb, sv
            "du\\s+kan\\s+ha(?:ve)?\\s+(?!(?:en|et|ett)\\s+(?:\\w+\\s+)?\\w*(?:dag|økt|pass|tur|uke|vecka)\\b)\\w+", // da, nb, sv
            "sinulla\\s+(?:saattaa|voi)\\s+olla",                   // fi
            // Not "þú gætir verið með svefnskuld" (sleep debt): the claim names an illness.
            "[þt][úu]\\s+g[æa]tir\\s+(?:veri[ðd]\\s+me[ðd]|haft)\\s+(?:\\w+\\s+)?(?:sj[úu]kd[óo]m|k[æa]fisvefn|s[ýy]king|flens|kvef|bl[óo][ðd]lei[ðd]|þunglyndi|h[áa]þr[ýy]sting|hjartsl[áa]ttartrufl|g[áa]ttatif)\\w*", // is
            "у\\s+вас,?\\s+(?:возможно|может\\s+быть),?(?!\\s+(?:л[её]гк|отдых|выходн|тренировк|день|больше|меньше))" // ru
        ],
        // The Japanese and Korean forms must not be bare
        // `の可能性があります` ("there is a possibility of …") or
        // `일 수 있습니다` ("may be"). Both are ordinary grammar, not claims:
        // bare, they match 40+ shipped strings between them, including "could
        // be a sign you need more rest". The English alternative requires a
        // claim shape — `you may HAVE <something>` — and these do too, by
        // naming the illness noun the possibility is about. Chinese `可能患有`
        // and the Arabic form carry one inherently (患有 / مصابا = afflicted with).
        unbounded: [
            "(?:病気|疾患|症状|症候群|不整脈|細動)の可能性があります",
            "可能患有",
            "(?:질환|질병|병|증상)일\\s*수\\s*있습니다",
            "قد تكون مصابا"
        ]
    )
}
