# Fixed-Term Staking Rewards

## Version History

| Version | Date | Changes |
|---|---|---|
| **V1.3.1** | 2026-12-13 | Distinguish failed token reads from configuration mismatches in constructor tests. |
| V1.3 | 2026-12-10 | Reused OpenZeppelin Pausable; aligned inherited getters, errors, events and acceptance criteria without changing campaign rules. |
| V1.2 | 2026-12-08 | Clarified participation and administration; added public tier configuration and security tests; consolidated verification; simplified lifecycle and grouped position queries. |
| V1.1 | 2026-12-07 | Refined withdrawal entitlement and boundary rules; separated product design from the technical specification; aligned the 30-day lock examples. |
| V1 | 2026-12-01 | Defined the single-campaign, dual-token staking model, annual reward budget and core protocol specification. |

A single-campaign ERC-20 staking protocol with time-locked principal, tier-weighted rewards, and a pre-funded annual reward budget.

**Status:** The specification and Foundry tests are available. Running the suite requires the staking implementation and local dependencies.

**Scope:** ERC-20 custody, time-dependent reward accounting and explicitly defined acceptance invariants. No contract build, test execution or deployment result is claimed.

## Overview

Participants deposit STK during a seven-day enrollment window that opens immediately upon successful funding and select a fixed lock tier. All positions begin accruing RWD at the same reward start timestamp. Rewards accrue at each participant’s fixed share of the total enrollment weight (enrollmentWeight) over time; users may claim rewards independently of withdrawing principal. Once their selected lock matures, users may withdraw all principal even before the campaign ends; earned but unclaimed rewards remain claimable, and no further rewards accrue after withdrawal.

The protocol separates principal custody from reward funding. Each pool runs one immutable campaign, with no renewal or additional funding.

## Protocol Parameters

| Parameter | Value |
|---|---|
| Staking asset | STK (18 decimals) |
| Reward asset | RWD (18 decimals) |
| Test token supply | 1,000,000 of each, minted once |
| Enrollment opening | Immediately upon successful funding |
| Enrollment duration | 7 days |
| Reward duration | 365 days (31,536,000 seconds) |
| Example budget | 63,072 RWD |
| Example emission rate | 0.002 RWD/sec |
| Minimum deposit | 1 STK |
| Basis-point denominator | 10,000 |
| Reward denominator | Total enrollment weight (enrollmentWeight), fixed at enrollment close |

| Tier ID (uint8) | Lock duration | Multiplier | Basis points | Display weight for 100 STK |
|---:|---:|---:|---:|---:|
| 0 | 30 days | 1.1× | 11,000 | 110 |
| 1 | 90 days | 1.3× | 13,000 | 130 |
| 2 | 180 days | 1.5× | 15,000 | 150 |
| 3 | 365 days | 2.0× | 20,000 | 200 |

### Accounting terminology

| Term | Definition |
|---|---|
| Total enrollment weight (enrollmentWeight) | Sum of all original registered position weights. Increases during enrollment and is fixed at enrollment close. |
| Total active weight (totalWeight) | Sum of current active position weights. Increases with staking and decreases with withdrawal. |
| Active position weight (positionOf(user): weight) | Weight of the user's remaining principal. Zero after withdrawal. |

The weight of a newly registered position equals principal in smallest units multiplied by its tier multiplier in basis points. The reward denominator is always enrollmentWeight.

## Architecture

```mermaid
flowchart LR
    Admin -->|RWD funding| Pool[StakingRewards]
    Alice[Participant] -->|STK deposit| Pool
    Pool -->|RWD claim| Alice
    Pool -->|STK at maturity| Alice
    Pool --- Ledger[Total enrollment weight and user positions]
```

- **STK:** independent fixed-supply staking asset.
- **RWD:** independent fixed-supply reward asset.
- **StakingRewards:** non-upgradeable custody and reward accounting contract.
- **Foundry / Anvil:** intended local development and verification environment.

## Function-to-Module Map

**Test asset fixture**

- **Contract responsibilities：** In StakingRewards.t.sol, define a test-only FixedSupplyToken(string name_, string symbol_, address recipient) and deploy it twice; recipient must be nonzero; mint 10²⁴ smallest units once, no further mint authority

**Configuration and funding**

- **Contract responsibilities：** Constructor, start, status and tierConfig; verify RWD received and open enrollment for one campaign

**Position registration**

- **Contract responsibilities：** stake and positionOf; validate tier and enrollment, persist and read the participant position

**Reward accounting**

