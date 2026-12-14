# Husika TTS — Workshop Test Warnings

Reference sentences for the TTS review workshop. Reviewers paste a sentence into
the test UI (`/ui`), generate the audio, listen, and rate the pronunciation /
naturalness for that language.

The machine-readable source of these sentences is
[`languages/test_warnings.yaml`](../languages/test_warnings.yaml).

## The 5 scenarios

Each language has the **same 5 messages**, chosen so reviewers exercise a
different dimension of TTS quality every time:

| # | Scenario | Length | Tone | What it stress-tests |
|---|----------|--------|------|----------------------|
| **S1** | Flash-flood alert | Short | Urgent, imperative | Exclamation `!`, short punchy delivery |
| **S2** | Weather forecast | Medium | Neutral, informative | **Digits, date, units (`mm`), `%`, `:`** |
| **S3** | Drought advisory | Long | Calm, instructional | Long multi-clause prosody, commas, a list |
| **S4** | Call-to-action | Medium | Engaging | **Place names** (Turkana, Karamoja), **phone digits**, `?` |
| **S5** | All-clear | Medium | Reassuring, gentle | Soft delivery, plain `.` |

> **Why numbers and place names matter:** this service does **no** text
> normalization — numbers, dates, units and phone digits are sent to the engine
> **verbatim**. S2 and S4 exist partly to reveal how each engine reads things
> like `40`, `70%`, `18 July 2026` and `0800 100 200`. Ask reviewers to note
> these specifically.

## How to run a review

1. Open the test UI, log in, pick the language.
2. Paste the sentence, generate, and listen.
3. Rate 1–5 and leave a comment (pronunciation issues, unnatural pauses,
   mangled numbers, background noise, etc.).
4. Move to the next scenario so each language is covered across all 5.

## Translation confidence

| Badge | Meaning |
|-------|---------|
| ✅ **high** | Reliable translation — test as-is. |
| 🟡 **review** | Best-effort — a native speaker should sanity-check the wording. A bad rating here may reflect the *text*, not the *audio*. |
| 🔴 **unverified** | **No reliable translation available.** The sentence shown is the **English placeholder** — a native speaker MUST translate it before the workshop, or the test is meaningless. |

---

## English `en` ✅ high · piper

- **S1** — Warning! Flash floods are coming. Leave low-lying areas now and move to higher ground.
- **S2** — Weather update for 18 July 2026: expect 40 to 60 mm of rain, temperatures near 32 degrees, and a 70% chance of thunderstorms.
- **S3** — Because the dry season is expected to continue, farmers are advised to save water where they can, plant drought-resistant crops such as sorghum and millet, and keep their livestock close to reliable water points until the rains return.
- **S4** — Do you live near Lake Turkana or along the Karamoja border? Call 0800 100 200 to hear today's warning in your own language.
- **S5** — The heavy rains have now passed, and the rivers are returning to normal. It is safe to go back home. Please stay alert and look after one another.

## French `fr` ✅ high · piper

- **S1** — Alerte ! Des crues soudaines arrivent. Quittez immédiatement les zones basses et gagnez les hauteurs.
- **S2** — Bulletin météo du 18 juillet 2026 : prévoyez 40 à 60 mm de pluie, des températures proches de 32 degrés et 70 % de risque d'orages.
- **S3** — Comme la saison sèche devrait se prolonger, il est conseillé aux agriculteurs d'économiser l'eau autant que possible, de planter des cultures résistantes à la sécheresse comme le sorgho et le mil, et de garder leur bétail près des points d'eau fiables jusqu'au retour des pluies.
- **S4** — Habitez-vous près du lac Turkana ou le long de la frontière du Karamoja ? Appelez le 0800 100 200 pour écouter l'alerte du jour dans votre propre langue.
- **S5** — Les fortes pluies sont maintenant passées et les rivières reviennent à la normale. Vous pouvez rentrer chez vous en toute sécurité. Restez vigilants et prenez soin les uns des autres.

## Swahili `swa` ✅ high · piper

