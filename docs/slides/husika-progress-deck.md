# Husika TTS — Progress Update (slide content for Claude Design)

## Brief for the slide designer

- **Audience:** ICPAC and GIZ / PRBP partners, a mix of technical and non-technical people.
- **Format:** 10 slides. The slides support a live demo in the Husika TTS web app, so keep them light: few words, large type, one idea per slide.
- **Tone:** honest progress update. The results are early and not yet checked by native speakers.
- **Visuals:** a simple diagram on slide 3, one comparison table on slide 5, one small bar chart on slide 8. Demo slides (6, 7) should look clearly different, e.g. a full-bleed colour with a "Live demo" label. Use an earthy palette that suits the drylands.
- **Branding:** the title and closing slides carry the logo bar: EU ("Co-funded by the European Union"), German Cooperation / BMZ, GIZ, IGAD, ICPAC, Speedykom.
- **Notes:** text under "Notes" goes in the speaker notes, not on the slide.

---

## Slide 1 — Title

**Husika TTS**
Giving early warnings a voice in the languages of the Karamoja Cluster

Progress update · November 2026 · Speedykom for ICPAC

*Logo bar: EU · BMZ · GIZ · IGAD · ICPAC · Speedykom*

---

## Slide 2 — Agenda

1. What we have built so far
2. **Fine-tuning for low-resource languages**: Karamojong, Pokot, Toposa, Turkana (live demo)
3. Mobile TTS engine
4. Benchmarking conclusions
5. Discussion: next steps

> Notes: Most of the time goes to part 2.

---

## Slide 3 — What we have built

**Cloud TTS engine.** Alert text plus a language code go in, spoken audio comes out. The engine picks the best voice for each language and falls back to another one if that voice is unavailable.
- Piper voices: English, French, Swahili, Arabic
- Meta MMS voices: Amharic, Somali, Oromo, Tigrinya, Luganda, Kinyarwanda, Kirundi, Nuer, Dinka
- **Our own fine-tuned voices: Karamojong, Pokot, Toposa, Turkana**

**Mobile TTS engine.** An Android app that uses cloud voices when online and on-device voices when offline.

*Diagram: Alert text → Husika TTS → engine router → spoken audio*

> Notes: The web app also has ratings and comments, and a set of 5 test warnings per language (flash flood, forecast, drought advice, call to action, all-clear) for review sessions.

---

## Slide 4 — Fine-tuning: our approach

**The problem:** these four languages have no usable voice and only 3 to 5 hours of recordings each.

**Our approach:** start from a related language instead of from scratch.
1. Use Meta's Karamojong voice as the base (Karamojong, Toposa and Turkana are close relatives).
2. Add the sounds each language needs (*ng → ŋ, sh → ʃ, th → θ*).
3. Fine-tune on our recordings.
4. Compare variants: one vs. several speakers, base language, training settings, data source.

> Notes: Training from scratch would need tens of hours of clean audio.

---

## Slide 5 — Experiments and results

| Language | What we compared | Result so far |
|---|---|---|
| **Karamojong** | Model trained on our own dataset vs. a fine-tune of Meta's voice on one speaker (K05) | Fine-tune is the stronger direction. Cleaning the audio helped a lot. |
| **Pokot** | Karamojong base vs. Kupsabiny base; 1 vs. 5 speakers | Base language matters little (31% vs. 32% errors). One speaker is clearer than five (38%). |
| **Toposa** | Two training settings ("clear" vs. "natural"); 1 vs. 5 speakers | All three work. Listeners have to choose. |
| **Turkana** | Open dataset (1 speaker, 4 h) vs. our collected recordings (14 speakers, 3.5 h) | Open data scores better (34% vs. 44% errors), but speaks too fast. **Not enough data.** |

**Takeaway:** more hours from a single speaker matter more than any other choice.

> Notes: Error rate = character error rate (CER) from an automatic speech recogniser. Lower is better. Compare the numbers with each other only; slide 8 explains why.

---

## Slide 6 — Live demo: low-resource voices

**Live demo · Husika TTS web app**

Same warning, four languages:
- Karamojong · K05 voice
- Pokot · P1 and P3 (five speakers)
- Toposa · clear vs. natural
- Turkana · open vs. collected

> Notes: Use the workshop test warnings, without digits, because the Turkana models cannot read numbers yet. Play Toposa clear and natural one after the other and ask the room which one they prefer.

---

## Slide 7 — Mobile TTS engine

**Online when possible, offline when needed**

- **Online:** all cloud voices, best quality
- **Offline:** Piper voices run on the phone (English, French, Arabic, Swahili, and a community Tigrinya voice that the cloud engine doesn't have), with eSpeak NG as a fallback
- Cloud-only voices are hidden when the phone has no network
- Each offline voice is downloaded once and then works anywhere

*Live demo: switch the phone to airplane mode and play a warning*

> Notes: The low-resource voices are cloud-only for now. Making them work offline is a candidate next step.

---

## Slide 8 — Benchmarking: what we learned

*Bar chart, Turkana error rate (lower is better):*
Meta Karamojong base voice 10% · real Turkana speakers 18% · our open-data model 34% · our collected-data model 44%

1. **The automatic judge doesn't know these languages.** It understands Karamojong better than real Turkana speakers.
2. **The scores can rank our models against each other, but they are not a quality score.**
3. **Native-speaker listening tests have to decide.** The app and the test warnings are ready for that.

> Notes: Most important slide. The machine prefers the base voice because the base voice speaks Karamojong. Only native speakers can tell us whether our models sound like their language.

---

## Slide 9 — Next steps (discussion)

- **More Turkana data:** more hours per speaker, and sentences with numbers, dates and place names
- **Native-speaker reviews** for all four languages, then one recommended voice per language
- **Speaker consent** before any public release
- **Product:** choose the voice in the app, read numbers aloud, offline low-resource voices on mobile

**Questions for the group:** Who can help with recordings and reviewers? Which language comes first?

---

## Slide 10 — Thank you

**Thank you. Questions and discussion.**

Produced under the Peaceful and Resilient Borderlands Programme (PRBP), implemented by GIZ within the SCIDA III framework in support of IGAD. Co-funded by the European Union and BMZ.

*Logo bar: EU · BMZ · GIZ · IGAD · ICPAC · Speedykom*

<sub>Views expressed are those of the authors only and do not necessarily reflect those of the EU, BMZ, GIZ, IGAD or ICPAC.</sub>