- **Contract responsibilities：** earned = cumulative fixed-share entitlement minus claimed rewards

**Reward payout**

- **Contract responsibilities：** claim; compute cumulative entitlement minus claimed, increase user claimed and totalPaid before paying RWD

**Principal payout**

- **Contract responsibilities：** withdraw; freeze cumulative entitlement using old weight, clear principal and active position weight, reduce totalPrincipal and total active weight (totalWeight), preserve enrollmentWeight, return STK

**Administration**

- **Contract responsibilities：** pause, unpause, inherited Pausable status getter and events


Use a fixed administrator and OpenZeppelin Pausable for the independent enrollment pause flag; do not expose ownership transfer or arbitrary rescue. Preserve the specified validation order. The pool never mints tokens. Implement and verify the modules in dependency order: fixed-supply tokens, funding and lifecycle, stake registration, direct reward calculation, claim and withdrawal, then administration and observability. Fault-injection tokens are test-only substitutes, not supported deployment assets. All mandatory verification is specified in the single Testing Requirements section below.

## Campaign Lifecycle

| Status | Condition |
|---|---|
| 0 — Unfunded | fundedBudget = 0 |
| 1 — EnrollmentOpen | Funded; enrollmentStart ≤ time < rewardStart |
| 2 — RewardsActive | Funded; rewardStart ≤ time < rewardEnd |
| 3 — Ended | Funded; time ≥ rewardEnd |

Successful funding at timestamp T immediately opens enrollment: enrollmentStart = T, rewardStart = T + 7 days, and rewardEnd = rewardStart + 365 days. All lock maturities are calculated from rewardStart. Derive status() from fundedBudget and block.timestamp: return Unfunded first if the budget is zero, otherwise EnrollmentOpen before rewardStart, RewardsActive before rewardEnd, or Ended. Do not maintain a separate mutable campaign status or require a transition transaction. A valid stake can succeed at the same timestamp as successful funding, in a subsequent call.

Relative to enrollment opening, reward accrual starts on day 7 and the four tiers unlock on days 37, 97, 187 and 372. Deposits are already in custody during enrollment but earn no rewards and cannot be withdrawn. Total custody before maturity may therefore exceed the selected lock duration by up to seven days.

The pause flag is independent of campaign status. It blocks new stakes only and retains its last value after rewardStart. Time windows use fixed seconds, not calendar years.

## Functional Requirements

### 1. Initialization and Funding

- Configure distinct, nonzero contract addresses for STK and RWD and a fixed nonzero administrator. Validate token code, readable metadata, 18 decimals and the specified fixed initial supply (10²⁴ smallest units each); deploy only known fixed-supply exact-transfer test tokens.
- Only the administrator may call `start(budgetWei)`, once per pool. A successful start opens enrollment immediately and sets all three campaign timestamps.
- The budget must be positive, at most 1,000,000 RWD, and divisible by 31,536,000 in smallest units. The minimum valid budget is 31,536,000 wei RWD; the maximum is floor(10²⁴ / 31,536,000) × 31,536,000 = 999,999,999,999,999,984,096,000 wei. The nominal 1,000,000 RWD cap itself is not divisible and is invalid. A failed start leaves the campaign unfunded and may be retried.
- Verify that the RWD received equals the requested budget. Pre-existing token balances are not funding.
- Persist the funded budget, timestamps and emission rate. No subsequent modification is permitted. Emit CampaignScheduled to record the successful funding and immutable campaign timestamps.

### 2. Staking

- Accept deposits only during enrollment and while unpaused.
- Enforce the minimum amount and the four valid tier IDs. Public tierConfig queries must return the same duration and multiplier used by stake, for all callers at every campaign status, regardless of whether the caller has registered a position.
- Each address may successfully stake only once, including after withdrawal.
- Register the actual principal received, selected multiplier, active position weight and maturity. Increase total enrollment weight (enrollmentWeight) and total active weight (totalWeight) by the registered weight.
- Verify exact receipt of STK. No top-ups, partial withdrawals, or early withdrawals (withdrawals before lock maturity).

### 3. Rewards and Claims

- Accrue rewards only inside the reward window and while the participant has not withdrawn.
- Use each participant’s original registered weight divided by the total enrollment weight (enrollmentWeight), fixed at the enrollment cutoff. Withdrawing does not redistribute future unearned rewards.
- Keep earned rewards separate from principal and allow independent claims.
- Reject claims with no available rewards. A claim at the same timestamp does not create new rewards.
- Stop accrual at rewardEnd; previously earned rewards remain claimable.