- **S1** — Tahadhari! Mafuriko ya ghafla yanakuja. Ondoka katika maeneo ya chini sasa na uende sehemu za juu.
- **S2** — Taarifa ya hali ya hewa kwa tarehe 18 Julai 2026: tarajia mvua ya milimita 40 hadi 60, joto la karibu nyuzi 32, na asilimia 70 ya uwezekano wa dhoruba za radi.
- **S3** — Kwa kuwa msimu wa kiangazi unatarajiwa kuendelea, wakulima wanashauriwa kuhifadhi maji kadri inavyowezekana, kupanda mazao yanayostahimili ukame kama vile mtama na uwele, na kuweka mifugo yao karibu na vyanzo vya maji vya uhakika hadi mvua zitakaporudi.
- **S4** — Je, unaishi karibu na Ziwa Turkana au kando ya mpaka wa Karamoja? Piga simu 0800 100 200 kusikia tahadhari ya leo kwa lugha yako mwenyewe.
- **S5** — Mvua kubwa sasa zimepita, na mito inarudi katika hali ya kawaida. Ni salama kurudi nyumbani. Tafadhali endelea kuwa macho na kujaliana.

## Arabic `ara` ✅ high · piper

- **S1** — تحذير! فيضانات مفاجئة قادمة. غادروا المناطق المنخفضة الآن وانتقلوا إلى الأماكن المرتفعة.
- **S2** — نشرة الطقس ليوم 18 يوليو 2026: يُتوقع هطول أمطار من 40 إلى 60 ملم، ودرجات حرارة قريبة من 32 درجة، واحتمال حدوث عواصف رعدية بنسبة 70%.
- **S3** — نظراً لتوقع استمرار موسم الجفاف، يُنصح المزارعون بترشيد استهلاك المياه قدر الإمكان، وزراعة محاصيل تتحمل الجفاف مثل الذرة الرفيعة والدخن، وإبقاء ماشيتهم قرب مصادر المياه الموثوقة حتى عودة الأمطار.
- **S4** — هل تسكن قرب بحيرة توركانا أو على طول حدود كاراموجا؟ اتصل بالرقم 0800 100 200 لسماع تحذير اليوم بلغتك الخاصة.
- **S5** — لقد انتهت الأمطار الغزيرة الآن، وبدأت الأنهار تعود إلى مجاريها الطبيعية. من الآمن الآن العودة إلى المنزل. يرجى البقاء متيقظين والاعتناء ببعضكم البعض.

## Amharic `amh` 🟡 review · mms

- **S1** — ማስጠንቀቂያ! ድንገተኛ ጎርፍ እየመጣ ነው። አሁኑኑ ዝቅተኛ ቦታዎችን ለቀው ወደ ከፍ ወዳለ ቦታ ይሂዱ።
- **S2** — የ18 ሐምሌ 2026 የአየር ሁኔታ መረጃ፦ ከ40 እስከ 60 ሚሊሜትር ዝናብ፣ ወደ 32 ዲግሪ የሚጠጋ ሙቀት እና 70% የመብረቅ አውሎ ነፋስ ዕድል ይጠበቃል።
- **S3** — ደረቁ ወቅት እንደሚቀጥል ስለሚጠበቅ፣ ገበሬዎች በተቻለ መጠን ውሃ እንዲቆጥቡ፣ እንደ ማሽላ እና ዘንጋዳ ያሉ ድርቅን የሚቋቋሙ ሰብሎችን እንዲዘሩ፣ እና ዝናቡ እስኪመለስ ድረስ ከብቶቻቸውን በአስተማማኝ የውሃ ምንጮች አጠገብ እንዲያቆዩ ይመከራሉ።
- **S4** — ቱርካና ሐይቅ አቅራቢያ ወይም በካራሞጃ ድንበር አጠገብ ትኖራለህ? የዛሬውን ማስጠንቀቂያ በራስህ ቋንቋ ለመስማት ወደ 0800 100 200 ደውል።
- **S5** — ከባዱ ዝናብ አሁን አልፏል፣ ወንዞችም ወደ መደበኛ ሁኔታቸው እየተመለሱ ናቸው። ወደ ቤት መመለስ አሁን ደህና ነው። እባክዎ ንቁ ይሁኑ እና እርስ በርስ ተከባከቡ።

## Somali `som` 🟡 review · mms

