import SwiftUI

// Help Center articles: AI assistant, Get Me Back, your data,
// personalization and app navigation.

extension HelpContent {
    // MARK: AI Assistant

    @MainActor static let aiAssistant = HelpCategory(
        id: "ai-assistant",
        title: "AI Assistant",
        icon: "sparkles",
        color: AppTheme.softGold,
        articles: [
            HelpArticle(
                id: "ai-overview",
                title: "What the AI Assistant Does",
                icon: "sparkles",
                summary: "An in-app coach that fetches your data and explains it in plain English",
                sections: [
                    .text("""
                        The Flo ✨ tab in the bottom bar is an in-app chat. Every provider — Apple Intelligence included — pulls your data on demand using tool calls (see \"How the AI Gets Your Data\") so it's answering from real, current numbers, \
                        not a stale dump. The most common voice questions skip the AI entirely and answer in ~50 ms from a hand-curated pattern catalog (zero tokens, zero cost).
                        """),
                    .heading("What it's good at"),
                    .bullets([
                        "\"Why is my recovery score what it is today?\" — explains the factor breakdown and probable causes from your real scoring rationale",
                        "\"Should I train hard today?\" — uses your ATL / CTL / TSB and recovery score",
                        "\"What changed from yesterday?\" — day-over-day delta with real numbers",
                        "\"How does this compare to my baseline?\" — z-score interpretation",
                        "\"What does my HRV tell you?\" — translates RMSSD, SDNN, LF/HF, DFA α1 into plain English"
                    ]),
                    .heading("What it doesn't do reliably"),
                    .bullets([
                        "Sleep-stage comparisons over many months — recovery and HRV trends over any window from a week to a full year work through the trend tool, but a \"my deep sleep vs six months ago\" question may be approximate",
                        "Map / photo analysis — the app doesn't have that capability; the assistant is instructed to say so once and move on",
                        "Guaranteed consistency across turns — models still occasionally flip a number without acknowledging; call it out and it should correct"
                    ]),
                    .tip("Use the suggestion chips above the input — they're written to draw out the most useful answers from any model.")
                ]
            ),
            HelpArticle(
                id: "ai-providers",
                title: "Choosing an AI Provider",
                icon: "rectangle.stack.badge.person.crop",
                summary: "Apple Intelligence by default; Claude / ChatGPT / Gemini / Grok / DeepSeek with your own key",
                sections: [
                    .heading("Apple Intelligence (default, free)"),
                    .text("""
                        Answers on your iPhone, so the questions it answers and your health data aren't sent to an AI company. A place or map lookup it makes goes to that service; web search needs a cloud model. \
                        In Manual routing (the default) every turn stays with Apple Intelligence. In Quick, Auto or Deep routing, voice conversations, requests to act (an email, directions, a web search) and questions \
                        that need more reasoning can go to a cloud model whose key you've added and whose data-sharing notice you've accepted. Apple has the full tool catalog wired in — it can answer per-workout, route, \
                        and breadcrumb questions directly.
                        """),
                    .bullets([
                        "Free, private, works offline",
                        "Requires iOS 26 + Apple-Intelligence-capable device",
                        "Tight 4K context window — long conversations get oldest turns trimmed verbatim once the transcript hits 70% of budget",
                        "Apple's safety filter may decline some health-adjacent questions."
                    ]),
                    .heading("Connected models (BYOK — bring your own key)"),
                    .text("Paste an API key from any of these vendors in Settings → Flo. The key stays in your iOS Keychain, never syncs to iCloud, and is sent only to that provider when you actively use it."),
                    .keyValue([
                        (label: "Claude", value: "Haiku 4.5 (cheap), Sonnet 4.6 (recommended), Opus 4.7 (top reasoning)"),
                        (label: "ChatGPT", value: "GPT-6 Luna (cheapest), GPT-5.4 mini (recommended), GPT-5.4"),
                        (label: "Gemini", value: "3.5 Flash-Lite (cheapest), 3.8 Flash (recommended), 3.1 Pro Preview"),
                        (label: "Grok", value: "Grok 4.3 (recommended), Grok 4.7 (top reasoning)"),
                        (label: "DeepSeek", value: "DeepSeek Flash (recommended), DeepSeek V4 Pro")
                    ]),
                    .note("Connected models cost real money per message. Each provider's dashboard shows your usage. Anthropic prompt caching is enabled automatically — repeat sends in a chat run at ~10% of the first-send cost."),
                    .tip("Switch models anytime: tap the model badge at the top of the Flo tab to open Choose model. The conversation, your remembered facts, and your data context all carry over to the new model.")
                ]
            ),
            HelpArticle(
                id: "ai-asking-questions",
                title: "Asking Questions",
                icon: "text.bubble",
                summary: "Pre-fab chips, free typing, voice input, and the Dashboard ✨ menu",
                sections: [
                    .heading("Pre-fab questions"),
                    .text("Above the input you'll see suggestion chips — How am I doing today, Why is my score, Should I train, What changed, etc. Tap to send instantly. These work the same on every provider, including Apple Intelligence."),
                    .heading("Free typing"),
                    .text("On connected models (Claude, ChatGPT, Gemini, Grok, DeepSeek), the text field accepts any question. With Apple Intelligence selected there is no text field: tap a suggestion chip, or use voice conversation. To type freely, add an API key in Settings → Flo."),
                    .heading("Voice input (two modes)"),
                    .text("""
                        Two separate mic buttons: the dictation mic next to the text field (connected models only) does one-shot speech-to-text (tap → speak → tap → review → send). The mic at the top-left of the chat opens a continuous, hands-free voice conversation where the \
                        AI speaks replies aloud and you can interrupt by speaking. Speech is recognized on the iPhone where your language supports it, and by Apple's speech service where it doesn't, as the privacy policy says. \
                        Only the text of what you said goes to the chat's model. See \"Voice conversation mode\" for details \
                        and limitations.
                        """),
                    .heading("Dashboard shortcuts"),
                    .text("While Flo is on, the ✨ button at the top-right of the Dashboard has one-tap shortcuts to common questions (Why is my score, Should I train, What changed). Tapping one sends it and switches to the Flo tab."),
                    .heading("Asking about a past session"),
                    .text("In History (Dashboard → Recent → View all), long-press any session row → \"Ask Flo about this session\". Flo opens and is asked about that session, with its date, recovery score and RMSSD.")
                ]
            ),
            HelpArticle(
                id: "ai-memory",
                title: "Cross-Session Memory",
                icon: "brain",
                summary: "Things the AI remembers across conversations",
                sections: [
                    .text("The assistant keeps a list of up to 25 facts about you that get injected into every conversation across all providers; adding one more drops the oldest. This is how it stops feeling like a stranger every time you open it."),
                    .heading("Adding facts"),
                    .bullets([
                        "Manually: Settings → Flo → \"What the AI Remembers\" → type a fact (e.g., \"I'm prepping for a marathon\", \"I have a stress fracture\", \"Always answer concisely\") and tap +",
                        "From a chat: long-press any message → Remember this. The message text becomes a fact",
                        "Auto-add: toggle \"Auto-remember things\" in Settings. After every response the assistant runs a small extraction pass and lists anything new it finds under \"What the AI Remembers\". A fact is kept only when you tap Keep. Off by default"
                    ]),
                    .heading("Removing facts"),
                    .text("Settings → Flo → swipe a fact to delete, or tap \"Forget everything\" to wipe the list."),
                    .note("Facts are stored on this device only. They are sent to whichever AI provider you actively chat with as part of the system prompt — never to anyone else."),
                    .warning("Be thoughtful about what you add. Auto-extracted facts come from the AI's interpretation of your messages and may be wrong; review periodically.")
                ]
            ),
            HelpArticle(
                id: "ai-citations",
                title: "Tappable Date Citations",
                icon: "calendar",
                summary: "Tap a date the AI mentions to open that session",
                sections: [
                    .text("""
                        When the AI mentions a date that matches a session in your archive (\"your session on April 14\"), the date renders as a tappable link. Tap it to open a quick-view sheet showing that session's score, HRV, sleep, training, and \
                        the cached interpretation we generated for it.
                        """),
                    .text("The quick-view is read-only. To edit a session, open it from History (Dashboard → Recent → View all)."),
                    .note("A date links when it matches a day with a session anywhere in your archive. On a day with several sessions, the latest one opens.")
                ]
            ),
            HelpArticle(
                id: "ai-privacy",
                title: "Privacy & What's Sent",
                icon: "lock.shield",
                summary: "What leaves your device, and what stays",
                sections: [
                    .heading("Apple Intelligence"),
                    .bullets([
                        "Answers on your iPhone via Apple's Foundation Models framework",
                        "In Manual routing (the default), no AI company is involved and it works offline, apart from place and map lookups. In Quick, Auto or Deep routing, voice conversations, requests to act and harder questions can go to a cloud model whose notice you've accepted",
                        "Voice is transcribed on the iPhone where your language supports it, otherwise by Apple's speech service"
                    ]),
                    .heading("Connected models (Claude / ChatGPT / Gemini / Grok / DeepSeek)"),
                    .bullets([
                        "When you select a connected model and send a message, your chat history, your structured recovery context, and your remembered facts are sent to that vendor",
                        "With a cloud model selected, or in Manual routing, only that model answers; if it fails, you see why. With Apple Intelligence selected in Auto or Deep routing, another model whose notice you've accepted can answer a turn that fails",
                        "Their privacy policy applies to what they do with the data and what they return",
                        "API keys live in the iOS Keychain (encrypted, device-local) and are never synced to iCloud or sent to any other vendor"
                    ]),
                    .heading("Filtering and reporting (every model)"),
                    .bullets([
                        "Replies are kept only in the chat on your iPhone. Emuqu has no server and keeps no other copy",
                        "Before each sentence of a reply is shown or spoken, the app removes sentences that make diagnostic claims or contain offensive English words",
                        "Figures for today's recovery score, last night's HRV and sleep, and your training load are checked against your data: a spoken reply is corrected before you hear it, a written one as soon as it finishes. Other numbers aren't checked",
                        "To flag a reply, long-press it → Report response. It opens a pre-filled email to the developer that you can review before sending"
                    ]),
                    .heading("This is informational coaching"),
                    .text("AI responses are coaching from your data, not medical advice. For health decisions, talk to a qualified clinician.")
                ]
            ),
            HelpArticle(
                id: "ai-tool-use",
                title: "How the AI Gets Your Data",
                icon: "wand.and.stars",
                summary: "On-demand tool calls instead of a big data dump per message",
                sections: [
                    .text("""
                        Every provider — Apple Intelligence included — uses a pattern called \"tool use\" (or \"function calling\"). Instead of pasting your whole recovery archive into every message — which would be slow, expensive, \
                        and prone to the model summarizing the dump wrong — the system prompt lists every available lookup as a callable tool. The model calls the one it needs; the app resolves it locally on your iPhone and hands back structured JSON; \
                        the model composes the answer.
                        """),
                    .heading("Why it matters"),
                    .bullets([
                        "Faster — the fixed part of the prompt is small and identical every turn, so each provider's prompt cache hits from turn 2 onward.",
                        "More accurate on specific questions — the model asks for exactly the field it needs (\"the session on April 21\") rather than approximating from a flat dump.",
                        "Bounded cost — your full archive never leaves the device. Each message carries the conversation, your remembered facts, today's recovery score and training load; more goes only when the model asks for it. When Apple Intelligence answers, none of it leaves the phone."
                    ]),
                    .heading("The 8-call budget"),
                    .text("One question triggers up to eight tool calls. Any call past the eighth returns a synthetic \"tool budget exceeded\" result so the model composes a brief failure response instead of looping forever on a bad argument."),
                    .heading("Apple Intelligence — context window"),
                    .text("""
                        Apple's on-device model has a 4,096-token combined ceiling (system + transcript + tools + response). Once a long voice conversation reaches 70% of that, the oldest user/assistant turn-pairs get dropped verbatim — never summarized \
                        — so quoted preferences (\"call me Chris\") survive. The most recent user turn is always preserved. If a long historical analysis needs the full transcript, switch to a cloud model.
                        """),
                    .heading("Deterministic shortcut"),
                    .text("""
                        The most common voice queries (\"what's my recovery score\", \"how did I sleep last night\", \"what's my RHR\", etc.) bypass the LLM entirely — they answer from your data in ~50 ms with zero tokens. Anything ambiguous, parameterized, \
                        or in the speculation/medical/web band falls through to the model.
                        """)
                ]
            ),
            HelpArticle(
                id: "ai-voice-conversation",
                title: "Voice Conversation Mode",
                icon: "waveform.circle",
                summary: "Hands-free chat with interruptions — earbuds recommended",
                sections: [
                    .text("""
                        Tap the mic button at the top-left of the Flo tab to open a continuous voice conversation. Speak your question; the assistant answers aloud through AirPods or the speaker. You can interrupt while it's talking. \
                        Tap the mic to send what you've said or to stop a reply; tap ✕ in the voice bar to end the conversation.
                        """),
                    .heading("Which model is talking?"),
                    .text("""
                        Voice mode keeps one model for the whole conversation, so it doesn't drift between models mid-sentence. It uses the model you selected. With Apple Intelligence selected and routing set to Quick, Auto \
                        or Deep, it uses the first cloud provider whose key you've added and whose data-sharing notice you've accepted, or Apple if there is none; in Manual it stays on Apple. The first reply names the \
                        active model out loud: \"Flo here. Sonnet.\" / \"Flo here. Apple.\" / \"Flo here. Haiku.\"
                        """),
                    .warning("It works best with AirPods in a quiet room. On the phone speaker in wind, traffic, or a crowd it can mishear you or cut itself off. When it misbehaves, tell the assistant directly — the system prompt is written to respect what you report hearing, not deny it."),
                    .heading("Interrupting the AI"),
                    .text("""
                        Four gates fire an interrupt together: the AI has been speaking for 600 ms (grace window), your mic has sustained non-silence for 300 ms, you said at least TWO recognized words since the AI started, and those words don't look like an echo of what the AI just said. \
                        One exception: a message about self-harm, an injury or an emergency symptom interrupts even when it shares the AI's words (unless the AI is already giving that reply), and it is answered at once with the crisis or emergency reply, so you don't have to say it again.
                        """),
                    .bullets([
                        "Two-word minimum is deliberate — a single word like \"stop!\" would fire on coughs, footsteps, and car horns. Say \"hey stop\" or \"wait\" plus one other word.",
                        "Sustained loud noise alone (wind, traffic, HVAC) doesn't interrupt. Only decoded speech does.",
                        "The mic toggle and the chat Stop button also both fully interrupt — they kill the LLM, stop the text-to-speech immediately, and drop any queued audio so you don't keep hearing an answer you canceled."
                    ]),
                    .heading("Send now (push-to-talk)"),
                    .text("While the controller is listening for your turn, a paper-plane button sits in the voice status pill. Tap it to force-commit whatever transcript has been captured — useful when the recognizer stalls in wind or noise and won't auto-finalize."),
                    .heading("Voice-mode brevity"),
                    .text("When you send via voice, the assistant gets an extra directive to keep replies to 1–3 sentences, no markdown, no lists. For longer structured answers, use typed input instead."),
                    .heading("System interruptions"),
                    .text("Phone call, Siri, timer alarm — any of those tear voice mode down completely. It does NOT auto-resume because your context has probably shifted. Re-tap the mic to start a fresh conversation.")
                ]
            ),
            HelpArticle(
                id: "ai-limitations",
                title: "What the AI Can't Do",
                icon: "exclamationmark.triangle",
                summary: "Where the assistant falls short, and what to do about it",
                sections: [
                    .text("These are the assistant's known limits, with what to do when you run into one."),
                    .heading("Trends work; deep sleep-stage history is thinner"),
                    .text("""
                        The Fact Catalog exposes sessions, walks, training load, user profile, recent sleep, AND recovery/HRV trends over any window from a week to a full year — the trend tool (\"am I improving over time?\") reads your archive, so it \
                        works with no strap on and no reading today. What's still thin is deep multi-month sleep-STAGE aggregation, so \"how's my deep sleep compared to six months ago?\" may be approximate rather than exact.
                        """),
                    .heading("Hallucinations still happen"),
                    .text("""
                        The system prompt has hard rules against inventing numbers, but models still slip occasionally. Two useful reactions: (1) ask \"where did you get that number?\" — the prompt tells the model to investigate rather than double down; \
                        (2) pick a different model from the model badge → Choose model, then long-press the last reply → Regenerate.
                        """),
                    .heading("Apple Intelligence limits"),
                    .bullets([
                        "Apple's safety filter may decline some health-adjacent questions.",
                        "First call after launch is slow (model cold-start). Subsequent calls are instant.",
                        """
                        Request limit — with the phone locked or a workout running, Apple limits how many questions its on-device model \
                        answers in a row, then pauses it for a few minutes. Flo still answers from your own records and says when Apple's \
                        model is back. With the app on screen there is no limit, and a model with your own key isn't held to Apple's.
                        """,
                        "4K context window — very long conversations get oldest turns trimmed (verbatim, never summarized) once the transcript reaches 70% of budget. The most recent user turn is always preserved.",
                        "Reasoning depth is below cloud frontier models — for that reason Auto mode sends questions that need more of it, like multi-week trend analysis (\"compare this month to last month\"), to xAI Grok or DeepSeek once you've added its key and accepted its data-sharing notice."
                    ]),
                    .heading("Voice-mode rough edges"),
                    .bullets([
                        "No hardware AEC — we use software echo rejection on the transcript. AirPods are strongly recommended; phone speaker works but TTS can occasionally leak through and cause the AI to cut itself off.",
                        "Whispers don't cross the voice-activity threshold — speak normally or use Send now.",
                        "Wind and traffic can occasionally cause the recognizer to stall. Use Send now (paper-plane icon in the voice pill) to force-commit your turn.",
                        "If the recognizer stops hearing you mid-session (1110 errors), voice auto-restarts the task after ~1.5 s. If that loop keeps happening, toggle voice off and back on."
                    ])
                ]
            ),
            HelpArticle(
                id: "ai-troubleshooting",
                title: "Troubleshooting",
                icon: "wrench.and.screwdriver",
                summary: "When the AI is slow, refuses, or gives bad answers",
                sections: [
                    .heading("Apple Intelligence is slow on the first call"),
                    .text("First call after a launch loads the on-device model — typically a few seconds. Subsequent calls are instant."),
                    .heading("Flo says Apple paused its model"),
                    .text("""
                        With the phone locked or a workout running, Apple limits how many questions its on-device model answers in a row. \
                        Flo then sends it nothing until the time it gives, answers what it can from your own records, and goes back to \
                        Apple's model after that. To avoid the pause, keep the screen on during the workout, or add your own AI key in \
                        Settings → Flo.
                        """),
                    .heading("Apple refused to answer"),
                    .text("Apple's safety filter declines some health-adjacent questions. Asking about your own numbers, such as today's score or last night's HRV, usually works better than asking about symptoms or conditions."),
                    .heading("The answer cited wrong numbers"),
                    .text("Long-press the last reply → Regenerate to try again. If it still hallucinates, switch to Claude or GPT — they're noticeably better at adhering to structured data than smaller models."),
                    .heading("The conversation got slow"),
                    .text("""
                        Long chats automatically truncate older turns and replace them with a short summary. Tap ⋯ → Clear conversation to start fresh if responses degrade. With tool use, per-turn latency stays flat — if it's slow, the network is slow \
                        or the model is reasoning on a long chain of tools.
                        """),
                    .heading("The AI won't stop talking"),
                    .text("""
                        Tap the Stop button at the top of the chat while a reply is coming in — it stops both the reply and the speech. If you're in voice conversation mode, the mic button does the same when the AI is speaking. Interrupt-by-voice requires at least \
                        two recognized words (intentional, to avoid false triggers on coughs and passing cars).
                        """),
                    .heading("Voice mode isn't interrupting on my voice"),
                    .text("""
                        Four gates have to pass at once: a 600ms grace after the AI starts, 300ms of sustained voice, ≥2 new recognized words, and those words can't look like an echo of what the AI just said. If you're on phone speaker, AEC is weaker \
                        and gate 4 sometimes blocks real interrupts. Use AirPods, or tap the mic button to force-interrupt. \
                        Unless the AI is already giving the crisis or emergency reply, a message about self-harm, an injury or an emergency symptom is never blocked as an echo: it interrupts the AI and gets that reply.
                        """),
                    .heading("Voice mode finalized my turn too early / won't finalize"),
                    .text("While listening, tap the paper-plane Send now button in the voice pill to force-commit whatever transcript was captured. If it never fires and the recognizer seems stuck, end and restart voice."),
                    .heading("The AI said it doesn't have data it should have"),
                    .text("""
                        The Fact Catalog covers sessions, walks, training load, profile, recent sleep, and recovery/HRV trends over any window up to a year (\"am I improving?\" works from your archive, no strap needed). If the AI still says \"I don't \
                        have that\" for a trend question, regenerate or switch models. Specific-session questions (\"April 21\") should work on any connected model.
                        """),
                    .heading("Costs are higher than expected"),
                    .text("Check your provider's dashboard for actual usage. With tool use each message sends only what the model asks for, but tool results still count against your tokens. Switching models breaks prompt caching until the new model's cache warms.")
                ]
            ),
            HelpArticle(
                id: "ai-navigation",
                title: "Asking the AI to Navigate",
                icon: "location.north.line.fill",
                summary: "\"Lead me back to where I parked\" / \"navigate home\" / \"nearest hospital\"",
                sections: [
                    .text("The AI can route you to a destination using Apple Maps. It builds a walking route from your current position and answers follow-up questions (\"what's next\", \"how far now\", \"am I there yet\") against your live position with no network round-trip."),
                    .heading("What you can ask"),
                    .bullets([
                        "\"Lead me back to where I started\" — routes to the start of the Get Me Back trail you have running. Flo can tell you where a recent workout or saved trail started, but routes back only to an active trail's start",
                        "\"Navigate me home\" / \"route me back home\" — uses the home address from Settings → Biometrics",
                        "\"Where's the nearest hospital\" / \"closest medical\" — finds the nearest hospital with Apple Maps. If you say you're hurt or need urgent help, Flo first tells you to call your local emergency number",
                        "\"Find me a parking lot\" / \"where's the nearest park\"",
                        "\"Walk me to Lakeside Park trailhead\" — types the address and the AI forward-geocodes it"
                    ]),
                    .heading("During the route"),
                    .text("\"What's next?\" → upcoming turn instruction + distance. \"How far now?\" → total remaining. \"Am I there yet?\" → flips true within 25 m of destination. \"Never mind\" / \"cancel that\" → drops the route."),
                    .note("Set your home address in Settings → Biometrics → Home Address before the AI can route you home."),
                    .warning("Routing is an aid, not a substitute for proper navigation. In poor weather, dense canopy, or urban canyons GPS accuracy degrades — the AI still answers but the directions may be off by tens of meters. For real emergencies, call your local emergency number.")
                ]
            ),
            HelpArticle(
                id: "ai-where-am-i",
                title: "Asking Where You Are",
                icon: "mappin.and.ellipse",
                summary: "Instant answers to \"what street am I on\" during a workout",
                sections: [
                    .text("""
                        During a workout, ask \"where am I\", \"what street am I on\", or \"which way am I going\" — the AI answers instantly from the address the app keeps up to date: the current road, locality, state, country, \
                        the nearest cross street + intersection (\"Maple Ave near Oak St\"), heading (cardinal + degrees), speed, and GPS accuracy. Outside a workout Flo doesn't share your location, so it says it can't; \
                        start a workout, or tell it where you are.
                        """),
                    .heading("How fresh is the answer"),
                    .text("""
                        The address refreshes every 25 m of movement or 60 s, whichever comes first — the same throttle as the live coach context. Flo answers only from an address less than 5 minutes old; if the last one is \
                        older, it says it doesn't have your location yet.
                        """),
                    .heading("If GPS can't resolve your address"),
                    .text("In deep wilderness, water, or a brand-new road the geocoder may return nothing. Tell the AI verbally: \"I'm at the corner of Elm Pkwy and Hill Rd\" — it forward-geocodes and uses your stated location for subsequent questions.")
                ]
            )
        ]
    )