### 4. Withdrawal

- Require an existing position and a timestamp at or after its lock maturity, regardless of whether the reward campaign has ended. Before maturity, revert with StillLocked().
- Freeze the user’s cumulative entitlement, then clear their principal and active position weight, reduce total active weight (totalWeight) and preserve total enrollment weight (enrollmentWeight).
- Return the full STK principal; settle rewards through the earlier of withdrawal time and rewardEnd, preserve unpaid earned rewards for separate claims, and stop accruing new rewards for the withdrawn position. No earned rewards are forfeited.
- Preserve the historical tier, maturity and permanent participation marker.
- An expired position retains its active position weight until withdrawal. At rewardEnd emissions stop; principal and active position weights stay intact until withdrawal. Withdrawals do not claim rewards automatically or call RWD; claims do not call STK. A failure transferring one asset must not prevent an otherwise valid operation involving only the other.

### 5. Administration

- Participation is open to eligible individual accounts and smart contracts, including multisig wallets. The administrator may participate on the same terms as any other user, without preferential staking or reward conditions.
- The fixed administrator manages enrollment availability from successful funding until rewardStart. Only this account may pause or resume new registrations during that window.
- Repeated pause or resume in the wrong state must revert.
- Pause must not prevent claims or mature withdrawals.
- No administrator-controlled asset withdrawal, upgrade, ownership transfer, campaign renewal or parameter update.

### Withdrawal and Reward Entitlement

The examples below use the first lock tier of 30 days, measured from the start of the reward period.

| Withdrawal time | Principal | Reward entitlement |
|---|---|---|
| 1 second before the 30-day lock expires | Reverts: lock has not matured | Earned rewards remain independently claimable |
| At the 30-day lock expiry | Full STK returned | Earned rewards through withdrawal remain claimable |
| Day 180 (if still staked) | Full STK returned | Includes eligible rewards earned after lock maturity |
| Day 365 or later | Full STK returned | Accrual capped at rewardEnd; unpaid earned rewards remain claimable |
| After withdrawal | Principal and active position weight are zero | No new accrual; previously earned unpaid rewards remain claimable |

If all users select the 30-day tier and withdraw at maturity, the pool stops allocating new rewards for the remaining 335 days because no active position remains; total active weight (totalWeight) is zero while total enrollment weight (enrollmentWeight) stays fixed. At the example rate, the first 30 days have a theoretical emission of 5,184 RWD (subject to rounding); the remaining 57,888 RWD is unallocated. Outstanding earned rewards remain reserved for their owners and can be claimed independently after withdrawal.

## Reward Model

All participants register before the reward window. Total enrollment weight (enrollmentWeight) is fixed automatically when enrollment closes. No new position may enter during rewards. Withdrawal decreases total active weight (totalWeight) and preserves enrollmentWeight.

```text
weight = principalWei × multiplierBps
rewardRate = fundedBudget / 31,536,000
elapsed = max(0, min(now, rewardEnd) − rewardStart)
emission = elapsed × rewardRate
cumulativeEntitlement (active) = floor(emission × weight / enrollmentWeight)
earned = cumulativeEntitlement − previouslyClaimed
```

No accrual before rewardStart, for unregistered users or when total enrollment weight (enrollmentWeight) is zero. On withdrawal freeze cumulative entitlement at the earlier of withdrawal and rewardEnd, then clear principal and active position weight and decrease totalPrincipal and totalWeight. Claim pays only the unpaid difference. Use Math.mulDiv for a single downward rounding of cumulative entitlement. Repeated claims at the same timestamp cannot increase total entitlement, and claim frequency cannot change cumulative allocation. No user enumeration, periodic bookkeeping, global reward index or personal index checkpoints are necessary. Unused allocations are not redistributed.

### Worked Example

Alice and Bob each deposit 100 STK during enrollment. Alice chooses 30 days (110 display weight), Bob chooses 365 days (200 display weight). For the first 15,500 seconds of the reward period:

| | Alice | Bob |
|---|---:|---:|
| Principal | 100 STK | 100 STK |
| Display weight | 110 | 200 |
| Share of the 31 RWD emission | 11 RWD | 20 RWD |

After Alice withdraws at maturity, Bob continues accruing at 200/310 of the emissions; Alice’s future unearned portion stays in the pool. Alice may still claim any unpaid rewards. Multipliers determine relative allocation, not a guaranteed APY.

## Required Public Interface

