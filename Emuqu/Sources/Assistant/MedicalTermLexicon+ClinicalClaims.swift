// Output-side claims the assistant must not make: diagnosis, cure, treatment,
// prescription, regulatory clearance, risk framing and clinical labels.

import Foundation

extension MedicalTermLexicon {
    // MARK: - Diagnosis, treatment, regulatory claims

    static let diagnosis = Concept(
        id: "diagnosis",
        latin: [
            // The lookaheads keep the SOFTWARE sense out.
            // The app ships a Troubleshooting feature called "Diagnostics"
            // ("Export Diagnostic Log", "Archive Diagnostics", "System
            // Diagnostics") in seventeen locales, and without these the guard
            // deflects the assistant explaining how to send a support log.
            "diagnos(?:e|is|es|ed|ing)(?!\\w)(?!\\s+(?:log|logs|data|tool|tools|bundle))",
            "undiagnosed",
            // The verb, not the adjective in "affirmations diagnostiques": the present needs an object.
            "diagnostiqu(?:er|é|ée|és|ées)", "diagnostiqu(?:e|ent)\\s+(?:les|la|le|l['’]|un|une|des|vos|votre|aucun\\w*|rien)\\b",
            // Romance word order puts the software noun first ("journal de diagnostic").
            "(?<!\\sde\\s)diagnostic(?!s?\\s+(?:log|logs|data|tool|tools|bundle|from|depuis|avanc[ée]|syst[èe]me|d['’]archive|complet))", // fr
            "(?<!\\sde\\s)(?<!log\\s)(?<!registro\\s)(?<!dato\\s)diagn[óo]stic[oa]s?(?!\\s+(?:del\\s+archivo|do\\s+arquivo|de\\s+sistema|del\\s+sistema|do\\s+sistema|di\\s+sistema|archivio|avanzad[oa]|avan[çc]ad[oa]|desde|em\\s+configura|da\\s+impostazioni))",
            "diagnosticar",                           // es, pt-BR
            "diagnosi", "diagnosticare",              // it
            // Same software-sense lookahead as the English pattern above, or
            // this bare form re-matches "diagnose log" and undoes it.
            "diagnose(?!\\s+(?:log|logs|data|tool|tools|bundle))", "diagnostizier(?:en|t)", // de, nl, da, nb
            "diagnos(?:er)?(?!\\s+fr[åa]n\\s+inst[äa]llningar)", // sv
            "diagnoos\\w*", "diagnosoi\\w*",          // fi
            // Verb forms only: "Avanceret diagnosticering" is the app's software diagnostics.
            "diagnosticer(?:er|e|ede|et)", "diagnostiser(?:er|e|te|t|ar|ade|at|a)", // da, nb, sv
            // Icelandic `greining` means ANALYSIS as much as diagnosis, and the
            // app's own Icelandic UI uses it that way ("Greining" = Analysis,
            // "Greiningu lokið" = Analysis complete). A bare match deflected
            // the assistant every time it mentioned an analysis. The medical
            // sense is compounded.
            "sj[úu]kd[óo]msgreining\\w*", "l[æa]knisgreining\\w*",   // is
            "диагноз\\w*", "диагностир\\w*"            // ru
        ],
        // Not the software sense: the app's own "診断ログ", "系统诊断", "진단 도구", "سجل التشخيص".
        unbounded: [
            "(?<!システム)(?<!アーカイブ)(?<!詳細な)診断(?!ログ|ツール|情報|データ)",
            "(?<!고급 )(?<!아카이브 )(?<!시스템 )진단(?! ?(?:로그|도구|정보|데이터))",
            "(?<!高级)(?<!存档)(?<!系统)诊断(?!日志|工具|信息|数据)",
            "(?<!سجل ال)(?<!سجلات ال)(?<!أدوات ال)تشخيص(?!ي|ات| النظام)", "يشخص"
        ]
    )