    // MARK: Get Me Back (offline navigation)

    @MainActor static let getMeBack = HelpCategory(
        id: "get-me-back",
        title: "Get Me Back",
        icon: "location.north.line.fill",
        color: AppTheme.primary,
        articles: [
            HelpArticle(
                id: "gmb-overview",
                title: "What Get Me Back Does",
                icon: "mappin.circle.fill",
                summary: "Drop a pin where you start, follow the compass arrow back. Offline.",
                sections: [
                    .text("""
                        Get Me Back is an offline breadcrumb-and-arrow trail recovery tool. You engage it at the trailhead (or wherever you want to set an anchor); the app drops a pin at your first usable GPS fix and quietly captures additional fixes as you \
                        move. Later, if you want to come back, you tap Open and a compass arrow on the screen physically points toward the origin. Hold the phone flat, rotate your body until the arrow points up the screen, walk that direction.
                        """),
                    .heading("Where to find it"),
                    .text("Fitness tab → \"Get Me Back\" card. First-time use shows a one-time disclaimer; tap \"I understand — engage\" to drop your pin."),
                    .heading("How accurate is it"),
                    .text("Honest about it. The arrow has four states based on your GPS horizontal accuracy:"),
                    .keyValue([
                        (label: "Strong (under 10 m)", value: "Crisp arrow, full opacity. Trust the heading."),
                        (label: "OK (10-30 m)", value: "Slightly faded. Reasonable to follow."),
                        (label: "Poor (30-100 m)", value: "Visibly fuzzy + softened outline. Take the direction with a grain of salt — interpret it as \"that general way\"."),
                        (label: "Waiting (over 100 m)", value: "Arrow disappears entirely. \"Wait for a better fix\" — pointing you in a wrong direction is worse than not pointing you at all.")
                    ]),
                    .warning("""
                        This is an aid to your awareness, not a replacement for proper navigation, search-and-rescue, or local emergency services. GPS varies (canopy, canyons, weather). In a real emergency call your local emergency number, or use iOS \
                        Emergency SOS (press and hold the side button + a volume button). On iPhone 14 or later, Emergency SOS via satellite may work where there's no cellular or Wi-Fi coverage, in supported countries and regions \
                        and with a clear view of the sky.
                        """)
                ]
            ),
            HelpArticle(
                id: "gmb-actions",
                title: "Buttons and Actions",
                icon: "square.grid.2x2",
                summary: "Talk to AI, SOS, Clear, brightness slider",
                sections: [
                    .heading("Talk to AI"),
                    .text("""
                        Starts a voice conversation with Flo without leaving this screen. Because the AI sees the active trail, you can ask things like \"how far back is the trailhead?\", \"should I turn around now?\", \"what direction is home?\", \
                        \"I'm getting tired, where can I rest?\". Flo needs a network connection unless Apple Intelligence is answering, and routes and place lookups always need one. The offline arrow keeps working either way.
                        """),
                    .heading("SOS"),
                    .text("""
                        Confirmation alert with two paths: Cancel, or Call emergency services, which dials the emergency number of the country you're in directly. \
                        When Emuqu can't tell which country that is (no location fix, or no connection to look it up), it dials 112, or 911 if your phone's region uses 911; \
                        every mobile phone routes both to local emergency services. The alert shows that number (and 112 where it differs) and how to trigger Emergency SOS \
                        with the side button. On iPhone 14 or later, Emergency SOS via satellite may work where there's no cellular or Wi-Fi coverage, in supported countries and regions and with a clear view of the sky.
                        """),
                    .heading("Clear"),
                    .text("Three-way alert: Keep going / End and save / Discard. \"End and save\" keeps the trail in your trail history, where Flo can look up where it started. \"Discard\" deletes it permanently."),
                    .heading("Brightness slider"),
                    .text("Hidden behind the sliders icon. Drag down to dim the screen and save battery in the dark; the change reverts when you leave the view so we don't permanently mess with your phone.")
                ]
            ),
            HelpArticle(
                id: "gmb-history",
                title: "Your Trail History",
                icon: "tray.full",
                summary: "Up to 50 archived trails — including every workout's start point",
                sections: [
                    .text("""
                        Every GPS-bearing workout (Walk, Run, Bike, Trail Run, etc.) automatically archives its track as a breadcrumb trail when it ends — labelled \"Run on Apr 29, 2026 at 8:13 AM\" and so on. Plus any Get Me Back trails you explicitly archive \
                        via the End-and-save button. Up to 50 trails are kept, newest first.
                        """),
                    .heading("Why this matters"),
                    .text("""
                        You can ask Flo \"where did my morning run start?\" and it finds the workout's start in the archive, even if you never engaged Get Me Back. Flo routes you back only to the start of an active \
                        Get Me Back trail, so for directions back to where you parked, engage Get Me Back before you set off.
                        """)
                ]
            )
        ]
    )