```solidity
interface IStakingRewards {
    // State-changing operations (6)
    function start(uint256 budgetWei) external;
    function stake(uint256 amount, uint8 tier) external;
    function claim() external;
    function withdraw() external;
    function pause() external;
    function unpause() external;

    // Explicit read functions (4)
    function status() external view returns (uint8);
    function tierConfig(uint8 tier)
        external pure returns (uint256 lockDuration, uint256 multiplierBps);
    function earned(address user) external view returns (uint256);
    function positionOf(address user) external view returns (
        bool hasStaked,
        uint256 principal,
        uint256 weight,
        uint256 multiplierBps,
        uint256 unlockTime
    );

    // Pause state (1; inherited from Pausable)
    function paused() external view returns (bool);

    // Global state getters (12)
    function totalPrincipal() external view returns (uint256);
    function totalWeight() external view returns (uint256);
    function enrollmentWeight() external view returns (uint256);
    function fundedBudget() external view returns (uint256);
    function totalPaid() external view returns (uint256);
    function rewardRate() external view returns (uint256);
    function enrollmentStart() external view returns (uint256);
    function rewardStart() external view returns (uint256);
    function rewardEnd() external view returns (uint256);
    function stakingToken() external view returns (address);
    function rewardToken() external view returns (address);
    function admin() external view returns (address);
}
```

Constructor: `StakingRewards(address stk, address rwd, address admin)`.

The required protocol ABI contains 23 functions: six state-changing operations, four explicit read functions, the Pausable `paused()` read function, and twelve global state getters. Inherit `Pausable` and `ReentrancyGuard`; keep `paused()` in the interface and explicitly resolve the inherited/interface declaration with `override(Pausable, IStakingRewards)`, returning `super.paused()`. Do not declare a separate pause variable. Implement the remaining global getters with matching public state variables; asset addresses and the administrator can be address public immutable variables. Cast asset addresses to IERC20 for token operations, or return address from explicit getters if storing typed private references. This requires ten business functions plus the `paused()` override, constructor and any internal helpers. Keep internal accounting data and constants that do not require independent queries private or internal; public constants would generate additional, unnecessary getters. The personal position is grouped in a single private mapping-backed read interface, not separate per-field getters. No new write operation or change to economic rules is introduced.

**Tier configuration.** `tierConfig(uint8 tier)` returns the fixed lock duration in seconds and the multiplier in basis points from the Protocol Parameters table. Valid IDs 0–3 return (2,592,000, 11,000), (7,776,000, 13,000), (15,552,000, 15,000), and (31,536,000, 20,000), respectively. All uint8 IDs 4–255 revert InvalidTier(). The query is available to every caller before funding, during all campaign states, while paused, and after withdrawal. Derive staking tier parameters from the same fixed configuration. The historical position multiplier is returned by positionOf; it is distinct from the public configuration query.

**Position query.** positionOf(user) returns the user's permanent participation marker (hasStaked), current STK principal, current active position weight, historical multiplier in basis points, and absolute unlock timestamp. It is callable by any address at all campaign states, including during pause. The historical tier is uniquely identified by the historical multiplier and the four fixed tier configurations; no additional tier query is needed.

| Position | hasStaked | Principal / weight | Multiplier / unlock time |
|---|---|---|---|
| Never registered | false | 0 / 0 | 0 / 0 |
| Registered, not withdrawn | true | Registered values | Registered values |
| Withdrawn | true | 0 / 0 | Historical values |

Maturity or campaign end alone does not clear a position. Claiming rewards does not change any of the five position fields; earned(user) returns the separately calculated unpaid reward, including any frozen outstanding entitlement after withdrawal.

Amounts are denominated in smallest token units; exposed weight = principalWei × multiplierBps (not divided by 10,000), and display weight = internal weight / 10²². Withdrawn.weight is the removed active position weight. All campaign timestamps, funding, rates and accounting values start at zero; paused starts false. Read-only queries do not mutate state.

## Required Events

```solidity
event CampaignScheduled(
    address indexed admin,
    uint256 budget,
    uint256 enrollmentStart,
    uint256 rewardStart,
    uint256 rewardEnd,
    uint256 rewardRate
);
event Staked(
    address indexed user,
    uint256 amount,
    uint8 tier,
    uint256 weight,
    uint256 unlockTime
);
event Withdrawn(address indexed user, uint256 amount, uint256 weight);
event RewardClaimed(address indexed user, uint256 amount);
// Inherited from OpenZeppelin Pausable; account is not indexed.
event Paused(address account);
event Unpaused(address account);
```