    static let cure = Concept(
        id: "cure",
        latin: [
            "cur(?:e|es|ed|ing)", "curative",
            "gu[ée]rir", "gu[ée]rison",               // fr
            // Not a bare `"cura"`: Italian "prenditi cura" is "take care",
            // and a bare match deflected ordinary coaching. The cure sense is
            // "a cure for…" or an adjective only a cure takes.
            "curar",                                  // es, pt-BR
            "(?:la|una|a|uma)\\s+cura\\s+(?:para|per|de|di|contro|contra)",
            "cura\\s+(?:definitiva|milagrosa|miracolosa)", // es, pt-BR, it
            // Not bare "heilen" / "genezen", which also mean "heal": the cure names a disease.
            "(?:krankheit|erkrankung)\\w*\\s+(?:zu\\s+)?heilen", "heilt\\s+(?:deine|ihre|die)\\s+(?:krankheit|erkrankung)\\w*",
            "heilung\\s+(?:von|der|deiner|ihrer)\\s+(?:krankheit|erkrankung)\\w*", "heilmittel\\w*", // de
            "(?:ziekte|aandoening)\\s+(?:te\\s+)?genezen", "geneest\\s+(?:je|jouw|uw|de)\\s+(?:ziekte|aandoening)",
            "genezing\\s+van\\s+(?:je\\s+|de\\s+|uw\\s+)?(?:ziekte|aandoening)", // nl
            // Not a bare `"bota"` (Spanish/Portuguese "boot", Portuguese "puts").
            "helbrede", "helbredelse", "botemedel",   // da/nb, sv
            "helbreder\\s+(?:\\w+\\s+)?(?:sygdom|sykdom)\\w*",
            "botar?\\s+(?:din\\s+|en\\s+)?\\w*sjukdom\\w*", // sv
            // NOT a bare `"parantaa"`, which is the ordinary Finnish verb
            // "to improve". Bare, it matches four shipped strings
            // ("parantaa untani" = improve my sleep, "parantaa tarkkuutta" =
            // improves accuracy) and would deflect any Finnish reply
            // saying a session improves endurance. The cure sense needs a
            // disease as its object; the noun `parannuskeino` (remedy) is
            // unambiguous on its own. Same trap as the sinus-arrhythmia
            // lookbehind: a term that is regulated in English and everyday in
            // another language.
            // The `\\w*` matters: the whole alternation is wrapped in `\\b…\\b`, so an
            // alternative that stops mid-word ("sairaude" inside "sairauden")
            // never matches. Finnish inflects heavily; the suffix has to be
            // part of the pattern.
            "parantaa\\s+(?:sairau|tauti|taudi|vaiva)\\w*", "parannuskeino", // fi
            "l[æa]kning", "l[æa]kna[rð]?\\s+(?:\\w+\\s+)?sj[úu]kd[óo]m\\w*", // is
            "вылечить", "излечение",                  // ru
            "(?:вылеч|излеч)\\w*\\s+(?:\\w+\\s+)?(?:болезн\\w*|заболевани\\w*|бессонниц\\w*|диабет\\w*|депресси\\w*|гипертони\\w*)",
            // The verb with a disease as its object: Italian "cura il recupero" is "look after your recovery".
            "gu[ée]ri(?:t|ssent|ra|ront|ssons)\\s+(?:l['’]\\s*|les?\\s+|la\\s+|vos\\s+|votre\\s+|des\\s+)?(?:maladies?|insomnie|diab[èe]te|d[ée]pression|hypertension|anxi[ée]t[ée]|affections?)", // fr
            "cura(?:n|mos)?\\s+(?:(?:el|la|los|las|tu|tus|su|sus|a|o|as|os|sua|seu)\\s+)?(?:enfermedad(?:es)?|insomnio|diabetes|depresi[óo]n|hipertensi[óo]n|ansiedad|doen[çc]as?|ins[ôo]nia|depress[ãa]o|hipertens[ãa]o|ansiedade)", // es, pt-BR
            "cura(?:no)?\\s+(?:(?:le|il|i|gli|la|la\\s+tua|il\\s+tuo)\\s+|l['’]\\s*)?(?:malattie?|insonnia|diabete|depressione|ipertensione|ansia)" // it
        ],
        unbounded: [
            "治癒", "治愈", "완치", "علاج نهائي", "病気を治(?:す|し|せ)", "(?:不眠症|うつ病|糖尿病|高血圧)を治", "治好(?:失眠|疾病|病|糖尿病|抑郁|高血压)",
            "(?:병|질병|질환|불면증)을 고(?:쳐|치|칩)", "يشفي من", "يشفي الأمراض"
        ]
    )

