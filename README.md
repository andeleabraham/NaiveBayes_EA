# Naive Bayes Bot

## Overview

This project contains MetaTrader 5 Expert Advisor source code for a Naive Bayes-based trading bot. The current focus is on the `NaiveBayes_GoldBiasPullback_EA.mq5` strategy, which represents the newer and primary evolution of the project.

## Primary File

- `NaiveBayes_GoldBiasPullback_EA.mq5`
  - Main current strategy file
  - Implements a gold bias pullback approach combined with a Naive Bayes decision model
  - Includes Murray levels and additional informational labels attached to the `.mq5` file

## Gold Bias Pullback Screenshot

If a screenshot is available, place it next to this README and reference it here to show the EA interface.

![Gold Bias Pullback UI](GoldBiasPullback_UI.png)

## Legacy File

- `NaiveBayes_EA.mq5`
  - Original base version of the Naive Bayes bot
  - Kept for reference or comparison only

## Compiled Outputs

- `NaiveBayes_GoldBiasPullback_EA.ex5`
- `NaiveBayes_EA.ex5`

> The compiled `.ex5` files are build artifacts and should not be stored in version control.

## Usage

1. Copy the source `.mq5` file(s) to the MetaTrader 5 `Experts` folder.
2. Compile the source file in the MetaEditor.
3. Attach the resulting EA to a chart in MetaTrader 5.

## Notes

- The main active development is centered on the Gold Bias Pullback expert advisor.
- Keep the `.mq5` source files under version control and ignore compiled `.ex5` files.