- **S1** — Digniin! Daadad degdeg ah ayaa soo socda. Hadda ka baxa meelaha hooseeya oo aada meelaha sarreeya.
- **S2** — Warbixinta cimilada 18 Luulyo 2026: waxaa la filayaa roob dhan 40 ilaa 60 mm, heerkul ku dhow 32 darajo, iyo boqolkiiba 70 fursad ah oo onkod ah.
- **S3** — Sababtoo ah xilliga abaarta ayaa la filayaa inuu sii socdo, beeraleyda waxaa lagula talinayaa inay biyaha ilaaliyaan inta karaankooda ah, ay beeraan dalagyo u adkaysta abaarta sida masago iyo duqun, oo ay xoolahooda ku dhawaadaan meelaha biyaha ee lagu kalsoon yahay ilaa roobku soo laabto.
- **S4** — Ma degan tahay agagaarka Harada Turkana ama xudduudda Karamoja? Wac 0800 100 200 si aad u maqasho digniinta maanta luqaddaada.
- **S5** — Roobabkii culus hadda way dhaafeen, wabiyaduna waxay ku soo laabanayaan xaaladdoodii caadiga ahayd. Waa ammaan in guriga la iska tago. Fadlan feejignaada oo isku daryeela.

## Oromo `orm` 🟡 review · mms

- **S1** — Of eeggannoo! Lolaan tasaa dhufaa jira. Amma naannoo gadi jiru gadhiisaatii gara lafa ol ka'aa deemaa.
- **S2** — Odeeffannoo haala qilleensaa Adoolessa 18, 2026: bokkaa milimeetira 40 hanga 60, ho'a digrii 32 gahu, fi carraa bakakkaa parsantii 70 eegama.
- **S3** — Sababa yeroon bona itti fufa jedhamee eegamuuf, qonnaan bultoonni akka danda'ametti bishaan akka kuusan, midhaan hongee dandamatan kan akka xaafii fi daagujjii akka facaasan, akkasumas hanga bokkaan deebi'utti horii isaanii bishaan amanamaa bira akka tursiisan gorfamu.
- **S4** — Haroo Turkana bira yookaan daangaa Karaamoojaa cinaa ni jiraattaa? Akeekkachiisa har'aa afaan kee dhageeffachuuf 0800 100 200 bilbili.
- **S5** — Bokkaan cimaan amma darbeera, lageenis gara haala isaanii idileetti deebi'aa jiru. Gara mana deebi'uun amma nagaa dha. Maaloo dammaqaa turaatii wal eegaa.

## Tigrinya `tir` 🟡 review · mms

- **S1** — መጠንቀቕታ! ሃንደበታዊ ውሕጅ ይመጽእ ኣሎ። ሕጂ ነቲ ትሑት ቦታታት ገዲፍኩም ናብ በሪኽ ቦታ ኪዱ።
- **S2** — ናይ 18 ሓምለ 2026 ኩነታት ኣየር ሓበሬታ፦ ካብ 40 ክሳብ 60 ሚሊሜተር ዝናብ፣ ናብ 32 ዲግሪ ዝቐርብ ሙቐት፣ ከምኡ'ውን 70% ዕድል ነጎዳ ይጽበ።
- **S3** — እቲ ደረቕ ወቕቲ ክቕጽል ትጽቢት ስለ ዘሎ፣ ሓረስቶት ክኽእልዎ ብዝኽእሉ መጠን ማይ ክቆጥቡ፣ ከም ማሽላን ዳጉሳን ዝኣመሰሉ ንድርቕ ዝጻወሩ ኣእካል ክዘርኡ፣ ከምኡ'ውን ዝናብ ክሳብ ዝምለስ ማልቶም ኣብ ጥቓ እሙን ምንጪ ማይ ክሕዙ ይምከሩ።
- **S4** — ኣብ ጥቓ ቱርካና ቀላይ ወይ ኣብ ጥቓ ዶብ ካራሞጃ ትነብር ዲኻ? ናይ ሎሚ መጠንቀቕታ ብቋንቋኻ ንምስማዕ ናብ 0800 100 200 ደውል።
- **S5** — እቲ ብርቱዕ ዝናብ ሕጂ ሓሊፉ፣ ወሓይዝ ከኣ ናብ ንቡር ኩነታቶም ይምለሱ ኣለዉ። ናብ ገዛ ምምላስ ሕጂ ውሑስ እዩ። በጃኹም ንቑሓት ኩኑ ሓድሕድ ተኸናኸኑ።

## Luganda `lug` 🟡 review · mms