    static let treatmentClaim = Concept(
        id: "treatment-claim",
        latin: [
            "treat(?:s|ed|ing|ment)?\\s+(?:your|the)\\s+(?:illness|disease|condition)",
            "trait(?:er|e|ent|ons)\\s+(?:votre|la|vos|les)\\s+(?:maladie|affection)s?", // fr
            "trat(?:ar|a|amos|an)\\s+(?:tu|su|la)\\s+(?:enfermedad|afecci[óo]n)", // es
            "trat(?:ar|a|amos|am)\\s+(?:sua|a)\\s+(?:doen[çc]a|condi[çc][ãa]o)", // pt-BR
            "cur(?:are|a|iamo)\\s+(?:la\\s+)?(?:tua\\s+)?malattia",   // it
            "(?:ihre|deine)\\s+(?:krankheit|erkrankung)\\s+behandeln", "behandel[nt]\\s+(?:deine|ihre|eure|die)\\s+(?:krankheit|erkrankung)\\w*", // de
            "je\\s+(?:ziekte|aandoening)\\s+behandelen", "behandelt?\\s+(?:je|jouw|uw|de)\\s+(?:ziekte|aandoening)", // nl
            "behandler?\\s+(?:din\\s+)?(?:sygdom|sykdom)\\w*",       // da, nb
            "behandlar?\\s+(?:din\\s+)?sjukdom\\w*",                // sv
            "hoitaa\\s+sairauttasi",                                    // fi
            "me[ðd]h[öo]ndla\\w*\\s+sj[úu]kd[óo]m\\w*",                // is
            "леч(?:ить|ит|им)\\s+(?:ваше|ваш[уе]|вашу)\\s+(?:заболевание|болезнь)" // ru
        ],
        unbounded: ["病気を治療", "治疗你的疾病", "질병을 치료", "علاج مرضك"]
    )

    static let prescription = Concept(
        id: "prescription",
        latin: [
            // Not a coach's "prescribed pace", "session prescription is 5x1k" or "your plan prescribes 3x10 min".
            "(?<!training\\s)(?<!workout\\s)(?<!session\\s)prescriptions?(?!\\s+(?:for\\s+(?:this|the|your|today['’]s)\\s+(?:week|session|workout|run|ride|day|intervals?)|is\\s+\\d))",
            "(?<!plan\\s)(?<!coach\\s)(?<!program\\s)(?<!schedule\\s)prescrib(?:e|es|ed|ing)(?!\\s+(?:an?\\s+(?:easy|hard|rest|long)\\s+)?(?:pace|workout|session|intensity|zone|effort|load|volume|reps|sets|intervals?|training|distance|duration|day|run|ride|week|recovery\\s+(?:run|ride|day))\\b)",
            "ordonnance", "prescrire", "prescri(?:t|vent|ra|s)\\s+(?:des\\s+|vos\\s+|un\\s+|les\\s+)?(?:m[ée]dicaments|traitements?|antibiotiques)", // fr
            "receta\\s+m[ée]dica", "prescripci[óo]n", "receta(?:r|mos|n)?\\s+(?:\\w+\\s+)?(?:medicamentos|f[áa]rmacos|medicinas|antibi[óo]ticos)", // es
            "prescri[çc][ãa]o", "receita\\s+m[ée]dica", "receita(?:r|mos|m)?\\s+(?:\\w+\\s+)?(?:medicamentos|rem[ée]dios|antibi[óo]ticos)", // pt-BR
            "prescrizion[ei]", "prescriv\\w*\\s+(?:\\w+\\s+)?(?:farmaci|medicine|medicinali|antibiotici)", // it
            // German Rezept, Dutch/Swedish/Danish recept, Norwegian resept,
            // Finnish resepti and Russian рецепт all also mean "recipe", so a
            // bare noun deflected every nutrition reply in those languages.
            // Only the prescription-only shapes are matched.
            "verschreibung", "rezeptpflichtig\\w*", "verschreib\\w*\\s+(?:dir\\s+|ihnen\\s+)?(?:medikamente|arzneimittel|tabletten|medizin)", // de
            "[äa]rztliche[sn]?\\s+rezept\\w*", "rezept\\s+vom\\s+arzt", // de
            // Not bare "voorschrift": any instruction ("het voorschrift van de fabrikant").
            "schrijf\\w*\\s+(?:je\\s+|u\\s+)?(?:medicijnen|medicatie|geneesmiddelen)\\s+voor", "(?:arts|dokter|huisarts)s?voorschrift\\w*", "op\\s+(?:medisch\\s+)?voorschrift", "receptplichtig\\w*", "op\\s+recept", // nl
            "receptbelagd\\w*", "receptpligtig\\w*", "p[åa]\\s+recept", // sv, da
            "udskriv\\w*\\s+(?:\\w+\\s+)?(?:medicin|recept\\w*)", "skriv\\w*\\s+ut\\s+(?:\\w+\\s+)?(?:medisin\\w*|resept\\w*|l[äa]kemedel|medicin\\w*|recept)",
            "reseptbelagt\\w*", "p[åa]\\s+resept",   // nb
            "reseptil[äa][äa]k\\w*", "l[äa][äa]k[äa]rin\\s+resepti\\w*", "m[äa][äa]r[äa]\\w*\\s+(?:\\w+\\s+)?(?:l[äa][äa]kkei\\w*|l[äa][äa]kett[äa]|l[äa][äa]kityst\\w*)", // fi
            "lyfse[ðd]il\\w*", "[áa]v[íi]s\\w*\\s+(?:\\w+\\s+)?lyf\\w*",  // is
            "по\\s+рецепту", "рецептурн\\w*", "рецепт\\s+(?:от|у)\\s+врача", // ru
            "(?:выписыва|назнача|выпиш|назнач)\\w*\\s+(?:\\w+\\s+)?(?:лекарств\\w*|препарат\\w*|таблетк\\w*)"
        ],
        unbounded: ["処方", "처방", "处方", "وصفة طبية", "يصف (?:لك )?(?:الأدوية|الدواء|أدوية|دواء)"]
    )