The first four events are protocol-specific. `Paused` and `Unpaused` are inherited; do not redeclare or manually emit them. Each logs the direct administrator address as non-indexed event data.

## Required Errors

**Shared pause errors**

- `EnforcedPause()` and `ExpectedPause()` are inherited from OpenZeppelin Pausable v5.1.0.

**Shared reentrancy guard**

- ReentrancyGuardReentrantCall() — inherited from OpenZeppelin Contracts v5.1.0. It is the first possible error for any nested call to start, stake, claim, withdraw, pause or unpause, before their business checks. Use the same nonReentrant guard on all six entry points.

**Constructor**

- `InvalidConfiguration()` for invalid addresses, missing contract code or a decoded value that does not match the required precision or supply.
- Missing functions, reverted calls and ABI decoding failures must prevent deployment. No specific error data is required for those failures.

**tierConfig**

- InvalidTier() for tier IDs 4–255.

**start**

1. Unauthorized()
2. AlreadyFunded()
3. InvalidBudget()
4. ReceiptMismatch()

**stake**

1. NotFunded()
2. AlreadyStaked()
3. EnrollmentClosed()
4. EnforcedPause()
5. InvalidAmount()
6. InvalidTier()
7. ReceiptMismatch()

**claim**

1. NotFunded()
2. NoReward()

**withdraw**

1. NoPosition()
2. StillLocked()

**pause**

1. Unauthorized()
2. NotFunded()
3. EnrollmentClosed()
4. EnforcedPause()

**unpause**

1. Unauthorized()
2. NotFunded()
3. EnrollmentClosed()
4. ExpectedPause()


Token transfer failures propagate through the token/SafeERC20. ReceiptMismatch is for exact funding/staking receipts; claim/withdraw do not require caller allowances. The supported assets transfer exact amounts. Successful business operations emit the corresponding event exactly once, with Withdrawn.weight the removed active position weight; withdrawal does not emit RewardClaimed. Failed operations leave balances, events and accounting unchanged. All six state-changing entry points share ReentrancyGuard. A nested call reverts ReentrancyGuardReentrantCall() before business validation. Unauthorized administration and duplicate participation take precedence as listed; withdrawals and claims pay only the caller.

## Implementation Constraints

- Solidity ^0.8.28; OpenZeppelin Contracts v5.1.0.
- Use IERC20, IERC20Metadata, SafeERC20, Pausable, ReentrancyGuard and Math.mulDiv. Read decimals and total supply from both tokens. Direct interface calls may propagate external call or ABI decoding failures. Preserve address and uint8 getter ABI even if internal variables use token interfaces or enums.
- Participant positions, event identities and payouts are attributed to the direct caller (msg.sender). Eligibility and authorization depend on the caller's role and position, not the transaction origin (tx.origin) or account code size. This keeps contract accounts and individual wallets interoperable without granting additional privileges.
- Preserve exact pause validation precedence: in `stake`, call `_requireNotPaused()` after the funding, duplicate-registration and enrollment-window checks and before amount/tier checks. In `pause` and `unpause`, apply `nonReentrant` first, then administrator authorization, funding and enrollment-window checks, followed by `_pause()` or `_unpause()` respectively. The inherited helpers validate the pause flag, update it and emit the standard event. Do not apply pause modifiers to `start`, `claim` or `withdraw`.
- Validate permissions and conditions before committing economic changes; maintain consistent accounting around external transfers.
- No participant enumeration in production accounting.
- Total enrollment weight (enrollmentWeight) ≤ 2×10²⁸ and elapsed×rewardRate ≤ 10²⁴. Use Math.mulDiv once for cumulative entitlement. Track cumulative claimed and frozen entitlement for withdrawn positions. Register input positions only after exact receipt validation; update payout accounting before external transfers.
- No minting authority for the staking pool, extra reward periods, NFT bonuses, compounding, or upgrade mechanisms.

## Testing Requirements

Use this section as the authoritative acceptance checklist. Assert exact selectors for specified errors. For unreadable token data under T01, assert deployment failure for each asset independently. Check actual token balances, state changes and event arguments.

### T01 — Asset fixtures and deployment

