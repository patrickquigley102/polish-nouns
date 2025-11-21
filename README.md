# Polish Nouns

A Ruby script to build Anki flashcards (a CSV) for Polish nouns, and
their declension.

## What it does

1. Fetches the [UniMorph Polish dataset](https://raw.githubusercontent.com/unimorph/pol/master/pol).
2. Extracts nouns and their declensions.
3. Fetches Google Translatation for each noun.
4. Categorizes each noun based on frequency, c1 (frequent) or c2 (rare), using [this data source](https://github.com/frekwencja/most-common-words-multilingual/blob/main/data/wordfrequency.info/pl.txt) and [this one](https://raw.githubusercontent.com/bukowa/1000-common-words/master/Polish-1000-common.txt).
5. Writes Anki flashcards in the form of a CSV. Tagged with frequency, gender, case

E.G.

```
TagOnFrontForwardOnlyDupsOK	nieład (disorder)	nieładu	gen noun sing c1
TagOnFrontForwardOnlyDupsOK	nieład (disorder)	nieładów	gen noun pl c1
TagOnFrontForwardOnlyDupsOK	nieład (disorder)	nieładowi	dat noun sing c1
TagOnFrontForwardOnlyDupsOK	nieład (disorder)	nieładom	dat noun pl c1
TagOnFrontForwardOnlyDupsOK	nieład (disorder)	nieład	acc noun sing c1
TagOnFrontForwardOnlyDupsOK	nieład (disorder)	niełady	acc noun pl c1
TagOnFrontForwardOnlyDupsOK	nieład (disorder)	nieładem	instr noun sing c1
TagOnFrontForwardOnlyDupsOK	nieład (disorder)	nieładami	instr noun pl c1
```

## Usage

Run with

```
ruby generate_anki_polish_nouns.rb anki_polish_nouns.tsv --gt-glosses --gt-limit=10000 --gt-delay=0.1 --gt-log=gt_errors.json
```