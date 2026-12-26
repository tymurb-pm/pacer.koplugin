# Changelog

## 1.3.0-beta1 (narration beta)

- New, experimental: **Listen** on the pause panel reads the book aloud from the word you tapped and shows each word in the Focus spot as it is spoken. It uses the separate free plugin [Audiobook Read-Along](https://github.com/stradichenko/audiobook.koplugin) and needs Bluetooth headphones or a speaker on devices without their own.
- Kobo: Pacer turns Bluetooth on and reconnects your headphones when you start listening, and turns it off when you close the book or the device sleeps. On the Kobo Libra 2 it also starts the Bluetooth chip, which the narration plugin does not do by itself.
- Zen OS: **Speed read** and **Pacer settings** are added to the Launcher once. A new setting shows Pacer when a word is selected.

## 1.2.5

- Pacer opens paused, with the controls on the page: tap a word to choose where to start, then **Read**. **Speed read from here** still starts at once.
- Focus: a thin line at the bottom shows how far you are in the chapter. It changes only when the screen is being cleaned anyway.
- Paused: **Read** now stands out, and your real pace is in black instead of grey.
- Settings: choose **Screen: sharper**, **balanced** or **faster**. The technical options are under **Advanced**.
- Fix: after the device had been asleep once with Pacer open, it could fall asleep again in the middle of reading.
- While paused, the device now goes to sleep on its own as usual.

## 1.2.4

- Fix: the **Pacer: speed read** action was unknown until a book had been opened, so buttons and gestures using it might not work after a restart.

## 1.2.3

First public release.

**Focus mode**

- Every sentence is followed by a half-second pause, at any speed. It used to shrink as the speed went up.
- The focal letter is steadier: punctuation no longer shifts it, it never lands on an apostrophe, dot or hyphen ("I'm", "U.S."), and two-letter words use the first letter.
- Hebrew and Arabic words are drawn in the right order.

**Reading**

- Sentence ends are recognised after "No.", footnote numbers, closing „…“ quotes and dialogue dashes. "Capt.", "Ph.D." and similar no longer cause a false pause.
- A dash or « that opens a line of dialogue stays with the word it introduces.
- Your place is kept when you change the font size between sessions.
- Fix: a book could not be started from its very last word.

**PDF**

- Fix: pages with a single line of text were skipped.
- Fix: a long run of pages without text was taken for the end of the book.
- Fix: words with curly apostrophes were split ("Don’" + "t").
- Starting on a cover image moves on to the first page with text.

**Controls**

- Fix: two very quick taps in the top left corner could crash KOReader.
- Fix: a closing notification could leave marks on the screen.
- Tapping an empty margin no longer moves your place.
- Reading pauses when a dialog opens on top.
- "Real pace" no longer counts words you skipped.
- Damaged settings are repaired instead of causing errors.

## 1.2.2

- Pacer now opens in Focus mode by default.
- Focus: the focal letter stands out more, because the rest of the word is lighter. The heavier look is still available as **Fira Sans Medium** in the font menu.

## 1.2.1

- Fix: on older KOReader versions, the plugin could not be re-enabled after being disabled.

## 1.2.0

- Resuming after a pause goes back to the start of the sentence.
- Gentle start: full speed is reached after 10 words. Can be turned off.
- Ukrainian abbreviations and initials no longer count as sentence ends.

## 1.1.0

- Focus: the guide lines are always visible and never move.
- Focus: one word at a time up to about 420 wpm, using the faster A2 screen update.
- Fix: long words could be cut off at the start of a paragraph.

## 1.0.0

- Focus, Flow and Spotlight modes.