- Deploy independent test-only STK and RWD, each with 18 decimals and 10²⁴ smallest units minted once to a nonzero recipient. Verify supply, decimals, initial balance, ordinary transfer, approve, transferFrom and consumption of finite allowance. Reject a zero recipient and verify that further minting is unavailable.
- Require `InvalidConfiguration()` for zero or identical token addresses, missing token code, zero admin, incorrect precision and incorrect supply. Verify stakingToken(), rewardToken(), admin() and initial zero values, Unfunded status and unpaused flag.
- Test missing token methods, a reverting decimals call, a truncated decimals result and a truncated supply result. For each fixture, require deployment to revert once with invalid STK and once with invalid RWD. Accept empty revert data.

### T02 — Funding and campaign time

- Admin funds once, with an exact receipt. Verify fundedBudget, rewardRate, enrollmentStart = funding time, rewardStart = enrollmentStart + 7 days, rewardEnd = rewardStart + 365 days. Verify CampaignScheduled including indexed admin and all numeric parameters.
- Test valid minimum 31,536,000 wei and maximum 999,999,999,999,999,984,096,000 wei; reject 0, min−1, min+1, max+1, max+31,536,000, 10²⁴ and 10²⁴+1 with InvalidBudget(). Verify exact maximum rate of 31,709,791,983,764,586 wei/s.
- Test nonadmin, repeated funding, insufficient balance/allowance, and false/reverting transfers. When the RWD transfer succeeds but the pool balance increase differs from the requested budget, assert `StakingRewards.ReceiptMismatch.selector`. A failed initial `start` must leave the pool unfunded with unchanged timestamps, balances and allowance. Retry successfully after restoring exact transfers. Pre-existing RWD transfers do not contribute to fundedBudget.
- At T−1 (before funding scheduled in the test at T), assert status 0, zero timestamps and NotFunded for stake. At T, fund and assert status 1, enrollmentStart = T, and a valid distinct participant can stake immediately; at T+1 enrollment remains open. Do not rewind time on a funded pool to simulate the pre-funding state. At rewardStart−1, rewardStart and rewardStart+1, and rewardEnd−1, rewardEnd and rewardEnd+1, assert status, whether new stake is accepted, and reward entitlement. Accrual is zero at rewardStart, starts after it, and is capped at rewardEnd. Compare earned at end and end+1 without an intervening write.

### T03 — Tier discovery and enrollment

- Query all four valid tierConfig IDs before funding, from an address that never staked. Assert exact duration seconds and basis points using the Protocol Parameters table. Repeat through all four campaign states, during pause and after withdrawal; check that values are unchanged. Exercise all invalid uint8 IDs 4–255 and assert InvalidTier(). For an unregistered address, positionOf returns (false, 0, 0, 0, 0).
- Register each valid tier with exact STK receipts. Assert all five positionOf fields (including permanent hasStaked) and the Staked event. Derive unlockTime from rewardStart, including a user registering in the last eligible second. Match the values returned by tierConfig. Before maturity by one second withdraw reverts StillLocked; at exact maturity succeeds. Last-second 365-day registrant unlocks at rewardEnd.
- During open, unpaused enrollment, use a fresh participant and a valid tier. Assert `StakingRewards.InvalidAmount.selector` separately for `0` and `1e18 - 1` raw STK units. Accept `1e18` and `1e18 + 1` raw units from distinct participants. When a successful STK transfer credits a different amount than requested, assert `StakingRewards.ReceiptMismatch.selector`. Verify unchanged balances, allowance, participation, principal and weights, then retry successfully. Test invalid stake tiers 4/255, insufficient token balance/allowance, false/reverting transfers, duplicate stake before and after withdrawal, and attempts before funding, when paused or at/after rewardStart. Assert the specified error precedence.

### T04 — Caller and lifecycle permissions