    // MARK: Your Data

    @MainActor static let yourData = HelpCategory(
        id: "your-data",
        title: "Your Data",
        icon: "lock.shield.fill",
        color: AppTheme.primaryDark,
        articles: [
            HelpArticle(
                id: "data-safety",
                title: "How Your Data Is Protected",
                icon: "checkmark.shield.fill",
                summary: "Multiple layers of backup and the hybrid recording safety net",
                sections: [
                    .text("Your HRV data is protected by several independent safety layers. When your strap also records to its own memory, a reading survives even an app crash, a Bluetooth drop and a phone restart together."),
                    .heading("Safety Layers"),
                    .steps([
                        "Strap memory — In Both (the default) or Internal capture mode, an H10 also records to its own memory, which survives everything except a flat strap battery. A Verity Sense records to its memory only in Internal mode.",
                        "Bluetooth streaming — Real-time capture to your iPhone in Streaming and Both modes, independent of the strap's memory.",
                        "Incremental Raw Backup — Every minute during recording, plus immediately on Bluetooth reconnection (copied to iCloud every 5 minutes when sync is on).",
                        "Session Archive — All completed sessions stored with SHA256 integrity verification.",
                        "iCloud Sync — Optional. Once you turn it on, every save syncs, encrypted, to your private iCloud and your other devices. Deletes sync too."
                    ]),
                    .heading("Privacy"),
                    .bullets([
                        "Your data is stored on this device. Optional iCloud sync between your devices is encrypted on your iPhone first; readings from Apple Health or your iPhone's motion sensor are never uploaded to iCloud, but scores Emuqu computes from them are",
                        """
                        A cloud AI model you set up for Flo receives what its data-sharing notice lists, Apple Health readings included, once you accept that notice. \
                        When Apple Intelligence answers, it stays on your iPhone. A place or directions lookup still sends your position to Apple Maps or OpenStreetMap
                        """,
                        "iCloud sync goes to YOUR private CloudKit container — no third-party servers",
                        "No analytics SDKs, no advertising frameworks, no tracking of any kind",
                        "Deleting the app deletes the data stored in it, raw RR backups included — iCloud sync or an export keeps it",
                        "You can export all data anytime from Settings → iCloud & Data",
                        "Apple Health export writes Emuqu's own readings into Apple Health (HRV, heart rate, resting heart rate from overnight readings, fill-in sleep, and the workouts it records), never copies of data it read from Apple Health"
                    ]),
                    .note("""
                        Deleting the app removes its data from this device, including the raw backups. To keep your sessions across a reinstall, turn iCloud sync on or export your data from Settings → iCloud & Data first. \
                        A few items stay in your iPhone's Keychain after the app is deleted: AI API keys you added, the key that encrypts iCloud sync, and your free-trial record. \
                        Settings → Advanced Data Controls → Delete All My Data removes the API keys too.
                        """)
                ]
            ),
            HelpArticle(
                id: "recovering-data",
                title: "Recovering Lost Data",
                icon: "arrow.counterclockwise.circle.fill",
                summary: "What to do when something goes wrong",
                sections: [
                    .text("Several recovery paths exist depending on what happened."),
                    .heading("App Was Killed During Recording"),
                    .text("""
                        With the strap connected, go to Settings → iCloud & Data → Recover RR from Strap. This downloads the recording kept in the strap's memory: from an H10 in Both or Internal capture mode, or a Verity Sense in Internal mode. \
                        A streaming-only reading leaves nothing on the strap to recover.
                        """),
                    .heading("Session Missing from History"),
                    .text("""
                        Go to Settings → iCloud & Data → Recover Lost Sessions. This scans the raw backup directory for sessions that have backup files but aren't in the main archive. Tap "Recover All" to restore them, or tap Edit to take \
                        the ones you don't want off the list; their backup files stay on the device.
                        """),
                    .heading("Accidentally Deleted a Session"),
                    .text("Go to Settings → iCloud & Data → Trash. Deleted sessions are kept for 90 days and can be restored with a single tap."),
                    .heading("Device Has Stored Data"),
                    .text("""
                        When you connect a device that still holds data from an earlier session, a card appears on the Record tab: "Data Found on [Device Name]". Tap "Recover Data" to download and analyze it, or \
                        "Delete from [Device Name]" to delete it from the device after you confirm. Emuqu hasn't saved that recording, so this deletes the only copy.
                        """),
                    .tip("If a fetch from the device fails, the data is still safe on the device. You can retry as many times as needed — the app uses a 5-attempt retry with reconnection between attempts.")
                ]
            ),
            HelpArticle(
                id: "icloud-sync",
                title: "iCloud Sync",
                icon: "icloud.fill",
                summary: "How optional sync works across your devices",
                sections: [
                    .text("Once you turn it on, iCloud sync uses Apple's CloudKit to sync your sessions between your own devices through your private Apple ID. No account setup, no third-party servers — just your Apple ID."),
                    .heading("How It Works"),
                    .bullets([
                        "Sessions upload automatically after every save — overnight, quick, import, restore, reanalyze",
                        "Deletes propagate across devices — delete on one, gone on all",
                        "A full sync when you open the app or return to it, unless one ran in the last 10 minutes (30 minutes at launch)",
                        "Session data is ZLIB compressed before upload (~80-90% size reduction)",
                        "Sync status in Settings → iCloud & Data: Up to date; Syncing… while a sync runs or a save waits to upload; how many sessions wait to retry after an upload failed; a note when your history on this iPhone can't be read yet; or the error, with the last sync time"
                    ]),
                    .heading("Off by Default"),
                    .text("iCloud sync is off until you turn it on, during onboarding or in Settings. Turning it off stops future syncs but doesn't delete already-synced data from iCloud."),
                    .text("""
                        iCloud sync stays with the iCloud account you turned it on for. If this device is signed into a different account, or Emuqu's data in iCloud is deleted (by Delete All My Data on any of your devices, or in iCloud \
                        settings), sync turns itself off without uploading anything, and Settings → iCloud & Data says why. Your sessions stay on this device. Turn iCloud Sync on again to back up to the account you're signed into now.
                        """),
                    .note("""
                        iCloud sync covers session data (HRV analysis, scores, metadata and the session's RR intervals), encrypted on your iPhone before upload. Readings from Apple Health (sleep, vitals, VO2max, workouts from Apple Health, \
                        Apple Watch heart rate, and birthday, sex and weight filled from Health), your iPhone's steps, cadence, step-counted distance and barometer readings, and the zones, max heart rate and calories \
                        worked out from a birthday or weight filled from Health are never uploaded; scores and load Emuqu computes from them are. Each device reads Apple Health itself and keeps the readings it took. \
                        Your settings are backed up to iCloud too, \
                        encrypted the same way; on another device, restore them from Settings → iCloud & Data → Restore Settings from iCloud. During a recording, its raw RR backup also uploads this way every 5 minutes. \
                        Another device can open your synced data only if both have iCloud Keychain turned on.
                        """)
                ]
            ),
            HelpArticle(
                id: "using-tags",
                title: "Using Tags",
                icon: "tag.fill",
                summary: "Organize sessions with system and custom tags for pattern analysis",
                sections: [
                    .text("Tags help you categorize your sessions so you can spot patterns — like how alcohol affects your recovery, or whether travel throws off your HRV."),
                    .heading("14 Built-In System Tags"),
                    .bullets([
                        "Morning — Auto-added when a recording ends between 4-10 AM",
                        "Post-Exercise — Tag after training sessions",
                        "Recovery — For dedicated recovery readings",
                        "Evening — Evening wind-down readings",
                        "Pre-Sleep — Readings taken just before bed",
                        "Stressed — When you're feeling stressed",
                        "Relaxed — Calm, rested state",
                        "Alcohol — Had drinks the night before",
                        "Poor Sleep — Rough night",
                        "Travel — Jet lag, different time zones",
                        "Late Meal — Ate late the night before",
                        "Caffeine — High caffeine intake",
                        "Illness — Feeling sick",
                        "Menstrual — Menstrual cycle tracking"
                    ]),
                    .heading("Custom Tags"),
                    .text("Create your own tags in Settings → Tags. Pick a name and one of 12 colors. Custom tags appear alongside system tags in the tag picker."),
                    .heading("Using Tags Effectively"),
                    .bullets([
                        "Add tags before or after recording on the Record tab",
                        "Edit tags later: in History, swipe right on a session and tap Edit Tags to open it",
                        "Filter History by a built-in tag, or type a custom tag's name in History's search",
                        "In Trends, filter to Morning, Post-Exercise, Recovery or Evening to compare those readings with the rest",
                        "Tags also appear in the Probable Causes section of your analysis summary — the app cross-references your tags with your metrics to identify what's driving your scores"
                    ]),
                    .tip("Consistent tagging over weeks reveals powerful patterns. Tag the factors you want to understand — alcohol, travel, poor sleep — then check Trends to see their impact on your HRV.")
                ]
            ),
            HelpArticle(
                id: "import-export",
                title: "Import & Export",
                icon: "square.and.arrow.up.on.square.fill",
                summary: "Move data in and out of Emuqu",
                sections: [
                    .heading("Importing Data"),
                    .text("Go to Settings → iCloud & Data → Import RR Data to bring in data from other apps and devices."),
                    .keyValue([
                        (label: "CSV", value: "Comma-separated RR intervals — auto-detects ms vs seconds"),
                        (label: "JSON", value: "Array of RR interval values"),
                        (label: "TXT", value: "Plain text — one interval per line"),
                        (label: "Kubios", value: "Export files from Kubios HRV software"),
                        (label: "EliteHRV", value: "Summary CSV with pre-computed metrics (batch import)")
                    ]),
                    .note("Imported data needs at least 60 RR intervals, and no more than a quarter of them may fall outside 300–2000 ms. The app auto-detects the format and converts seconds to milliseconds if needed."),
                    .divider,
                    .heading("Exporting Data"),
                    .text("Go to Settings → iCloud & Data → Export Data."),
                    .keyValue([
                        (label: "RR Intervals (CSV)", value: "Raw beat-by-beat data with timestamps"),
                        (label: "Summary (CSV)", value: "Session date, type, score, RMSSD, tags, notes"),
                        (label: "All Sessions (JSON)", value: "Complete session data including analysis results")
                    ]),
                    .heading("PDF Reports"),
                    .text("""
                        On the morning results screen, tap \"Export PDF\" and choose the sections. Emuqu builds a PDF report covering metrics, visualizations (HR chart, Poincaré plot, PSD, tachogram) and the analysis summary, \
                        and opens the share sheet to save or send it. With Mail set up, \"Email Report\" attaches the same report to a new email.
                        """)
                ]
            )
        ]
    )