- **S1** — Okulabula! Amataba ag'amangu gajja. Kaakati muve mu bifo ebya wansi mudde mu bifo ebya waggulu.
- **S2** — Amawulire g'obudde ku lunaku lwa 18 Julaayi 2026: tusuubira enkuba ya milimita 40 okutuuka ku 60, ebbugumu eriri okumpi ne digiri 32, n'obusobozi bwa 70% obw'emikuba gy'eggulu.
- **S3** — Olw'okuba ekiseera eky'ekyeeya kirindirirwa okweyongera, abalimi babuulirirwa okukuuma amazzi nga bwe basobola, okusimba ebirime ebigumira ekyeeya nga obulo n'omuwemba, era n'okukuuma ente zaabwe okumpi n'amazzi amesigika okutuusa enkuba lw'eneddayo.
- **S4** — Obeera okumpi n'Ennyanja Turkana oba ku nsalo ya Karamoja? Kuba essimu ku 0800 100 200 owulire okulabula okwa leero mu lulimi lwo.
- **S5** — Enkuba ennyingi kaakati eyise, era emigga gidda mu mbeera yaayo eya bulijjo. Kati tekyali kabi kudda eka. Tusaba mubeere beegendereza era mwelabirire.

## Kinyarwanda `kin` 🟡 review · mms

- **S1** — Iburira! Imyuzure y'ubukana iraje. Nonaha muve mu turere two hasi mujye ahantu hirengeye.
- **S2** — Amakuru y'ikirere ku wa 18 Nyakanga 2026: hategerejwe imvura ya milimetero 40 kugeza kuri 60, ubushyuhe bugera kuri dogere 32, n'amahirwe ya 70% y'inkuba.
- **S3** — Kubera ko igihe cy'izuba giteganyijwe gukomeza, abahinzi barasabwa kubika amazi uko bashoboye, gutera imyaka yihanganira amapfa nk'amasaka n'uburo, no kugumisha amatungo yabo hafi y'amasoko y'amazi yizewe kugeza imvura igarutse.
- **S4** — Utuye hafi y'ikiyaga cya Turkana cyangwa ku mupaka wa Karamoja? Hamagara 0800 100 200 wumve iburira ry'uyu munsi mu rurimi rwawe.
- **S5** — Imvura nyinshi ubu irahise, kandi imigezi iragaruka mu buryo bwayo busanzwe. Ubu nta kaga ko gutaha. Turabasaba kuguma maso no kwitana.

## Kirundi `rn` 🟡 review · mms

- **S1** — Imburizi! Isuriro ry'ubukane riraje. Ubu nyene muve mu turere two hasi muje ahantu hejuru.
- **S2** — Amakuru y'ikirere ku wa 18 Mukakaro 2026: hategerejwe imvura ya milimetero 40 gushika kuri 60, ubushuhe bugera kuri dogere 32, n'amahirwe ya 70% y'inkuba.
- **S3** — Kubera ko igihe c'izuba giteganijwe kubandanya, abarimyi barasabwa kuzigama amazi uko bashoboye, guterera ivyimburwa vyihanganira amapfa nk'amasaka n'uburo, no kugumiza amatungo yabo hafi y'amariba y'amazi yizewe gushika imvura igarutse.
- **S4** — Uba hafi y'ikiyaga ca Turkana canke ku rubibe rwa Karamoja? Terefona 0800 100 200 wumve imburizi y'uyu musi mu rurimi rwawe.
- **S5** — Imvura nyinshi ubu irahengeje, kandi inzuzi zirasubira mu buryo bwazo busanzwe. Ubu nta kaga ko gutaha. Turabasaba kuguma maso no kwitwararika.

---

## 🔴 Needs native translation before the workshop

For the following languages I could not produce a reliable translation. The
sentences in [`test_warnings.yaml`](../languages/test_warnings.yaml) are the
**English placeholders** — a native speaker must translate the 5 scenarios
(see the "5 scenarios" table and the English text above) for each before the
session. Testing the placeholder English text through these voices will only
tell you the engine can read English, not how it handles the language.

| Language | Code | Also flag |
|----------|------|-----------|
| Nuer | `nue` | — |
| Dinka | `din` | — |
| Pokot | `pko` | **No MMS mapping in code** → `pko` falls back to the English engine at runtime. Test the Pokot voices as `pko-p1`, `pko-p2` and `pko-p3` (pokot_vits) instead. |
| Turkana | `tuv` | Uses in-house Coqui VITS (`COQUI_MODELS` env) — confirm the model is loaded in the deployment. |
| Karamojong | `kdj` | Beta, in-house Coqui VITS — confirm the model is loaded in the deployment. |
