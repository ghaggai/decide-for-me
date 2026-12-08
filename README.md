# Decide For Me

Type "Should I ...", click Decide, get YES or NO. Then do it.

## Install (macOS 13 or later)

1. Unzip, or clone this repository.
2. Open Terminal, type `bash ` (with a space), drag `install.sh` into the window, press Return.
3. If asked to install Apple's command line tools, do so, then repeat step 2.

## How the answer is chosen

The app reads the latest value from the CU Randomness Beacon (random.colorado.edu),
mixes it with fresh randomness from your Mac and your question, and takes one bit.
The mix is needed because the beacon publishes in rounds: on its own, every click
within a round would give the same answer. If the beacon cannot be reached, the
app says so and uses your Mac's randomness alone.

The first answer to a question stands for one hour. No re-rolling.

Use it for small, reversible choices, not for money, health or safety.