    // MARK: Personalization

    @MainActor static let personalization = HelpCategory(
        id: "personalization",
        title: "Personalization",
        icon: "paintbrush.fill",
        color: AppTheme.primary,
        articles: [
            HelpArticle(
                id: "language-settings",
                title: "Language",
                icon: "globe",
                summary: "Switch the app to any of 17 supported languages",
                sections: [
                    .text("Emuqu supports 17 languages. You can switch at any time. Most of the app updates right away; a few labels, and the permission prompts iOS shows, change the next time you open the app."),
                    .heading("Changing Language"),
                    .steps([
                        "Go to Settings → Language.",
                        "Tap the language you want.",
                        "Most of the app switches right away. Close and reopen Emuqu to switch the rest."
                    ]),
                    .heading("Supported Languages"),
                    .bullets([
                        "English, Spanish, French, German, Italian, Dutch, Portuguese (Brazil), Russian",
                        "Japanese, Korean, Chinese (Simplified), Arabic",
                        "Danish, Norwegian Bokmål, Swedish, Finnish, Icelandic"
                    ])
                ]
            ),
            HelpArticle(
                id: "color-themes",
                title: "Color Theme",
                icon: "paintpalette.fill",
                summary: "Choose from six accent color themes",
                sections: [
                    .text("Customize the look of the entire app with one of six color themes."),
                    .heading("Changing Your Theme"),
                    .steps([
                        "Go to Settings → Appearance → Color Theme.",
                        "Tap a color swatch to use it.",
                        "The change applies everywhere — dashboard, charts, buttons and gradients."
                    ]),
                    .heading("Available Themes"),
                    .keyValue([
                        (label: "Blue", value: "Default — calm and clinical"),
                        (label: "Teal", value: "Cool and fresh"),
                        (label: "Indigo", value: "Deep and focused"),
                        (label: "Purple", value: "Rich and distinctive"),
                        (label: "Rose", value: "Warm and soft"),
                        (label: "Orange", value: "Bold and energetic")
                    ]),
                    .text("Each theme has optimized light and dark mode variants with proper contrast ratios. With iCloud sync on, your choice is backed up with your settings and can be restored on another device from Settings → iCloud & Data.")
                ]
            ),
            HelpArticle(
                id: "lifetime-purchase",
                title: "Subscription or Lifetime",
                icon: "star.fill",
                summary: "Subscribe monthly or pay once to unlock every feature",
                sections: [
                    .text("Emuqu unlocks two ways: a monthly subscription whose first month is free, or a lifetime unlock you pay for once. Both include everything."),
                    .heading("What's Included"),
                    .bullets([
                        "Full access to every feature in the app",
                        "Unlimited recordings and history",
                        "All analysis tiers, training load integration, and trend analysis",
                        "Optional iCloud sync between your devices (off until you turn it on)"
                    ]),
                    .heading("Free Month"),
                    .text("""
                        New subscribers get the first month free. You agree to the subscription when the free month starts, \
                        and the App Store charges the monthly price when it ends unless you cancel at least 24 hours before. \
                        Your recovery score shows from the first night, and a month is long enough for the baseline behind it to settle. \
                        If you started the earlier 30-day free trial, it runs to its end and never charges you.
                        """),
                    .heading("Cancelling"),
                    .text("""
                        Cancel any time in the Settings app under your name → Subscriptions, or from Manage Subscription on Emuqu's purchase screen. \
                        When the subscription ends, the app locks until you subscribe again or buy the lifetime unlock. Everything you recorded is kept.
                        """),
                    .heading("Restoring Your Purchase"),
                    .text("If you reinstall the app or switch devices, go to Settings and tap \"Restore Purchases\". Your purchase is tied to your Apple ID and can be restored on any device signed into the same account."),
                    .note("Your purchase is a standard App Store transaction managed entirely by Apple. Emuqu never sees your payment information.")
                ]
            )
        ]
    )

