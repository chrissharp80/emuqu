# Emuqu: An Assistant That Has to Match Your Data

**Keeping an AI coach to measured facts, and out of the doctor's office**

Technical White Paper, short edition • v2.1 • 31 December 2026

Chris Sharp

This edition says what the methods do, why, and how they were tested. The word lists, limits and pseudocode are not included. Emuqu is a consumer wellness app, not a medical device.

---

## What we found

- **A model will misread your data and sound sure about it.** In this app's own logs, one said 72 bpm out loud while the live heart rate was 91.
- **Emuqu checks the number before you hear it.** When Flo gets one of 11 current measurements wrong in English, the app replaces it.
- **Emergencies and self-harm never reach an AI company.** They get a fixed reply on the phone, in all 17 languages.
- **The medical line is in the code, not the prompt.** In testing, 200 of 200 copies of a prohibited sentence were rewritten and 100 of 100 clean ones were left alone.

## The problem

Flo is the coach inside Emuqu. You can ask it about your sleep, your recovery or the run you are on. It works with Apple's on-device model or with your own key for Claude, ChatGPT, Gemini, Grok or DeepSeek.

Language models are good at sounding right. In this app's own logs, one quoted a training balance anywhere from −9 to −29 over a few turns while the dashboard showed one steady number. Another said 72 bpm out loud while the live heart rate was 91.

A health app has a second problem. A model will happily tell you what condition you might have. Emuqu cannot know that, so it must not say it, in any of its 17 languages. And someone who types that they are in danger needs help right away, not a chat.

Telling the model to behave is not enough. Instructions can be ignored, cut off or talked around. So the rules are in the app, not in the prompt.

## What Emuqu does

**1. The model asks for facts. It does not remember them.** Everything Flo can know about you is a named fact with a type and a source. When something is missing, the answer says so and says why, so the model has no blank to fill.

**2. Numbers are checked before you hear them.** When Flo states one of your current numbers, the app compares it with the real one. That includes numbers written as words, because that is how a voice says them. A wrong number is replaced, and Flo is told about it.

**3. You outrank the dashboard.** If you say a number is out of date, the old one is taken out of what the model sees. It is not left in with a note to ignore it.

**4. The medical line is drawn in code, three times.** One shared list covers 29 ideas in 17 languages. It is used on what you ask, on what Flo says before it is shown or spoken, and on the app's own text when the app is built.

**5. Emergencies never reach the model.** A message about self-harm, an emergency or an injury gets a fixed reply on the phone. Nothing is sent to any AI company.

**6. Big actions wait for a yes.** Flo does not delete anything, or save a number you did not give it, until you say yes in your next message.

## How it was tested

These are software controls, so they are tested as software. The unit tests include:

- 200 copies of a prohibited sentence, all rewritten, and 100 clean ones left exactly as they were.
- A sentence suggesting a heart condition, stopped in all 16 languages other than English.
- The self-harm reply, checked in every language.
- Destructive actions that must wait for a clear yes, including "yes, maybe later," which does not count.

The build also plants violations on purpose and fails if they are not caught.

## What is not claimed

- No detection rate on real conversations is claimed.
- The medical check works on words. A careful rewording can get past it.
- The number check covers what is true now, for 11 measurements, in English. Averages, older nights and other languages are not corrected.
- Being strict has a cost. Flo sometimes steers away from a sentence that was fine.
- In chat, a wrong number can be on screen for a moment before it is corrected.

## Dates

The full edition was first published on 8 October 2026. It gives a dated record for each method and is kept by the author.
