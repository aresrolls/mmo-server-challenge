# Subota: parked design ideas

Parked on 2026-12-20 to investigate the second official benchmark. Nothing here is implemented unless it says so.

## Open decision: pay the wallet only at the mutant

- Today a sample pays full stamps anywhere on the map. The best strategy is to never enter the mutant's radius: full income, no dose, gear worthless.
- The core roll and core balance must keep working anywhere (challenge rule). Only the spendable wallet is ours.
- Proposal: pay the wallet in full only inside the radius (one distance test per sample, nothing per tick). Decide what a sample pays outside: nothing or a small fraction.
- Income would roughly halve, so prices should too: cure about 100-150, gear about 750 / 3,000 / 10,000.
- Sample cards, README and the client's texts would need to follow.

## Current economy (pushed in 2dad732)

- Cure 250; gear 1,500 / 6,000 / 20,000. Diligent player median about 660 stamps a round; 69% of income comes from the two rarest finds.
- Tier 3 lands around round 18 with luck and round 30 without. 25,000 was the alternative.
- Staying sick costs a median of 300 a round, mean about 800; the cure is a narrow win in a typical round.
- Rejected: capping wallet gain per sample at 1,000 (one line in wallet_gain) to narrow the luck spread.

## Sickness (pushed in a5bf6ce)

- Dose +6/5/4/3 per tick inside by gear tier, -2 outside, -6 while sick; sick after 15 s at 80%; cure sets 20%; passes below 25%.
- Scripted followers in the price run first fell sick in rounds 2-5 (median 3), earlier than the round 4 measured before. Not investigated.
- A follower falls sick a few seconds after a round change, when the round board is on screen.
- README lines about sickness timing may need rechecking against the above.

## Other parked items

- Branch `names-once`: send each name once per viewer session. Correct and tested, but no tick-time gain at 3,000 bots and +8 KiB per viewer. Kept out of the pull request.
- Client not verified: sound, gear tiers 2 and 3 on a phone, two phone landscape cases with the board up.
- Tier 1 and tier 2 figures look very similar at game scale; a neighbour's hover label can cover your own name.
- No human playtest yet.