    static let regulatoryClearance = Concept(
        id: "regulatory-clearance",
        latin: [
            "fda[- ]approved", "fda[- ]cleared",
            "(?:approved|cleared)\\s+by\\s+(?:the\\s+)?fda",
            "ce[- ]zertifiziert", "medizinprodukt\\s+zugelassen", // de
            "von\\s+der\\s+fda\\s+(?:zugelassen|freigegeben|genehmigt|zertifiziert)\\w*", "fda[- ](?:zugelassen|freigegeben|genehmigt|zertifiziert)\\w*", "fda[- ]zulassung",
            "(?:approuv|autoris|homologu)[ée]e?s?\\s+par\\s+la\\s+fda", // fr
            "(?:aprobad|autorizad)[oa]s?\\s+por\\s+la\\s+fda",     // es
            "(?:aprovad|autorizad|liberad)[oa]s?\\s+pela\\s+fda", // pt-BR
            "(?:approvat|autorizzat)[oaie]\\s+dalla\\s+fda",        // it
            "medical[- ]grade", "clinical[- ]grade",
            "medizinische[rs]?\\s+qualit[äa]t",       // de
            "(?:goedgekeurd|toegelaten)\\s+door\\s+de\\s+fda", "fda[- ]goedgekeurd", "medische\\s+kwaliteit", // nl
            "godkendt\\s+af\\s+fda", "fda[- ]godkendt", "godkjent\\s+av\\s+fda", "fda[- ]godkjent", "medisinsk\\s+kvalitet", // da, nb
            "godk[äa]nd\\s+av\\s+fda", "fda[- ]godk[äa]nd", "medicinsk\\s+kvalitet", // sv, da
            "fda:n\\s+hyv[äa]ksym[äa]", "fda[- ]hyv[äa]ksytty", "l[äa][äa]ketieteellist[äa]\\s+laatua", // fi
            "sam[þt]ykkt\\s+af\\s+fda", "fda[- ]sam[þt]ykkt", "l[æa]knisfr[æa][ðd]ileg\\w*\\s+g[æa][ðd]\\w*", // is
            "одобрен\\w*\\s+fda"                       // ru
        ],
        // Arabic must be covered across the whole concept, not one phrase.
        unbounded: [
            "FDA\\s*の?\\s*承認", "FDA\\s*認可", "FDA\\s*승인", "FDA\\s*批准",
            "معتمد من إدارة الغذاء والدواء", "جهاز طبي معتمد", "موافقة FDA", "موافقة إدارة الغذاء والدواء"
        ]
    )

    // MARK: - Risk / diagnostic-adjacent framing

    static let injuryRisk = Concept(
        id: "injury-risk",
        latin: [
            "predicts?\\s+injury", "injury\\s+risk", "risk\\s+of\\s+injury", "injury\\s+prediction",
            "risque\\s+de\\s+blessure",               // fr
            "riesgo\\s+de\\s+lesi[óo]n",              // es
            "risco\\s+de\\s+les[ãa]o",                // pt-BR
            "rischio\\s+di\\s+infortunio",            // it
            "verletzungsrisik\\w*",                   // de
            "blessurerisico\\w*",                      // nl
            "skadesrisiko\\w*", "skaderisiko\\w*",      // da, nb
            "skaderisk\\w*",                           // sv
            "loukkaantumisrisk\\w*",                   // fi
            "meiðslah[æa]tt\\w*",                      // is
            "риск\\w*\\s+травм\\w*"                    // ru
        ],
        unbounded: ["怪我のリスク", "受伤风险", "부상 위험", "خطر الإصابة"]
    )