    // MARK: App Navigation

    static let appNavigation = HelpCategory(
        id: "app-navigation",
        title: "App Navigation",
        icon: "rectangle.grid.1x2.fill",
        color: AppTheme.mist,
        articles: [
            HelpArticle(
                id: "dashboard-guide",
                title: "Your Dashboard",
                icon: "heart.text.square.fill",
                summary: "Understanding the daily recovery dashboard",
                sections: [
                    .text("The Dashboard is your daily starting point: this morning's score, what it means, and a tap into every part of it."),
                    .heading("Recovery Score Ring"),
                    .text("The large circular gauge (0-100) is your composite recovery score. It uses ln(RMSSD) z-score normalization against your personal 60-night baseline and picks the best available scoring tier (HRV-only, HRV + Sleep at 70/30, or HRV + Sleep + Vitals at 60/25/15)."),
                    .keyValue([
                        (label: "90-100 · Excellent", value: "Score well above your usual range"),
                        (label: "75-89 · Good", value: "Score above your usual range"),
                        (label: "60-74 · Fair", value: "Score in your normal range — the most common"),
                        (label: "45-59 · Pay attention", value: "Score below your usual range — an easy day is worth considering"),
                        (label: "30-44 · Low", value: "Score well below your usual range"),
                        (label: "0-29 · Very low", value: "Score far below your usual range — worth looking at sleep, illness and recent load")
                    ]),
                    .text("""
                        Tap the ring to open this morning's Recovery Report. Touch and hold the ring to share a recovery card, re-analyze, or copy the data. \
                        From the first night the ring shows your score; until your 14th night a small marker beside the verdict shows how far your baseline has come.
                        """),
                    .heading("Today's Loop"),
                    .text("The card under the ring says in one sentence what today's score means. When a workout or the time of day has moved your readiness since the morning, it says that instead, and tapping it opens the readiness breakdown."),
                    .heading("How You Feel"),
                    .text("The feeling chip records how you feel this morning. Tap it to set or change your answer; Trends and Flo use the same answer."),
                    .heading("Metric Chips"),
                    .bullets([
                        "HRV — last night's RMSSD. Tap for the HRV detail with trends and nervous system analysis.",
                        "Sleep — last night's sleep. Tap for stages and timing, with controls to adjust the night.",
                        "Vitals — overnight breathing rate, wrist temperature and blood oxygen against your baseline. Tap for the vitals detail.",
                        "Load — today's training load. Tap for the Load & Trajectory page. Hidden when the Fitness tab is hidden or training load is paused."
                    ]),
                    .heading("Recent"),
                    .text("A strip of your recent days. Tap a day to open its report, or today's empty day to start a reading. View all opens History."),
                    .heading("Before Your First Reading"),
                    .text("With no readings yet, the Dashboard shows a Get started checklist instead: pair your strap, connect Apple Health, and take your first reading. The Take your first reading button opens the Record tab. No strap yet? Explore with sample data."),
                    .heading("Top of the Screen"),
                    .bullets([
                        "Bell button — Notification settings",
                        "✨ button — One-tap questions to Flo about today (while Flo is on)",
                        "Paper-plane button — Send a recovery, daily or workout report as a PDF by email, or through the share sheet when Mail isn't set up"
                    ]),
                    .tip("Pull down to refresh. The dashboard also updates automatically when you record a new session or when Apple Health provides new sleep data.")
                ]
            ),
            HelpArticle(
                id: "history-guide",
                title: "Browsing History",
                icon: "list.bullet.rectangle.fill",
                summary: "Search, filter, and manage all your past sessions",
                sections: [
                    .text("History (Dashboard → Recent → View all) shows all your recorded sessions, organized chronologically and grouped by time period (Today, Yesterday, This Week, Last Week, then by month)."),
                    .heading("Filtering"),
                    .bullets([
                        "Session Type — Filter by All, Extended, Naps, Quick, or Breathe",
                        "Tags — Tap a built-in tag to show the sessions that carry it; to find a custom tag, type its name in Search",
                        "Search — Type to search by date, tag name, or notes"
                    ]),
                    .heading("Session List"),
                    .text("Sessions are paginated (10 at a time) for fast loading. Scroll to the bottom to load more. Each row shows the session type icon, time, tags, RMSSD, and recovery score with color coding."),
                    .heading("Actions"),
                    .bullets([
                        "Tap a session — Opens the full Recovery Report with all metrics, charts, and analysis",
                        "Swipe left — Delete the session (kept in the Trash for 90 days; with iCloud sync on, the deletion syncs too)",
                        "Swipe right — Edit Tags opens the session, where you can change its tags and notes",
                        "Long-press — \"Ask Flo about this session\" opens Flo and asks about the session, with its date, score and RMSSD (while Flo is on)"
                    ]),
                    .tip("Each row shows the recovery score with a colored bar. Open the session to see the components (HRV, Sleep, Vitals) behind it.")
                ]
            ),
            HelpArticle(
                id: "trends-guide",
                title: "Tracking Trends",
                icon: "chart.line.uptrend.xyaxis",
                summary: "Long-term pattern analysis across your sessions",
                sections: [
                    .text("Trends (More → Trends) reveals patterns across multiple sessions, helping you understand what drives your recovery over time."),
                    .heading("History Calendar"),
                    .text("A month calendar at the bottom carries two signals for each day: the cell's fill shows that day's training load, and a small dot in its corner shows your 1–5 morning feeling. Tap a day to open its readings."),
                    .heading("Period Selector"),
                    .text("Choose your analysis window: 7, 14, 30 or 90 days, or All."),
                    .heading("Trend Chart"),
                    .text("""
                        The main chart shows one metric over time, from overnight readings only. Use the tabs to switch between Recovery, RMSSD, SDNN, Mean HR, Balance (LF/HF), HF Power and Stress. \
                        Each reading is a dot, amber when it falls outside your normal range; the solid line is a 7-reading rolling average, and the shaded band is your 60-day mean ±1 SD. Drag across the chart to compare any reading with your baseline.
                        """),
                    .heading("Statistics Grid"),
                    .text("Below the chart, four cards show your averages for the period: Recovery, RMSSD, heart complexity (DFA α1) and the Stress index. Each says how many readings it covers and, where a baseline exists, how far the average sits from it."),
                    .heading("Tag Filtering"),
                    .text("Filter to the readings that carry one tag: Morning, Post-Exercise, Recovery or Evening. Useful for comparing, say, post-exercise readings with the rest."),
                    .heading("Insights"),
                    .text("A few lines about the metric you're viewing: whether it's rising, falling or stable over the period (that call needs at least 4 readings), how much it varies, and how many readings fall well outside your typical range."),
                    .note("You need at least 3 readings in the current view to see insights, and at least 4 for a direction (rising, falling or stable). The more data you have, the more meaningful the patterns become.")
                ]
            ),
            HelpArticle(
                id: "breathing-guide",
                title: "Breathing Mandala",
                icon: "wind",
                summary: "Coherent breathing during quick readings",
                sections: [
                    .text("During Quick Readings, a breathing mandala visual guides you through slow paced breathing — a pattern shown to increase the size of the heart-rate oscillation during the reading."),
                    .heading("How It Works"),
                    .text("""
                        The mandala follows a 5.5 breaths-per-minute pattern (approximately 11-second cycles), close to the \"resonance frequency\" at which respiratory sinus arrhythmia is largest for most people. \
                        The exact rate is individual — roughly 4.5 to 6.5 breaths per minute — so 5.5 is a good default rather than your personal optimum.
                        """),
                    .note("""
                        Which numbers actually move, and why it surprises people. Slow breathing genuinely enlarges the heart-rate oscillation, so RMSSD, SDNN and total power all rise. HF POWER USUALLY FALLS. That is not a fault: HF is defined as \
                        0.15–0.40 Hz, which is 9–24 breaths per minute, and 5.5 breaths per minute is 0.09 Hz — below the HF floor and inside LF (0.04–0.15 Hz). So the enlarged oscillation moves OUT of HF and into LF, and LF/HF rises. A higher \
                        LF/HF during a paced reading says nothing about stress; it is the arithmetic of where the peak sits.
                        """),
                    .heading("Voice Guide"),
                    .text("Toggle the voice guide on or off during recording. When enabled, spoken cues (\"Breathe in\" / \"Breathe out\") are synced to the visual animation."),
                    .heading("Why It Matters"),
                    .bullets([
                        "Paced breathing genuinely enlarges the beat-to-beat oscillation, so the RMSSD is real, not inflated — but see the note above on which band it lands in",
                        "Controlled breathing during a reading gives a more stable, reproducible measurement",
                        "The mandala is optional — you can ignore it and breathe naturally"
                    ]),
                    .tip("For the most consistent baseline, choose one approach and stick with it — either always use the mandala or always breathe naturally. Mixing approaches adds variability that makes day-to-day comparison harder.")
                ]
            )
        ]
    )
}