- Unfunded (0): only a valid admin start opens enrollment; stake/claim and authorized pause/unpause revert NotFunded; withdraw reverts NoPosition.
- EnrollmentOpen (1): repeat admin start reverts AlreadyFunded; eligible new stake succeeds only if unpaused, including immediately after funding; claim reverts NoReward; withdraw reverts StillLocked with a position or NoPosition without; authorized pause/unpause according to flag.
- RewardsActive (2): new stake EnrollmentClosed; claim if accrued unpaid, otherwise NoReward; withdraw if mature; pause/unpause EnrollmentClosed.
- Ended (3): claim historical unpaid rewards or NoReward; withdraw any remaining principal or NoPosition; no new stakes or administration changes. Test all four states against all six write actions. AlreadyFunded and AlreadyStaked apply in all relevant states; compound-error tests establish the exact Required Errors order, including Unauthorized before campaign validation.
- Test initial `paused() == false`, nonadmin pause/unpause (`Unauthorized`), admin calls before funding (`NotFunded`), and admin calls at/after rewardStart (`EnrollmentClosed`) in both pause states. In a funded open window, pause sets the flag true and repeated pause reverts `Pausable.EnforcedPause.selector`; unpause sets it false and repeated unpause reverts `Pausable.ExpectedPause.selector`. A fresh eligible stake during pause reverts `Pausable.EnforcedPause.selector`, including with an invalid amount or tier; duplicate registration and a closed enrollment window still take precedence. Assert no flag change or event on failed calls. Pause may remain true after rewardStart; claims and mature withdrawals remain available. At a single timestamp compare pause→stake (rejected) and stake→pause (stake remains).
- Deploy a helper contract holding STK. An EOA calls the helper to approve and stake from the helper's own balance, then claim and withdraw at valid times. Verify the position and events use the helper address and the helper receives RWD and STK; the initiating EOA has no position or payout.
- Use a separate helper contract as the fixed admin in another pool. Through its external forwarding methods, fund, pause/unpause and stake as a normal participant; verify registration, payout and permanent participation under the same rules. Exercise authorized actions via the helper and unauthorized direct calls by an EOA. Assert identical eligibility and accounting rules for direct individual-wallet and contract-account participation; no position, payout or administrative authority is attributed to the initiating EOA on behalf of the helper.

### T05 — Entitlement and withdrawal

- Confirm identical accrual for equal-weight participants who enroll at different times. Separate Alice (100 STK, 30-day tier) and Bob (100 STK, 365-day tier) start accruing together. At +15,500 seconds they earn exactly 11 and 20 RWD. After Alice withdraws, freeze her entitlement and preserve Bob's 200/310 allocation; no redistribution.
- For all 30-day users withdrawing at maturity: totalPrincipal and totalWeight become zero; individual principal and active position weight become zero; enrollmentWeight stays fixed; totalPaid unchanged until claim. All principal is returned, earned remains frozen through rewardEnd, subsequent claims pay the exact historic outstanding entitlement. Verify previously claimed rewards are deducted.
- No participants (including enrollment paused throughout): zero weight, principal and earned; entire budget stays. An unregistered address earns zero. Unwithdrawn principal and active position weight remain intact at rewardEnd. All valid positions can withdraw at/after maturity, including after rewardEnd. After successful withdrawal, positionOf returns true, zero principal and zero weight, with its original multiplier and maturity unchanged; the historical tier remains identifiable by tierConfig.
- Minimum reward rate with three equal participants: +1 second earns zero each, NoReward; +3 seconds earns one wei each; immediate repeat NoReward. Sole registrant +1 second earns one wei at minimum rate. Normal budget with three equal participants at +1 second earns 666,666,666,666,666 wei each. When exactly one address participates and holds for the full 365 days, cumulative entitlement equals the entire budget. Test maximum supply and weight.
- Compare different claim frequencies and claim/withdraw order at the same timestamp, as well as two mature withdrawals in reversed order. For exact scenarios require identical final balances, accounting and event parameters; event order follows the actual call sequence. Claim and withdraw are independent and pay only msg.sender.

### T06 — Transfer failures and reentrancy

- Test direct transfers before/during/after the campaign, failed incoming and outgoing transfers, exact receipts, insufficient balance and allowance. For successful inbound transfers with an incorrect balance delta, assert `StakingRewards.ReceiptMismatch.selector` in both `start` and `stake` as specified in T02 and T03. Test token and SafeERC20 failures separately. For an outgoing transfer failure, verify failure rolls back payout accounting, principal/weight and events. Assert that withdraw never calls RWD and claim never calls STK, including balance reads; one asset's failure does not block a valid action involving only the other.
- Use test-only callback-capable ERC-20 fixtures with the required constructor metadata and controllable transfer/transferFrom callbacks. For each valid outer transfer-triggering action, start (RWD transferFrom), stake (STK transferFrom), claim (RWD transfer), withdraw (STK transfer), attempt each of the six protected entry points from the callback, including start, stake, claim, withdraw, pause and unpause. Configure the callback so that it would otherwise fail a business check (for example unauthorized, unfunded or duplicate). Capture the nested revert data and assert the exact selector ReentrancyGuard.ReentrancyGuardReentrantCall.selector in every case, before any business error.
- For caught nested reverts, verify the valid outer operation executes exactly once: expected token deltas, accounting and one corresponding event, with zero nested state changes or business events. For uncaught callbacks, verify outer revert and unchanged pre/post balances, allowances, campaign config, participant state, pool totals and logs. Then disable the callback and prove the original valid action can succeed; no stuck guard. The fixtures are for security tests and are outside the supported deployment token assumptions.