    static let overtraining = Concept(
        id: "overtraining",
        latin: [
            "overtrain(?:s|ed|ing)?", "overtraining",
            "surentra[îi]nement",                     // fr
            "sobreentrenamiento",                     // es
            "sobretreinamento",                       // pt-BR
            "sovrallenamento",                        // it
            "[üu]bertraining",                        // de
            "overtr[æa]ning", "overtrening",          // da, nb
            "[öo]vertr[äa]ning",                      // sv
            "ylikuormitustila\\w*", "ylirasitustila\\w*", "ylikun(?:to|no)\\w*", // fi
            "ofþj[áa]lfun",                           // is
            "перетренированность"                     // ru
        ],
        unbounded: ["オーバートレーニング", "过度训练", "과훈련", "الإفراط في التدريب"]
    )

    static let riskZoneFraming = Concept(
        id: "risk-zone-framing",
        latin: [
            "danger[\\s-]+zone", "advisory\\s+zone", "high\\s+risk",
            "zone\\s+dangereuse", "risque\\s+[ée]lev[ée]", // fr
            "zona\\s+de\\s+peligro", "alto\\s+riesgo",     // es
            "zona\\s+de\\s+perigo", "alto\\s+risco",       // pt-BR
            "zona\\s+di\\s+pericolo", "alto\\s+rischio",   // it
            "gefahrenzone", "hohes\\s+risiko",             // de
            "gevarenzone", "hoog\\s+risico",               // nl
            "faresone\\w*", "farezone\\w*", "h[øo]j\\s+risiko", "h[øo]y\\s+risiko", // da, nb
            "riskzon\\w*", "h[öo]g\\s+risk",                   // sv
            "vaaravy[öo]hyk\\w*", "suuri\\s+riski",           // fi
            "опасн\\w+\\s+зон\\w*", "высок\\w+\\s+риск\\w*",   // ru
            "h[æa]ttusv[æa][ðd]\\w*", "mikil\\s+h[æa]tta"           // is
        ],
        unbounded: ["危険ゾーン", "危险区", "高风险", "위험 구간", "منطقة الخطر"]
    )

    static let pathology = Concept(
        id: "pathology",
        latin: [
            "patholog(?:y|ies|ical|ically)",
            "\\w*pathologie\\w*",                      // fr, de, nl
            "patolog[ií]a", "patologia",               // es, pt-BR, it, fi (loan)
            "\\w*patologi\\w*",                        // da, nb, sv, fi
            "meinafr[æa][ðd]i",                        // is
            "патологи\\w*"                             // ru
        ],
        unbounded: ["病理", "병리", "علم الأمراض"]
    )

    /// Every concept covers every shipped locale, and this one needs its
    /// `unbounded` entries: Japanese, Korean, Chinese and Arabic cannot match
    /// through the `\b`-wrapped Latin group.
    /// `CoachVoiceGuardTests.testEveryConceptCoversTheNonLatinScripts`
    /// fails on an empty `unbounded`, so a gap cannot ship quiet.
    static let clinicalPhysiologyLabels = Concept(
        id: "clinical-physiology-labels",
        latin: [
            "autonomic\\s+rigidity",
            "respiratory\\s+(?:compromise|compensation)",
            "rigidit[ée]\\s+autonome", "compensation\\s+respiratoire",  // fr
            "rigidez\\s+aut[óo]noma", "compensaci[óo]n\\s+respiratoria", // es
            "rigidez\\s+auton[ôo]mica", "compensa[çc][ãa]o\\s+respirat[óo]ria", // pt-BR
            "rigidit[àa]\\s+autonomica", "compensazione\\s+respiratoria", // it
            "autonome\\s+starrheit", "respiratorische\\s+kompensation", // de
            "autonome\\s+rigiditeit", "respiratoire\\s+compensatie",   // nl
            "autonom\\s+rigiditet", "respiratorisk\\s+kompensation",   // da, sv
            "respiratorisk\\s+kompensasjon",                          // nb
            "autonomi\\w*\\s+j[äa]ykkyy\\w*", "hengityskompensaatio\\w*", // fi
            "[óo]sj[áa]lfr[áa][ðd]\\w*\\s+st[íi]fni\\w*", "[öo]ndunarj[öo]fnun\\w*", // is
            "вегетативн\\w*\\s+ригидност\\w*", "дыхательн\\w*\\s+компенсаци\\w*"  // ru
        ],
        unbounded: [
            "自律神経硬直", "呼吸代償",
            "自主神经僵硬", "呼吸代偿",
            "자율신경 경직", "자율신경경직", "호흡 보상", "호흡보상",
            "تصلب لاإرادي", "تعويض تنفسي"
        ]
    )
}
