# The architecture, in my own words

**This file is mine to write.** Nothing goes in here until I actually understand it and can
explain it myself. If a section is empty, that means I have not got it yet -- which is
useful information, not a gap to be quietly filled in.

Rule: if I cannot write it without looking at `architecture.md`, it does not go in.

---

## Status key

- ✅ I can explain this to someone else
- 🟡 I sort of get it but could not explain it
- ⬜ not yet

---

## The big idea

**Status:** ⬜

> *(What is this chip, in one or two sentences? Why does it exist?)*



---

## Timing as appointments

**Status:** ⬜

> *(What does "timing is data, not control flow" mean? Why is it better than waiting
> between instructions?)*



---

## The queue

**Status:** ⬜

> *(What is it for? Why does it not need to grow when programs get bigger?)*



---

## The time base

**Status:** ⬜

> *(What is it? What does it do?)*



---

## Program memory

**Status:** ⬜

> *(What is in it? How much fits? Why SRAM and not flip-flops?)*



---

## The sequencer

**Status:** ⬜

> *(What are the four steps it repeats? What is inside it?)*



---

## Instructions

**Status:** ⬜

> *(What are the seven verbs? What do the 32 bits of an instruction mean?)*



---

## Pins

**Status:** ⬜

> *(Three kinds of pin. What does "release" mean? Why does I2C need it?)*



---

## Input: two kinds

**Status:** ⬜

> *(Why are there two ways to read a pin? Which protocol needs which?)*



---

## The sync rule

**Status:** ⬜

> *(Why can't the chip run ahead and react at the same time? Why is that not a problem?)*



---

## The sustained throughput rule

**Status:** ⬜

> *(instructions-per-bit vs cycles-per-bit -- why does this matter? What does the queue
> actually buy?)*



---

## Capture

**Status:** ⬜

> *(What does it record? Why is it the same block as the queue, backwards? Why does it
> mean we do not need a second sequencer?)*



---

## The shift path and its socket

**Status:** ⬜

> *(What is a shift register? What is the "socket" for? Which protocols need it?)*



---

## The host port

**Status:** ⬜

> *(How does a program get into the chip? What else does this port do?)*



---

## Why this is better than PIO

**Status:** ⬜

> *(What can this chip do that PIO cannot, and why?)*



---

## Things I still do not understand

> *(Keep an honest list here. It is the most useful section in the file.)*

-
-
-