### T07 — Observability and accounting invariants

- Verify all 17 read interfaces across initial, funded, enrolled, claimed, matured but not withdrawn, withdrawn and ended states. Check all five positionOf fields for each case, including an unregistered address, a claimant (no position changes), and a withdrawn position (zero principal/weight, permanent participation, historical multiplier and maturity intact); check public tierConfig and earned independently, as well as status and pause flag. Assert all six business events once per success, exact indexed fields and all arguments; for inherited `Paused`/`Unpaused`, assert one topic (the event signature) and ABI-encoded administrator address in event data, including a contract administrator. No duplicate manual pause events. Failed transactions retain no business logs. Withdrawn.weight reports the removed active position weight; withdrawal emits no RewardClaimed.
- Maintain the expected original registered position weight for each test participant in the test harness. Check total enrollment weight increases only at successful registration and is fixed after enrollment; total active weight changes with stake/withdrawal and equals the sum of current active position weights.

```text
totalPrincipal = sum(principal returned by positionOf(user))
totalWeight = sum(weight returned by positionOf(user))
enrollmentWeight = sum(original registered weights)
STK balance held by pool >= totalPrincipal
totalPaid + sum(earned(user)) <= fundedBudget
RWD balance held by pool >= fundedBudget - totalPaid
```

For each registered user, cumulative paid plus pending must equal the independently calculated cumulative entitlement rounded down to wei. Relative to the sum of theoretical eligible entitlements, aggregate rounding loss is less than N wei for N>0 participants and zero when N=0. Verify actual balances, conservation of each asset and each participant's entitlement against the independent reference formula after every action. Sum participant weights only in tests.

## Planned Repository Structure

```text
Staking/
├── README.md
├── staking产品设计.md
├── src/
│   └── StakingRewards.sol
├── test/
│   ├── StakingRewards.t.sol
│   └── StakingRewardsFlow.t.sol
└── foundry.toml (pending)
```

StakingRewards.t.sol contains the fixtures and protocol tests. StakingRewardsFlow.t.sol follows withdrawal through a later reward claim. With the implementation, Foundry configuration and dependencies in place, run the following commands.

```bash
forge build
forge test
forge test -vvv
forge test --gas-report
```

## Risks and Design Boundaries

The single business contract accepts two independent deployed ERC-20 assets. The V1 model assumes ordinary, fixed-supply ERC-20 tokens with exact transfers and no blacklist, pause, transfer fees or external transfer callbacks. Constructor metadata checks do not certify arbitrary tokens. It deliberately retains expired position weights until withdrawal. A 30-day position can remain eligible for another 335 days after maturity, so the relative multiplier is the only additional incentive for a longer lock. A withdrawal does not increase other participants’ reward share; unused allocation remains unallocated.

There is no campaign cancellation, renewal, supplementary funding or recovery function for direct token transfers or unused rewards; these amounts can remain permanently in the contract. The fixed administrator controls enrollment availability and is trusted to choose the funding time and operate the campaign responsibly. The administrator may be an EOA or multisig address. Loss of admin access can prevent resumption of enrollment but cannot prevent otherwise valid withdrawals or claims. The design is not yet audited or production deployed.

## References

- [Product design (中文)](staking产品设计.md)
- [OpenZeppelin Pausable v5.1.0](https://github.com/OpenZeppelin/openzeppelin-contracts/blob/v5.1.0/contracts/utils/Pausable.sol) — pause flag, inherited errors and events.
- [OpenZeppelin ReentrancyGuard v5.1.0](https://github.com/OpenZeppelin/openzeppelin-contracts/blob/v5.1.0/contracts/utils/ReentrancyGuard.sol) — inherited guard selector and ordering.
- [Synthetix SIP-68](https://github.com/Synthetixio/SIPs/blob/master/content/sips/sip-68.md) — configurable reward-duration model.
- [Credefi ProfitShare](https://www.credefi.io/news/how-to-calculate-your-earnings-in-credefis-profitshare-pool) — time-weighted reward allocation.
- [ChainGPT staking pools](https://help.chaingpt.org/article/chaingpt-pad-staking-pools) — lock-tier and point-multiplier design.
- [Uniswap V3 liquidity mining](https://developers.uniswap.org/docs/protocols/v3/concepts/liquidity-mining) — bounded incentives with defined funding and time windows.
